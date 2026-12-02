import Cocoa
import SwiftUI
import Combine
import ApplicationServices
import os.log
@preconcurrency import ScreenCaptureKit

// Debug file logger — asynchronous, bounded, batched. Callers (including
// per-frame/congestion paths) never touch disk; a background thread flushes a
// 64KB line buffer on a 250ms cadence. Drops (overflow) are counted and the
// count itself is flushed so gaps are visible in the file.
private enum DebugLogSink {
    private static let queue = DispatchQueue(label: "debugLog", qos: .utility)
    private static var pending = Data()
    private static var overflowDrops = 0
    private static let maxPendingBytes = 64 * 1024
    private static var flushScheduled = false
    private static let url = URL(fileURLWithPath: "/tmp/sidescreen.log")

    static func write(_ line: String) {
        queue.async {
            if overflowDrops > 0 {
                if pending.count < maxPendingBytes {
                    pending.append(Data("[logger] dropped \(overflowDrops) lines under pressure\n".utf8))
                }
                overflowDrops = 0
            }
            let bytes = Data(line.utf8)
            if pending.count + bytes.count > maxPendingBytes {
                overflowDrops += 1
            } else {
                pending.append(bytes)
            }
            scheduleFlushLocked()
        }
    }

    private static func scheduleFlushLocked() {
        if flushScheduled { return }
        flushScheduled = true
        queue.asyncAfter(deadline: .now() + .milliseconds(250)) {
            flushScheduled = false
            guard !pending.isEmpty else { return }
            let payload = pending
            pending = Data()
            let handle = try? FileHandle(forWritingTo: url)
            if let handle {
                handle.seekToEndOfFile()
                handle.write(payload)
                try? handle.close()
            } else {
                try? payload.write(to: url)
            }
        }
    }
}

func debugLog(_ message: String) {
    let timestamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
    print(message)
    DebugLogSink.write("[\(timestamp)] \(message)\n")
}

// MARK: - Gesture State Machine

enum GestureState {
    case idle
    case pending          // Touch down, waiting to determine gesture
    case scrolling        // 1-finger scroll
    case longPressReady   // Long press detected, waiting for drag or release
    case dragging         // Long press + drag (left mouse drag)
    case penDrawing       // Pen mode: 1-pointer stroke (mouse down on touch, no long press)
    case twoFingerScroll  // 2-finger scroll
    case pinching         // Pinch zoom
}

struct GestureThresholds {
    static let tapMaxDistance: CGFloat = 18
    static let tapMaxTime: UInt64 = 250_000_000       // 250ms
    static let doubleTapMaxTime: UInt64 = 400_000_000  // 400ms
    static let doubleTapMaxDistance: CGFloat = 20
    static let longPressTime: UInt64 = 600_000_000     // 600ms — touch-as-trackpad users
    // pause to position; shorter causes surprise right-clicks during selection.
    static let scrollSensitivity: CGFloat = 1.2
    static let pinchMinDistance: CGFloat = 20
    static let minTouchInterval: UInt64 = 8_000_000    // ~120Hz
}

class AppDelegate: NSObject, NSApplicationDelegate {
    var streamingServer: StreamingServer?
    var screenCapture: ScreenCapture?
    var virtualDisplayManager: VirtualDisplayManager?
    var settings = DisplaySettings()
    var settingsWindow: SettingsWindowController?
    var statusItem: NSStatusItem?
    let pairedDeviceStore = PairedDeviceStore()
    let deviceProfileStore = DeviceProfileStore()
    /// Profile key of the tablet currently streaming (nil when none, or when
    /// it is an older USB app that does not identify itself).
    private var activeProfileKey: String?
    /// True while prepareProfile copies a profile into `settings` and rebuilds
    /// the display: the observers that would restart the server or push a
    /// display config early stand down, the switch does that work itself.
    private var isSwitchingProfile = false
    /// Name of the wireless device currently streaming (nil when no wireless client is active).
    /// Used to roll its `lastConnected` timestamp forward every status refresh tick so the UI
    /// shows "just now" while connected and freezes at the disconnect moment afterward.
    private var currentWirelessDevice: String?
    private var cancellables = Set<AnyCancellable>()
    private var permissionCheckTimer: Timer?
    private var statusRefreshTimer: Timer?
    /// Reentrancy latch for startServer() — a second Start (double-clicked menu
    /// item, auto-start racing a manual click) must not build a second virtual
    /// display / server. Main-actor confined.
    private var isStartingServer = false
    /// The effective refresh rate the running pipeline was built with — lets
    /// the refresh-rate observer skip restarts that would change nothing.
    private var lastAppliedRefreshRate: Int?
    var isDaemonMode = false // Deprecated: keeping variable for ABI compatibility but unused

    func applicationDidFinishLaunching(_ notification: Notification) {
        print("✅ App launched")

        // Create menu bar item
        setupMenuBar()

        // Setup settings window
        setupSettingsWindow()

        // Setup settings observers
        setupSettingsObservers()

        // Check permissions
        Task {
            await checkPermissions()
        }

        // Periodic status refresh for the per-mode checklist (ADB / WiFi / Listening IP).
        statusRefreshTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshStatusIndicators()
            }
        }
        // Initial refresh so the UI isn't blank for 2 seconds.
        Task { @MainActor in
            refreshStatusIndicators()
        }

        if #available(macOS 13.0, *) {
            if DaemonManager.shared.isEnabled {
                print("🚀 Launch at Login is enabled - starting silently in background")
                // Do not show settings window automatically.
                // applicationShouldHandleReopen will show it if the user manually launched the app.
            } else {
                showSettings()
            }
        } else {
            showSettings()
        }

        // Declarative auto-start (no Mac interaction): start the server in the
        // chosen Startup mode if enabled. No blocking permission modal here —
        // it cannot be acted on when the Mac is headless.
        if settings.autoStartStreamingOnLaunch {
            settings.connectionMode = settings.startupMode
            Task {
                await self.checkPermissions()
                if self.settings.hasScreenRecordingPermission {
                    guard await self.waitForUSBDeviceIfNeeded() else { return }
                    await self.startServer()
                } else {
                    debugLog("Auto-start skipped: Screen Recording permission not granted")
                }
            }
        }
    }

    /// Auto-start right after login usually runs before the tablet is plugged
    /// in. In USB mode, starting then creates an empty virtual display next to
    /// the main screen that the cursor can wander onto, so wait until a tablet
    /// is ready for `adb reverse` (upstream #125). Reads the status the 2 s
    /// refresh already keeps (`usbDeviceConnected` counts only ready, physical
    /// devices), so the main actor never waits on adb itself.
    /// Leaving USB mode ends the wait. Returns false when the user started
    /// streaming by hand meanwhile or turned auto-start off. If adb itself
    /// hangs, the status never turns ready and auto-start keeps waiting; USB
    /// can't work then anyway, and Start still works by hand.
    @MainActor
    private func waitForUSBDeviceIfNeeded() async -> Bool {
        let waitStarted = Date()
        var logged = false
        while settings.connectionMode == .usb && !settings.usbDeviceConnected {
            if settings.isRunning || isStartingServer {
                debugLog("Auto-start: streaming was started by hand while waiting for a USB device")
                return false
            }
            if !settings.autoStartStreamingOnLaunch {
                debugLog("Auto-start: turned off while waiting for a USB device")
                return false
            }
            // Without adb, USB can't work either way: start as before instead
            // of waiting forever. The login-shell PATH lookup runs in the
            // background (≤ 3 s), so give it time to find adb first.
            if !settings.adbInstalled && Date().timeIntervalSince(waitStarted) > 8 { return true }
            if !logged {
                debugLog("⏳ Auto-start: waiting for a USB device")
                logged = true
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        // The toggle may have gone off, or Start been clicked, during the last sleep.
        return !(settings.isRunning || isStartingServer) && settings.autoStartStreamingOnLaunch
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showSettings()
        }
        return true
    }

    @MainActor
    private func refreshStatusIndicators() {
        settings.adbInstalled = StatusDetector.adbInstalled()
        settings.wifiConnected = StatusDetector.wifiReachable()
        settings.listeningAddress = LANAddressResolver.primaryIPv4()

        // "Displays have separate Spaces" off → any fullscreen app blanks the
        // virtual display (#50). Nothing we can do about it from capture side;
        // surface it so the user knows why the tablet went black.
        let separateSpaces = NSScreen.screensHaveSeparateSpaces
        if separateSpaces != settings.displaysHaveSeparateSpaces {
            settings.displaysHaveSeparateSpaces = separateSpaces
            if !separateSpaces {
                debugLog("WARNING: 'Displays have separate Spaces' is OFF — fullscreen apps on the Mac will blank the tablet (#50)")
            }
        }

        // While a wireless client is actively streaming, keep its lastConnected
        // rolling forward so the UI shows "just now". On disconnect, the
        // onClientDisconnected handler clears currentWirelessDevice — from that
        // point lastConnected stays frozen at the disconnect moment, so the
        // "X minutes ago" label counts up correctly.
        if let name = currentWirelessDevice {
            pairedDeviceStore.upsert(name: name, lastConnected: Date())
        }

        let port = Int(settings.port)
        Task.detached { [weak self] in
            let listing = StatusDetector.adbDeviceList()
            let devices = listing.devices.filter(\.isReady).map(\.serial)
            // Every attached device needs its own reverse (see setupADBReverse).
            let reverseOK = !devices.isEmpty
                && devices.allSatisfy { StatusDetector.adbReverseConfigured(port: port, serial: $0) }
            // What to do about attached-but-unusable devices, or adb's own error (from PR #80).
            let hint = listing.error.map { "adb: \($0)" }
                ?? listing.devices.compactMap(\.connectionHint).first
            await MainActor.run { [weak self] in
                guard let self = self else { return }

                let isConnected = !devices.isEmpty

                self.settings.usbDeviceConnected = isConnected
                self.settings.usbDeviceHint = hint
                self.settings.adbReverseConfigured = reverseOK

                // Self-healing USB bridge (level-triggered, not edge-triggered):
                // whenever we are in USB mode with the server running and a
                // device present but adb reverse missing, (re)establish it.
                // Covers replug, adb-server restart, etc. The server lifecycle
                // is NOT tied to device events — it stays up and the tablet
                // reconnects via its own connect button.
                if self.settings.connectionMode == .usb
                    && isConnected
                    && self.settings.isRunning
                    && !reverseOK {
                    debugLog("🔌 USB bridge missing while running — (re)establishing adb reverse")
                    Task { await self.setupADBReverse() }
                }
            }
        }
    }

    @MainActor
    private func handleConnectionModeChange(to mode: ConnectionMode) async {
        debugLog("Connection mode changed to: \(mode.rawValue)")
        // Disconnect any active client immediately (per spec §6 / fix #2).
        let wasRunning = settings.isRunning
        if wasRunning {
            stopServer()
        }
        if mode == .wireless {
            // Generate token if missing; the QR will reflect it.
            _ = WirelessAuth.loadOrCreate()
        }
        if wasRunning {
            await startServer()
        }
    }

    /// Check permissions on demand (called when settings window opens or manually)
    func refreshPermissions() {
        Task {
            await checkPermissions()
        }
    }

    func setupSettingsObservers() {
        // Observer cho gaming boost changes
        settings.$gamingBoost
            .dropFirst() // Skip initial value
            .sink { [weak self] gamingBoost in
                // A profile switch rebuilds display + capture + encoder itself
                // (Gaming Boost is part of ProfileSettings.displayShape); a full
                // restart here would drop the tablet that is connecting.
                guard let self = self, self.settings.isRunning, !self.isSwitchingProfile else { return }
                debugLog("🎮 Gaming Boost \(gamingBoost ? "ENABLED" : "DISABLED") — full pipeline restart so display, capture, and encoder agree on the effective rate")
                // Encoder-only rebuild lied about 120 Hz (the virtual display kept
                // its original rate). Rebuild the whole chain; the client
                // auto-reconnects and resumes in one motion.
                self.stopServer()
                Task {
                    // Let the WindowServer settle after the display disappears.
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    await self.startServer()
                }
            }
            .store(in: &cancellables)

        // The stream size is chosen when a client negotiates; rebuild so the
        // new size takes effect (the tablet reconnects on its own).
        settings.$lowLatencyStreamSize
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] enabled in
                guard let self = self, !self.isSwitchingProfile else { return }
                self.restartRunningServer(reason: "Low latency at 120 Hz \(enabled ? "on" : "off")")
            }
            .store(in: &cancellables)

        // Observer cho bitrate/quality changes (chỉ khi không gaming boost)
        Publishers.CombineLatest(settings.$bitrate, settings.$quality)
            .dropFirst()
            .sink { [weak self] bitrate, quality in
                guard let self = self, self.settings.isRunning, !self.settings.gamingBoost else { return }
                print("⚙️ Settings updated: \(bitrate)Mbps, \(quality)")
                self.screenCapture?.updateEncoderSettings(
                    bitrateMbps: bitrate,
                    quality: quality,
                    gamingBoost: false
                )
            }
            .store(in: &cancellables)

        Publishers.CombineLatest3(settings.$rotation, settings.$flipHorizontal, settings.$flipVertical)
            .dropFirst()
            .sink { [weak self] rotation, flipHorizontal, flipVertical in
                // A profile switch sends the config itself, once the codec is known.
                guard let self = self, self.settings.isRunning, !self.isSwitchingProfile else { return }
                print("🔄 Display transform changed: \(rotation)°, h=\(flipHorizontal), v=\(flipVertical)")
                self.streamingServer?.updateDisplayTransform(rotation: rotation, flipHorizontal: flipHorizontal, flipVertical: flipVertical)
            }
            .store(in: &cancellables)

        // Observer cho touch enable/disable - propagate to streaming server so
        // incoming touch frames from the client are dropped early when off.
        settings.$touchEnabled
            .dropFirst()
            .sink { [weak self] enabled in
                guard let self else { return }
                self.streamingServer?.touchEnabled = enabled
                if !enabled {
                    self.cancelActiveRemoteGesture()
                }
            }
            .store(in: &cancellables)

        // Toggling pen mode mid-gesture must not strand the gesture state machine
        // (pen paths guard on .penDrawing, so a stale .pending/.scrolling would otherwise
        // persist until the next touch down). Release + reset on either toggle direction.
        settings.$penModeEnabled
            .dropFirst()
            .sink { [weak self] _ in
                self?.cancelActiveRemoteGesture()
            }
            .store(in: &cancellables)
        // Observer cho connection mode changes — restart server with new auth/ADB policy.
        settings.$connectionMode
            .dropFirst()
            .sink { [weak self] mode in
                guard let self = self else { return }
                Task { @MainActor in
                    await self.handleConnectionModeChange(to: mode)
                }
            }
            .store(in: &cancellables)

        // Observer cho resolution changes — the virtual display is created at
        // server start, so a new resolution (list row or custom Apply) needs a
        // stop/start cycle to take effect, same as a connection-mode change.
        // Without this, changing resolution mid-run silently did nothing.
        settings.$resolution
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] resolution in
                guard let self = self, !self.isSwitchingProfile else { return }
                self.restartRunningServer(reason: "Resolution changed to \(resolution)")
            }
            .store(in: &cancellables)

        // Refresh rate shapes the virtual display mode AND the capture
        // interval, so it needs the same rebuild as a resolution change.
        // Debounced: the custom-FPS slider (issue #41) emits continuously
        // while dragging — restart once the value settles. The effective-rate
        // guard skips no-op restarts (drag ends back on the applied value, or
        // Gaming Boost is pinning the rate to 120).
        settings.$refreshRate
            .dropFirst()
            .removeDuplicates()
            .debounce(for: .seconds(1.2), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                guard let self = self else { return }
                Task { @MainActor in
                    let effective = self.settings.effectiveRefreshRate
                    guard effective != self.lastAppliedRefreshRate else { return }
                    self.restartRunningServer(reason: "Refresh rate changed to \(effective) Hz")
                }
            }
            .store(in: &cancellables)

        // Every settings change lands in the profile it belongs to (see
        // syncCurrentProfile). objectWillChange fires before the new value is
        // stored; the debounce reads it after.
        settings.objectWillChange
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.syncCurrentProfile()
            }
            .store(in: &cancellables)
    }

    /// Stop-and-restart the server to rebuild the virtual display and capture
    /// pipeline. No-op while stopped.
    private func restartRunningServer(reason: String) {
        Task { @MainActor in
            guard self.settings.isRunning else { return }
            debugLog("\(reason) — restarting server to rebuild virtual display")
            self.stopServer()
            await self.startServer()
        }
    }

    func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        if let button = statusItem?.button {
            button.image = NSImage(systemSymbolName: "display.2", accessibilityDescription: "Side Screen")
        }

        // Items are rebuilt on every open (menuNeedsUpdate) so the menu always
        // reflects live server/connection state.
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem?.menu = menu

        // Dim the menu bar icon while the server is stopped — at-a-glance
        // state without opening the menu.
        settings.$isRunning
            .receive(on: DispatchQueue.main)
            .sink { [weak self] running in
                self?.statusItem?.button?.appearsDisabled = !running
            }
            .store(in: &cancellables)
    }

    @objc private func toggleServerFromMenu() {
        if settings.isRunning {
            stopServer()
        } else {
            Task { [weak self] in
                await self?.startServer()
            }
        }
    }

    @objc private func selectUSBMode() {
        guard settings.connectionMode != .usb else { return }
        settings.connectionMode = .usb
    }

    @objc private func selectWirelessMode() {
        guard settings.connectionMode != .wireless else { return }
        settings.connectionMode = .wireless
    }

    func setupSettingsWindow() {
        settingsWindow = SettingsWindowController(settings: settings)

        settings.onToggleServer = { [weak self] in
            guard let self else { return }
            if self.settings.isRunning {
                self.stopServer()
            } else {
                Task { [weak self] in
                    await self?.startServer()
                }
            }
        }
    }

    @objc func showSettings() {
        settingsWindow?.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func checkPermissions() async {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        debugLog("checkPermissions — macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)")

        // Check Screen Recording permission using CoreGraphics API
        let hasScreenCapture = CGPreflightScreenCaptureAccess()
        await MainActor.run {
            settings.hasScreenRecordingPermission = hasScreenCapture
        }
        if hasScreenCapture {
            debugLog("Screen recording permission granted (CGPreflight)")

            // On macOS 26+, also verify ScreenCaptureKit is actually functional
            if version.majorVersion >= 26 {
                do {
                    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                    debugLog("SCShareableContent verification OK — \(content.displays.count) displays found")
                } catch {
                    debugLog("WARNING: CGPreflight OK but SCShareableContent failed on macOS 26: \(error.localizedDescription)")
                    debugLog("CGDisplayStream fallback will likely activate at capture time")
                }
            }
        } else {
            debugLog("Screen recording permission not granted yet")
            CGRequestScreenCaptureAccess()
        }

        // Check Accessibility permission (required for touch/mouse injection)
        await checkAccessibilityPermission()
    }

    func checkAccessibilityPermission() async {
        let trusted = AXIsProcessTrusted()
        await MainActor.run {
            settings.hasAccessibilityPermission = trusted
        }
        if trusted {
            print("✅ Accessibility permission granted")
        } else {
            print("⚠️  Accessibility permission not granted - touch control will not work")
        }
    }

    @MainActor
    func promptAccessibilityPermission() {
        // This will show the system prompt to grant Accessibility permission
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        settings.hasAccessibilityPermission = trusted

        if !trusted {
            print("⚠️  User needs to grant Accessibility permission in System Settings")
        }
    }

    /// Setup ADB reverse port forwarding for USB connection
    func setupADBReverse() async {
        let port = settings.port
        print("🔌 Setting up ADB reverse for port \(port)...")
        debugLog("🔌 setupADBReverse() invoked for port \(port)...")

        await Task.detached(priority: .utility) {
            guard let adbPath = StatusDetector.adbExecutablePath() else {
                print("⚠️  ADB not found - USB connection may not work")
                print("💡 Install Android SDK or run manually: adb reverse tcp:\(port) tcp:\(port)")
                return
            }
            print("📱 Found ADB at: \(adbPath)")

            // One reverse per attached device: a bare `adb reverse` fails with
            // "more than one device" as soon as a second tablet is plugged in.
            // Devices still waiting for USB-debugging authorization are not
            // listed yet; refreshStatusIndicators re-runs this once they are.
            let serials = StatusDetector.usbDevices()
            guard !serials.isEmpty else {
                print("💡 No authorized Android device found — plug in via USB and allow debugging")
                return
            }
            for serial in serials {
                if StatusDetector.adbReverseConfigured(port: Int(port), serial: serial) {
                    debugLog("ADB reverse already configured for \(serial)")
                    continue
                }
                await Self.reverseWithRetry(adbPath: adbPath, serial: serial, port: port)
            }
        }.value
    }

    /// `adb -s <serial> reverse tcp:P tcp:P`, retried up to 3 times — handles
    /// the first-install authorization delay.
    private static func reverseWithRetry(adbPath: String, serial: String, port: UInt16) async {
        for attempt in 1...3 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: adbPath)
            process.arguments = ["-s", serial, "reverse", "tcp:\(port)", "tcp:\(port)"]

            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe

            do {
                try process.run()
                process.waitUntilExit()

                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let output = String(data: data, encoding: .utf8) ?? ""

                if process.terminationStatus == 0 {
                    print("✅ ADB reverse setup successful for \(serial): tcp:\(port) -> tcp:\(port)")
                    return
                } else {
                    print("⚠️  ADB reverse attempt \(attempt)/3 failed for \(serial): \(output.trimmingCharacters(in: .whitespacesAndNewlines))")
                    if attempt < 3 {
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                    }
                }
            } catch {
                print("⚠️  Failed to run ADB (attempt \(attempt)/3): \(error.localizedDescription)")
                if attempt < 3 {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
        }

        print("💡 Make sure Android device \(serial) is connected via USB with debugging enabled")
    }

    @MainActor
    func showPermissionAlert() {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let isMacOS26 = version.majorVersion >= 26

        let alert = NSAlert()
        if isMacOS26 {
            alert.messageText = "Screen & System Audio Recording Permission Required"
            alert.informativeText = "Please grant Screen & System Audio Recording permission in System Settings > Privacy & Security."
        } else {
            alert.messageText = "Screen Recording Permission Required"
            alert.informativeText = "Please grant Screen Recording permission in System Settings > Privacy & Security."
        }
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Later")

        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        }
    }

    func startServer() async {
        let canStart = await MainActor.run { () -> Bool in
            guard !isStartingServer, !settings.isRunning else { return false }
            isStartingServer = true
            return true
        }
        guard canStart else {
            debugLog("startServer() ignored — already starting or already running")
            return
        }
        defer {
            Task { @MainActor [weak self] in self?.isStartingServer = false }
        }
        debugLog("🚀 startServer() invoked. Check permission: \(settings.hasScreenRecordingPermission)")
        guard settings.hasScreenRecordingPermission else {
            debugLog("❌ startServer aborted: Missing Screen Recording permission")
            await showPermissionAlert()
            return
        }

        do {
            // Create virtual display and run ADB setup in parallel
            let manager = VirtualDisplayManager()
            virtualDisplayManager = manager
            try createVirtualDisplay(on: manager)

            await MainActor.run {
                settings.displayCreated = true
            }

            // Run ADB setup (USB only) and display init wait in parallel.
            // For wireless mode, skip ADB entirely — the auth handshake gates LAN connections instead.
            await withTaskGroup(of: Void.self) { group in
                if settings.connectionMode == .usb {
                    group.addTask { await self.setupADBReverse() }
                } else {
                    debugLog("Wireless mode: skipping ADB setup")
                }
                group.addTask { try? await Task.sleep(nanoseconds: 500_000_000) }
            }

            manager.restoreDisplayPosition()
            screenCapture = try await makeCapture(for: manager)

            // Setup server
            streamingServer = StreamingServer(port: settings.port)
            streamingServer?.touchEnabled = settings.touchEnabled
            if settings.connectionMode == .wireless {
                streamingServer?.expectedAuthToken = WirelessAuth.loadOrCreate()
                configurePairingCode(on: streamingServer)
                streamingServer?.onWirelessClientPaired = { [weak self] deviceName in
                    guard let self = self else { return }
                    Task { @MainActor in
                        self.currentWirelessDevice = deviceName
                        self.settings.currentWirelessDevice = deviceName
                        self.pairedDeviceStore.upsert(name: deviceName, lastConnected: Date())
                    }
                }
            }
            configureDisplayGeometry(on: streamingServer, for: manager)
            streamingServer?.onPrepareForClient = { [weak self] key, name in
                guard let self = self, let key = key else { return true }
                Task { @MainActor in await self.prepareProfile(key: key, name: name) }
                return false
            }
            streamingServer?.onClientConnected = { [weak self] in
                guard let self = self else { return }
                self.screenCapture?.resumeCapture()
                Task { @MainActor in
                    self.settings.clientConnected = true
                }
            }
            // Runs synchronously on the server's network queue BEFORE the
            // display config is sent, so the config below carries the right
            // dimensions for the negotiated codec.
            streamingServer?.onCodecNegotiated = { [weak self] codec in
                guard let self = self, let capture = self.screenCapture else { return }
                capture.negotiate(
                    codec: codec,
                    clientLimit: self.streamingServer?.clientDecodeLimits,
                    clientLimitTable: self.streamingServer?.clientDecodeLimitTable
                )
                let enc = capture.encodeSize(for: codec)
                // Whatever the codec negotiation settled on, this is what the
                // stream's SPS will carry, so it is what the client must size
                // its decoder for.
                let desktop = self.settings.resolutionSize
                self.streamingServer?.setDesktopSize(width: desktop.width, height: desktop.height)
                self.streamingServer?.setDisplaySize(width: enc.width, height: enc.height, rotation: self.settings.rotation, flipHorizontal: self.settings.flipHorizontal, flipVertical: self.settings.flipVertical)
            }
            streamingServer?.onKeyframeRequested = { [weak self] force in
                self?.screenCapture?.requestKeyframeOrReplayCachedFrame(force: force)
            }
            streamingServer?.onBacklogRecoveryNeeded = { [weak self] in
                self?.screenCapture?.requestKeyframeOrReplayCachedFrame(force: true)
            }
            // Sender pacing → capture gate: only admit a frame into the encoder
            // when the network has nothing in flight.
            streamingServer?.onSendIdleChanged = { [weak self] idle in
                self?.screenCapture?.setSendIdle(idle)
            }

            streamingServer?.onClientDisconnected = { [weak self] in
                guard let self = self else { return }
                self.screenCapture?.pauseCapture()
                Task { @MainActor in
                    self.cancelActiveRemoteGesture()
                    self.settings.clientConnected = false
                    self.settings.currentFPS = 0
                    self.settings.currentBitrate = 0
                    self.settings.currentFrameAgeMs = 0
                    self.closeActiveProfile()
                    // Final lastConnected snapshot at the disconnect moment, then
                    // freeze (currentWirelessDevice = nil stops the rolling update
                    // in refreshStatusIndicators).
                    if let name = self.currentWirelessDevice {
                        self.pairedDeviceStore.upsert(name: name, lastConnected: Date())
                        self.currentWirelessDevice = nil
                        self.settings.currentWirelessDevice = nil
                    }
                }
            }

            streamingServer?.onTouchEvent = { [weak self] x, y, action, pointerCount, x2, y2 in
                self?.handleTouch(x: x, y: y, action: action, pointerCount: pointerCount, x2: x2, y2: y2)
            }

            streamingServer?.onStats = { [weak self] fps, mbps, frameAgeMs in
                let captured = self
                Task { @MainActor in
                    captured?.settings.currentFPS = fps
                    captured?.settings.currentBitrate = mbps
                    captured?.settings.currentFrameAgeMs = frameAgeMs
                }
            }

            guard let server = streamingServer else {
                throw NSError(
                    domain: "SideScreen.Startup",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "The streaming server could not be created."]
                )
            }
            try await server.start()
            startStreaming(to: server)

            // No client yet — pause encoding immediately so the server starts
            // in an idle state and only resumes when a tablet connects.
            screenCapture?.pauseCapture()

            await MainActor.run {
                settings.isRunning = true
            }

            print("✅ Server started on port \(settings.port)")
        } catch {
            print("❌ Failed to start: \(error)")
            await MainActor.run {
                self.tearDownServerResources(saveDisplayPosition: false)

                let alert = NSAlert()
                alert.messageText = "Failed to Start Server"
                alert.informativeText = error.localizedDescription
                alert.alertStyle = .critical
                alert.runModal()
            }
        }
    }

    /// Create the virtual display from the current settings, in extend mode.
    private func createVirtualDisplay(on manager: VirtualDisplayManager) throws {
        let size = settings.resolutionSize
        try manager.createDisplay(
            width: size.width,
            height: size.height,
            refreshRate: settings.effectiveRefreshRate,
            hiDPI: settings.hiDPI,
            name: "SideScreen"
        )

        // Disable mirror mode (may fail if already in extend mode)
        do {
            try manager.disableMirrorMode()
        } catch {
            // Not critical - continue anyway
        }
    }

    /// Capture for `manager`'s display, already positioned.
    private func makeCapture(for manager: VirtualDisplayManager) async throws -> ScreenCapture {
        // Verify display is registered in the system
        if !manager.verifyDisplayRegistered() {
            debugLog("WARNING: Virtual display not found in online display list — capture may fail")
        }

        guard let displayID = manager.displayID else {
            throw NSError(
                domain: "SideScreen.Startup",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "The virtual display was created without a display ID."]
            )
        }
        let capture = try await ScreenCapture()
        capture.preferLowLatencySize = settings.lowLatencyStreamSize
        capture.onCaptureMethodChanged = { [weak self] method in
            guard let self = self else { return }
            debugLog("Capture method: \(method)")
            Task { @MainActor in
                self.settings.captureMethod = method
            }
        }
        lastAppliedRefreshRate = settings.effectiveRefreshRate
        try await capture.setupForVirtualDisplay(displayID, refreshRate: settings.effectiveRefreshRate)
        return capture
    }

    private func configureDisplayGeometry(on server: StreamingServer?, for manager: VirtualDisplayManager) {
        guard let displayID = manager.displayID else { return }
        // displayConfig carries the ENCODED size, always. The client sizes and
        // selects its decoder from it, so a friendlier number here makes it
        // check capabilities against a resolution it will never receive. The
        // logical desktop travels separately, for display only.
        let size = settings.resolutionSize
        let initialEncode = ScreenCapture.physicalSize(for: displayID)
        server?.setDesktopSize(width: size.width, height: size.height)
        server?.setDisplaySize(width: initialEncode.width, height: initialEncode.height, rotation: settings.rotation, flipHorizontal: settings.flipHorizontal, flipVertical: settings.flipVertical)
    }

    private func startStreaming(to server: StreamingServer) {
        screenCapture?.startStreaming(
            to: server,
            bitrateMbps: settings.effectiveBitrate,
            quality: settings.effectiveQuality,
            gamingBoost: settings.gamingBoost,
            frameRate: settings.effectiveRefreshRate,
            bitrateFloorMbps: settings.connectionMode == .usb ? 60 : 20
        )
    }

    // MARK: - Per-tablet profiles

    /// A tablet identified itself and its stream is held until this returns
    /// it to the server. Its profile is applied first: nothing to do when it
    /// matches what is running, the display just moves when only the position
    /// differs, and the display and capture are rebuilt — with the client
    /// still connected — when anything that shapes them differs. A tablet
    /// without a profile starts from the current settings, i.e. the last
    /// profile used.
    @MainActor
    private func prepareProfile(key: String, name: String) async {
        guard let server = streamingServer else { return }
        defer { server.resumeProtocolStartup() }

        // Flush whatever the current settings belong to (the last tablet, or
        // one that never disconnected cleanly) before they are replaced.
        virtualDisplayManager?.saveDisplayPosition()
        syncCurrentProfile()

        let current = settings.profileSettings
        let stored = deviceProfileStore.profile(id: key)
        let displayName = name.isEmpty ? (stored?.name ?? "Tablet") : name
        activeProfileKey = key
        deviceProfileStore.save(DeviceProfile(id: key, name: displayName, lastConnected: Date(), settings: stored?.settings ?? current))

        guard let target = stored?.settings, target != current else {
            debugLog("Profile \(displayName): \(stored == nil ? "new tablet, starting from the last profile" : "matches, nothing to apply")")
            return
        }

        isSwitchingProfile = true
        defer { isSwitchingProfile = false }
        settings.apply(target)

        if target.displayShape != current.displayShape {
            debugLog("Profile \(displayName): rebuilding display for \(target.resolution) @ \(target.refreshRate)Hz")
            lastAppliedRefreshRate = settings.effectiveRefreshRate
            do {
                try await rebuildDisplay(for: server)
            } catch {
                debugLog("❌ Profile switch failed: \(error) — stopping server")
                stopServer()
            }
        } else {
            debugLog("Profile \(displayName): applied live")
            if target.positionX != current.positionX || target.positionY != current.positionY {
                virtualDisplayManager?.restoreDisplayPosition()
            }
        }
    }

    /// Swap the virtual display and capture for ones built from the current
    /// settings while `server` and its client stay up.
    @MainActor
    private func rebuildDisplay(for server: StreamingServer) async throws {
        guard let manager = virtualDisplayManager else { return }
        screenCapture?.stopStreaming()
        screenCapture = nil

        try createVirtualDisplay(on: manager)
        try? await Task.sleep(nanoseconds: 500_000_000)
        manager.restoreDisplayPosition()
        let capture = try await makeCapture(for: manager)
        guard streamingServer === server else { return }
        screenCapture = capture
        configureDisplayGeometry(on: server, for: manager)
        startStreaming(to: server)
    }

    /// The streaming tablet went away: keep where its display ended up and
    /// what it was set to, then stop tracking it.
    private func closeActiveProfile() {
        guard activeProfileKey != nil else { return }
        // Mid-switch the display is a fresh one not yet moved into place.
        if !isSwitchingProfile {
            virtualDisplayManager?.saveDisplayPosition()
        }
        syncCurrentProfile()
        activeProfileKey = nil
    }

    /// Copy the current settings into the profile they belong to: the
    /// streaming tablet, or — while none is — the one used last, so a change
    /// made between sessions is not undone when that tablet comes back.
    private func syncCurrentProfile() {
        guard let key = activeProfileKey ?? deviceProfileStore.mostRecent()?.id else { return }
        deviceProfileStore.updateSettings(settings.profileSettings, for: key)
    }

    /// Code pairing (issue #35): issue a fresh one-time code for this wireless
    /// session. The server consumes/invalidates the code atomically on its
    /// network queue (one-time use, 5-attempt budget); these callbacks only
    /// install the replacement.
    private func configurePairingCode(on server: StreamingServer?) {
        guard let server = server else { return }
        rotatePairingCode(on: server)
        server.pairingMacName = Host.current().localizedName ?? "Mac"
        server.onPairingSuccess = { [weak self, weak server] deviceName in
            guard let self = self else { return }
            self.rotatePairingCode(on: server)
            Task { @MainActor in
                self.pairedDeviceStore.upsert(name: deviceName, lastConnected: Date())
            }
        }
        server.onPairingCodeExhausted = { [weak self, weak server] in
            debugLog("Pairing attempt budget exhausted — rotating code")
            self?.rotatePairingCode(on: server)
        }
    }

    private func rotatePairingCode(on server: StreamingServer?) {
        let code = PairingCode.generate()
        server?.expectedPairingCode = code
        Task { @MainActor in
            // A rotation queued just before Stop must not resurrect the code
            // in the UI after stopServer() cleared it.
            guard self.settings.isRunning || self.isStartingServer else { return }
            self.settings.pairingCode = code
        }
    }

    private func tearDownServerResources(saveDisplayPosition: Bool) {
        if saveDisplayPosition {
            virtualDisplayManager?.saveDisplayPosition()
        }
        settings.pairingCode = nil
        streamingServer?.expectedPairingCode = nil

        screenCapture?.stopStreaming()
        streamingServer?.stop()
        virtualDisplayManager?.destroyDisplay()

        screenCapture = nil
        streamingServer = nil
        virtualDisplayManager = nil
        currentWirelessDevice = nil

        settings.isRunning = false
        settings.displayCreated = false
        settings.clientConnected = false
        settings.currentWirelessDevice = nil
        settings.currentFPS = 0
        settings.currentBitrate = 0
        settings.currentFrameAgeMs = 0
    }

    func stopServer() {
        // Balance any synthetic mouse-down before tearing down (PR #46 behavior,
        // preserved through the #57 teardown refactor).
        cancelActiveRemoteGesture()
        tearDownServerResources(saveDisplayPosition: true)
        syncCurrentProfile()
        activeProfileKey = nil

        print("⏹️ Server stopped")
    }

    // MARK: - Gesture Properties

    private let eventSource = CGEventSource(stateID: .hidSystemState)
    private var accessibilityWarningShown = false
    private var gestureState: GestureState = .idle
    private var lastTouchTime: UInt64 = 0

    // Touch tracking
    private var touchStartPosition: CGPoint = .zero
    private var touchLastPosition: CGPoint = .zero
    private var touchStartTime: UInt64 = 0
    private var touchLastMoveTime: UInt64 = 0
    private var lastScrollDeltaX: CGFloat = 0
    private var lastScrollDeltaY: CGFloat = 0

    // Double tap tracking
    private var lastTapTime: UInt64 = 0
    private var lastTapPosition: CGPoint = .zero
    /// Click count of the pen press currently held down, so its release can match it.
    private var penClickState: Int64 = 1

    // Long press timer
    private var longPressTimer: DispatchWorkItem?

    // 2-finger tracking
    private var initialPinchDistance: CGFloat = 0
    private var lastPinchDistance: CGFloat = 0

    // Momentum scrolling
    private var momentumTimer: Timer?
    private var momentumVelocityX: CGFloat = 0
    private var momentumVelocityY: CGFloat = 0
    private var lastMomentumPosition: CGPoint = .zero

    /// Balance any synthetic mouse-down before remote touch control goes away
    /// or changes to a gesture that no longer owns the mouse button.
    private func cancelActiveRemoteGesture() {
        cancelLongPressTimer()
        stopMomentumScroll()
        if gestureState == .dragging || gestureState == .penDrawing {
            injectMouseUp(at: touchLastPosition)
            penClickState = 1
            lastTapTime = 0
        }
        gestureState = .idle
    }

    // MARK: - Touch Entry Point

    func handleTouch(x: Float, y: Float, action: Int, pointerCount: Int = 1, x2: Float = 0, y2: Float = 0) {
        guard settings.touchEnabled else { return }

        if !AXIsProcessTrusted() {
            if !accessibilityWarningShown {
                accessibilityWarningShown = true
                print("⚠️  Accessibility not granted - touch ignored")
                Task { @MainActor in
                    settings.hasAccessibilityPermission = false
                }
            }
            return
        }

        guard let displayID = virtualDisplayManager?.displayID else { return }
        let bounds = CGDisplayBounds(displayID)

        let p1 = CGPoint(
            x: bounds.origin.x + CGFloat(x) * bounds.width,
            y: bounds.origin.y + CGFloat(y) * bounds.height
        )
        let p2 = CGPoint(
            x: bounds.origin.x + CGFloat(x2) * bounds.width,
            y: bounds.origin.y + CGFloat(y2) * bounds.height
        )

        if pointerCount >= 2 {
            handleTwoFingerTouch(p1: p1, p2: p2, action: action)
        } else if settings.penModeEnabled {
            // Pen mode: single pointer draws directly. 2-finger gestures above are
            // untouched, so scroll/pinch still work for panning and zooming a canvas.
            handlePenTouch(at: p1, action: action)
        } else {
            handleOneFingerTouch(at: p1, action: action)
        }
    }

    // MARK: - 1-Finger Gesture State Machine

    private func handleOneFingerTouch(at point: CGPoint, action: Int) {
        switch action {
        case 0: oneFingerDown(at: point)
        case 1: oneFingerMove(to: point)
        case 2: oneFingerUp(at: point)
        default: break
        }
    }

    // MARK: - Pen / Draw Mode (1 pointer, direct pointer semantics)

    /// Pen mode maps one pointer straight onto the left mouse button: down → drag → up,
    /// with no long-press wait and no scroll interpretation, so a stroke produces a
    /// continuous line in drawing apps. A tap is still a plain click (down + up).
    private func handlePenTouch(at point: CGPoint, action: Int) {
        switch action {
        case 0: penDown(at: point)
        case 1: penMove(to: point)
        case 2: penUp(at: point)
        default: break
        }
    }

    private func penDown(at point: CGPoint) {
        stopMomentumScroll()
        cancelLongPressTimer()
        // A previous stroke can still be open if its up event never arrived (client
        // dropped mid-stroke); never stack two downs without an up in between.
        cancelActiveRemoteGesture()

        touchStartPosition = point
        touchLastPosition = point
        touchStartTime = DispatchTime.now().uptimeNanoseconds
        gestureState = .penDrawing

        // A press has to declare its click count up front: a second tap that lands close
        // enough to the first, soon enough after it, is click 2 of a double click. The
        // trackpad path decides this on mouse-up because it buffers the whole tap; pen
        // mode presses on contact, so the decision moves here.
        let doubleTapWindow = touchStartTime - lastTapTime < GestureThresholds.doubleTapMaxTime
        let doubleTapReach = hypot(point.x - lastTapPosition.x, point.y - lastTapPosition.y)
            < GestureThresholds.doubleTapMaxDistance
        penClickState = (lastTapTime != 0 && doubleTapWindow && doubleTapReach) ? 2 : 1

        // Park the cursor on the contact point first so the app sees the press where
        // the pen actually is, then press immediately (no long-press threshold).
        moveCursor(to: point)
        injectMouseDown(at: point, clickState: penClickState)
    }

    private func penMove(to point: CGPoint) {
        guard gestureState == .penDrawing else { return }

        // Same input-rate cap as the trackpad path (~120Hz); above that the extra
        // samples only cost CGEvent posts.
        let now = DispatchTime.now().uptimeNanoseconds
        if now - lastTouchTime < GestureThresholds.minTouchInterval { return }
        lastTouchTime = now

        injectMouseDragged(to: point)

        touchLastPosition = point
    }

    private func penUp(at point: CGPoint) {
        // .dragging is possible if the mode was switched on mid-stroke — release either way,
        // a stuck left button would be worse than a lost stroke.
        guard gestureState == .penDrawing || gestureState == .dragging else { return }
        // Match the click count of the press. Without it the release reads as a
        // half-formed click and controls that act on mouse-up ignore it.
        injectMouseUp(at: point, clickState: penClickState)
        gestureState = .idle

        // Only a short, stationary contact can start or continue a double tap; a drawn
        // stroke that happens to end near an earlier tap must not chain into one.
        let now = DispatchTime.now().uptimeNanoseconds
        let travelled = hypot(point.x - touchStartPosition.x, point.y - touchStartPosition.y)
        let wasTap = travelled < GestureThresholds.tapMaxDistance
            && now - touchStartTime < GestureThresholds.tapMaxTime

        if wasTap && penClickState == 1 {
            lastTapTime = now
            lastTapPosition = point
        } else {
            // Reset after click 2 as well, so a third tap doesn't ride the same window.
            lastTapTime = 0
        }
        penClickState = 1
    }

    private func oneFingerDown(at point: CGPoint) {
        stopMomentumScroll()
        cancelLongPressTimer()

        touchStartPosition = point
        touchLastPosition = point
        touchStartTime = DispatchTime.now().uptimeNanoseconds
        touchLastMoveTime = touchStartTime
        gestureState = .pending

        // Move cursor to touch position (absolute)
        moveCursor(to: point)

        // Start long press timer
        let timer = DispatchWorkItem { [weak self] in
            guard let self, self.gestureState == .pending else { return }
            self.gestureState = .longPressReady
        }
        longPressTimer = timer
        DispatchQueue.main.asyncAfter(
            deadline: .now() + .nanoseconds(Int(GestureThresholds.longPressTime)),
            execute: timer
        )
    }

    private func oneFingerMove(to point: CGPoint) {
        let now = DispatchTime.now().uptimeNanoseconds
        if now - lastTouchTime < GestureThresholds.minTouchInterval { return }
        lastTouchTime = now

        let deltaX = point.x - touchLastPosition.x
        let deltaY = point.y - touchLastPosition.y
        let totalDistance = hypot(point.x - touchStartPosition.x, point.y - touchStartPosition.y)

        // Decisions live in OneFingerGestureRules (unit-tested); this applies them.
        switch OneFingerGestureRules.onMove(state: gestureState, distanceFromStart: totalDistance) {
        case .startScroll:
            cancelLongPressTimer()
            // 1-finger move = scroll (upstream behavior). Slow deliberate
            // drags still work via long-press-then-drag from .longPressReady.
            // Cursor follows in .pending up to this point (unlike upstream).
            gestureState = .scrolling
            let sx = deltaX * GestureThresholds.scrollSensitivity
            let sy = deltaY * GestureThresholds.scrollSensitivity
            injectScrollEvent(deltaX: sx, deltaY: sy, at: point)
            lastScrollDeltaX = sx
            lastScrollDeltaY = sy

        case .followCursor:
            // Cursor follows the finger so positioning feels immediate
            // instead of freezing at the down point while we wait to
            // decide if this is a tap or a drag/scroll.
            moveCursor(to: point)

        case .startDrag:
            // Long press + drag is still a synthetic left-mouse drag;
            // .longPressReady can only be reached by holding without
            // matching the threshold, so the drag starts here.
            gestureState = .dragging
            injectMouseDown(at: touchStartPosition)
            injectMouseDragged(to: point)

        case .scroll:
            let sx = deltaX * GestureThresholds.scrollSensitivity
            let sy = deltaY * GestureThresholds.scrollSensitivity
            injectScrollEvent(deltaX: sx, deltaY: sy, at: point)
            let timeDelta = now - touchLastMoveTime
            if timeDelta > 0 && timeDelta < 100_000_000 {
                lastScrollDeltaX = sx
                lastScrollDeltaY = sy
            }

        case .drag:
            injectMouseDragged(to: point)

        case .ignore:
            break
        }

        touchLastPosition = point
        touchLastMoveTime = now
    }

    private func oneFingerUp(at point: CGPoint) {
        cancelLongPressTimer()
        let now = DispatchTime.now().uptimeNanoseconds
        let distance = hypot(point.x - touchStartPosition.x, point.y - touchStartPosition.y)

        // Lift before the long-press timer fired → tap (or double tap); the
        // timer (600 ms) is the sole cutoff, so there is no 250–600 ms dead
        // zone. Held without moving → right click. Fast flick → momentum.
        // Decisions in OneFingerGestureRules (unit-tested).
        let decision = OneFingerGestureRules.onUp(
            state: gestureState,
            lift: OneFingerGestureRules.Lift(
                distanceFromStart: distance,
                sinceLastTapNs: lastTapTime == 0 ? nil : now - lastTapTime,
                distanceFromLastTap: hypot(point.x - lastTapPosition.x, point.y - lastTapPosition.y),
                sinceLastMoveNs: now - touchLastMoveTime,
                lastScrollDeltaX: lastScrollDeltaX,
                lastScrollDeltaY: lastScrollDeltaY
            )
        )
        switch decision {
        case .click:
            performClick(at: point)
            lastTapTime = now
            lastTapPosition = point
        case .doubleClick:
            performDoubleClick(at: point)
            lastTapTime = 0  // Reset so triple tap doesn't trigger
        case .rightClick:
            performRightClick(at: point)
        case let .momentum(velocityX, velocityY):
            startMomentumScroll(velocityX: velocityX, velocityY: velocityY, at: point)
        case .releaseDrag:
            // .penDrawing only lands here if the mode was switched off mid-stroke.
            injectMouseUp(at: point)
        case .nothing:
            break
        }

        gestureState = .idle
    }

    // MARK: - 2-Finger Gestures

    private func handleTwoFingerTouch(p1: CGPoint, p2: CGPoint, action: Int) {
        let distance = hypot(p2.x - p1.x, p2.y - p1.y)
        let midpoint = CGPoint(x: (p1.x + p2.x) / 2, y: (p1.y + p2.y) / 2)

        switch action {
        case 0: // Down
            // A second finger can arrive while a long-press drag owns the
            // synthetic left button. Release it before replacing that state.
            cancelActiveRemoteGesture()
            initialPinchDistance = distance
            lastPinchDistance = distance
            touchLastPosition = midpoint

        case 1: // Move
            let distanceChange = abs(distance - initialPinchDistance)
            let midDelta = hypot(midpoint.x - touchLastPosition.x, midpoint.y - touchLastPosition.y)

            // Determine mode if not yet decided
            if gestureState != .twoFingerScroll && gestureState != .pinching {
                if distanceChange > GestureThresholds.pinchMinDistance {
                    gestureState = .pinching
                } else if midDelta > GestureThresholds.tapMaxDistance {
                    gestureState = .twoFingerScroll
                }
            }

            switch gestureState {
            case .twoFingerScroll:
                let dx = (midpoint.x - touchLastPosition.x) * GestureThresholds.scrollSensitivity
                let dy = (midpoint.y - touchLastPosition.y) * GestureThresholds.scrollSensitivity
                injectScrollEvent(deltaX: dx, deltaY: dy, at: midpoint)

            case .pinching:
                let scaleDelta = distance - lastPinchDistance
                // Cmd + scroll = zoom in most Mac apps
                let zoomAmount = Int32(scaleDelta * 0.5)
                if zoomAmount != 0 {
                    injectZoomEvent(delta: zoomAmount, at: midpoint)
                }
                lastPinchDistance = distance

            default:
                break
            }

            touchLastPosition = midpoint

        case 2: // Up
            gestureState = .idle
            // Reset 1-finger tracking so leftover moves don't trigger scroll
            touchStartPosition = .zero
            touchLastPosition = .zero

        default:
            break
        }
    }

    // MARK: - Event Injection

    private func moveCursor(to point: CGPoint) {
        if let event = CGEvent(mouseEventSource: eventSource, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left) {
            event.post(tap: .cghidEventTap)
        }
    }

    private func performClick(at point: CGPoint) {
        if let down = CGEvent(mouseEventSource: eventSource, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left) {
            down.setIntegerValueField(.mouseEventClickState, value: 1)
            down.post(tap: .cghidEventTap)
        }
        if let up = CGEvent(mouseEventSource: eventSource, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left) {
            up.setIntegerValueField(.mouseEventClickState, value: 1)
            up.post(tap: .cghidEventTap)
        }
    }

    private func performDoubleClick(at point: CGPoint) {
        if let down = CGEvent(mouseEventSource: eventSource, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left) {
            down.setIntegerValueField(.mouseEventClickState, value: 2)
            down.post(tap: .cghidEventTap)
        }
        if let up = CGEvent(mouseEventSource: eventSource, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left) {
            up.setIntegerValueField(.mouseEventClickState, value: 2)
            up.post(tap: .cghidEventTap)
        }
    }

    private func performRightClick(at point: CGPoint) {
        if let down = CGEvent(mouseEventSource: eventSource, mouseType: .rightMouseDown, mouseCursorPosition: point, mouseButton: .right) {
            down.post(tap: .cghidEventTap)
        }
        if let up = CGEvent(mouseEventSource: eventSource, mouseType: .rightMouseUp, mouseCursorPosition: point, mouseButton: .right) {
            up.post(tap: .cghidEventTap)
        }
    }

    private func injectMouseDown(at point: CGPoint, clickState: Int64 = 1) {
        if let event = CGEvent(mouseEventSource: eventSource, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left) {
            event.setIntegerValueField(.mouseEventClickState, value: clickState)
            event.post(tap: .cghidEventTap)
        }
    }

    private func injectMouseDragged(to point: CGPoint) {
        if let event = CGEvent(mouseEventSource: eventSource, mouseType: .leftMouseDragged, mouseCursorPosition: point, mouseButton: .left) {
            event.post(tap: .cghidEventTap)
        }
    }

    /// `clickState` defaults to 0 so the existing drag paths post exactly the event they
    /// always have; only taps that need to read as a complete click pass 1.
    private func injectMouseUp(at point: CGPoint, clickState: Int64 = 0) {
        if let event = CGEvent(mouseEventSource: eventSource, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left) {
            if clickState > 0 {
                event.setIntegerValueField(.mouseEventClickState, value: clickState)
            }
            event.post(tap: .cghidEventTap)
        }
    }

    private func injectScrollEvent(deltaX: CGFloat, deltaY: CGFloat, at position: CGPoint) {
        guard let scrollEvent = CGEvent(
            scrollWheelEvent2Source: eventSource,
            units: .pixel,
            wheelCount: 2,
            wheel1: Int32(deltaY),
            wheel2: Int32(deltaX),
            wheel3: 0
        ) else { return }
        scrollEvent.location = position
        scrollEvent.post(tap: .cghidEventTap)
    }

    private func injectZoomEvent(delta: Int32, at position: CGPoint) {
        guard let scrollEvent = CGEvent(
            scrollWheelEvent2Source: eventSource,
            units: .pixel,
            wheelCount: 1,
            wheel1: delta,
            wheel2: 0,
            wheel3: 0
        ) else { return }
        scrollEvent.location = position
        // Set Cmd flag for zoom
        scrollEvent.flags = .maskCommand
        scrollEvent.post(tap: .cghidEventTap)
    }

    // MARK: - Long Press Timer

    private func cancelLongPressTimer() {
        longPressTimer?.cancel()
        longPressTimer = nil
    }

    // MARK: - Momentum Scrolling

    private func startMomentumScroll(velocityX: CGFloat, velocityY: CGFloat, at position: CGPoint) {
        stopMomentumScroll()
        momentumVelocityX = velocityX
        momentumVelocityY = velocityY
        lastMomentumPosition = position
        momentumTimer = Timer.scheduledTimer(withTimeInterval: 0.016, repeats: true) { [weak self] _ in
            self?.momentumTick()
        }
    }

    private func momentumTick() {
        let decay: CGFloat = 0.92
        let minVelocity: CGFloat = 0.5

        if abs(momentumVelocityX) < minVelocity && abs(momentumVelocityY) < minVelocity {
            stopMomentumScroll()
            return
        }

        injectScrollEvent(deltaX: momentumVelocityX, deltaY: momentumVelocityY, at: lastMomentumPosition)
        momentumVelocityX *= decay
        momentumVelocityY *= decay
    }

    private func stopMomentumScroll() {
        momentumTimer?.invalidate()
        momentumTimer = nil
        momentumVelocityX = 0
        momentumVelocityY = 0
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Stop momentum scrolling
        stopMomentumScroll()
        // Stop server and cleanup
        stopServer()

        // Cancel all combine subscriptions
        cancellables.removeAll()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }
}

// MARK: - Menu bar quick actions

extension AppDelegate: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        // Live status line (not clickable)
        let statusTitle: String
        if settings.isRunning {
            if settings.clientConnected {
                let device = settings.currentWirelessDevice ?? "tablet"
                statusTitle = "🟢 Connected — \(device)"
            } else {
                statusTitle = "🟡 Waiting for tablet on port \(settings.port)"
            }
        } else {
            statusTitle = "⚪️ Server stopped"
        }
        let statusLine = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        menu.addItem(.separator())

        // Start / Stop
        let toggle = NSMenuItem(
            title: settings.isRunning ? "Stop Streaming" : "Start Streaming",
            action: #selector(toggleServerFromMenu),
            keyEquivalent: "t"
        )
        toggle.target = self
        // Mirror the settings-window Start button: starting needs the Screen
        // Recording permission, stopping is always allowed.
        toggle.isEnabled = settings.isRunning || settings.hasScreenRecordingPermission
        menu.addItem(toggle)

        // Connection mode (switching while running restarts the server, same
        // as changing it in the settings window)
        let modeMenu = NSMenu()
        modeMenu.autoenablesItems = false
        let usb = NSMenuItem(title: "USB", action: #selector(selectUSBMode), keyEquivalent: "")
        usb.target = self
        usb.state = settings.connectionMode == .usb ? .on : .off
        modeMenu.addItem(usb)
        let wireless = NSMenuItem(title: "Wireless", action: #selector(selectWirelessMode), keyEquivalent: "")
        wireless.target = self
        wireless.state = settings.connectionMode == .wireless ? .on : .off
        modeMenu.addItem(wireless)
        let modeItem = NSMenuItem(title: "Connection Mode", action: nil, keyEquivalent: "")
        modeItem.submenu = modeMenu
        menu.addItem(modeItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: "s")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Side Screen", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }
}

# Changelog

All notable changes to Side Screen will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

---

## [Unreleased]

### Fixed
- **Mac: less delay while typing at 120 Hz.** On an idle Mac the video encoder slows down when only a little changes on screen, and each frame takes two to three times as long to encode. On Apple Silicon, with "Low latency at 120 Hz" on, the app now notices when frames take 18 ms or more and keeps the encoder awake: for 4 seconds at first, and for up to 30 at a time once that has clearly helped and most frames are slow without it. While frames encode quickly, as they do on a busy Mac or during steady video, it stays off. If the Mac gets busy while it runs, frames can take about 1 ms longer until the next check. It also stops within seconds of the last activity, and when the stream pauses, the display sleeps or the tablet disconnects. Measured on an idle M4 Pro with a separate encoder test at 2384x1536, not in the app: 13.5 ms per frame instead of 29 while typing, for about 0.3 W more.

---

<a id="1.3.1"></a>
## [1.3.1] - 2026-12-24

Fixes for connections that overlap or replace each other, and for a tablet decoder that often ran slower than it could.

### Fixed
- **Mac: the picture no longer freezes for good when a new connection replaces the old one.** If the switch came while a frame was still being sent, the Mac app waited for that frame forever and sent nothing more until it was restarted. The old connection's late "disconnected" could also pause the video of the new one.
- **Android: the video decoder no longer starts in a slower mode when the panel is late to switch.** The app asks the panel for its fastest refresh rate on connecting, but set the decoder up for whatever rate the panel had a moment later. If the panel was still switching, the decoder stayed slower for the whole session: on a OnePlus Pad 3 about 10 instead of 8 ms per frame while scrolling, in 25 of 68 test connections. The app now sets it up for the requested rate if the decoder supports that at the stream's size, and starts it the way it did before if the decoder refuses.
- **Android: a connection attempt that has been replaced can no longer disturb the new one.** When two attempts overlapped, for example on switching between USB and WiFi or during an automatic reconnect, a late "disconnected" from the old one could end fullscreen, stop the latency pings and restart the USB checklist, whose test connection could take the Mac's only client slot from the new stream. The app now follows one attempt at a time. Starting another closes the previous one's connection at any stage, even while it is still trying the Mac's Wi-Fi and VPN addresses, and ignores anything it still reports.
- Android: the Connect button is disabled while a USB connection is being set up, and automatic reconnect no longer starts another attempt while one is still running, however long it takes.
- Android: a USB connection attempt gives up on an address after 5 seconds without an answer. It could wait much longer before.

### Upgrading
- **Android:** updates 1.2.0 or later in place.
- **Mac:** Side Screen's updater offers this version, or download it below.
- **Both apps** work with older versions of the other: the streaming protocol does not change. Update both to get all the fixes.

---

<a id="1.3.0"></a>
## [1.3.0] - 2026-12-23

Brings in upstream 1.3.0's Wi-Fi through a VPN. It also contains the Android refresh-rate fix from 1.2.2, which was tagged but not published.

### Added
- **Wi-Fi works through a VPN** (upstream 1.3.0). With Tailscale or a similar VPN on both the Mac and the tablet, the tablet can connect from another network, or on a Wi-Fi that keeps devices apart. The pairing QR now carries the Mac's VPN address next to its Wi-Fi address. The tablet tries the Wi-Fi address first, then the VPN one. How fast it is depends on the VPN.
- **Mac: the VPN address is shown under the pairing QR** (upstream 1.3.0).

### Fixed
- **Android: USB streams ask for the tablet's fastest refresh rate.** Only WiFi streams did, and only if the panel was running slower when they connected. Both now ask for the fastest rate at the current resolution, even when it is already active. The system can still overrule that: a OnePlus Pad 3 on OxygenOS was seen dropping to 50 Hz about 3 seconds after the last touch.
- **Android: Wi-Fi with a VPN or ad blocker that refuses direct connections.** If Android refuses the direct Wi-Fi connection while connecting, the app now tries the normal route too (upstream 1.3.0).
- **Android: reconnecting waits for the current attempt** (up to 35 seconds) before it starts another one, and gives up on a device that accepts the connection but never answers.
- **Mac: the app icon no longer shows as a white square on macOS 15 and earlier** (upstream 1.3.0).
- **Mac: the port reads 54321 instead of 54,321** in Settings (upstream 1.3.0).

### Upgrading
- **Android:** updates 1.2.0 or later in place.
- **Mac:** Side Screen's updater offers this version, or download it below.
- **To use a VPN,** update both apps, then scan the pairing QR again while the Mac's VPN is connected. If you pair by code, enter the Mac's VPN address there. Existing pairings keep working on the same Wi-Fi.
- **Both apps** work with older versions of the other: the streaming protocol does not change.

---

<a id="1.2.2"></a>
## [1.2.2] - 2026-12-23

Tagged but not published: GitHub had no Mac free to build it. Its fix is in 1.3.0.

A small Android fix for jittery USB streams. The Mac app is the same as 1.2.1 apart from its version number.

### Fixed
- **Android: USB streams ask for the tablet's fastest refresh rate.** Only WiFi streams did, and only if the panel was running slower when they connected. Both now ask for the fastest rate at the current resolution, even when it is already active. The system can still overrule that: a OnePlus Pad 3 on OxygenOS was seen dropping to 50 Hz about 3 seconds after the last touch.

---

<a id="1.2.1"></a>
## [1.2.1] - 2026-12-02

This release brings in selected changes from upstream through 1.2.1 and fixes from open upstream pull requests. It omits SideScreen Pro, the website and the redesigned Mac Settings window. See `UPSTREAM_SYNC.md` for details.

### Fixed
- **Mac: USB auto-start waits for a ready tablet when ADB is available** (upstream #125). With auto-start on, the app no longer creates an empty virtual display, which the cursor could wander onto, before a tablet is ready for USB. Starting manually or switching to WiFi ends the wait. If ADB is unavailable, auto-start proceeds after about eight seconds.
- **Mac: encoder failures show up in the log** (upstream #126). `/tmp/sidescreen.log` now records the first few VideoToolbox frame submission errors, callback errors and dropped frames per encoder session.
- **Android: WiFi connections over a VPN or the tablet's own hotspot** (upstream #122). The connection is tied to the WiFi network only when the Mac is on that network, so a Mac reached over Tailscale or another VPN, or a Mac joined to the tablet's hotspot, can be reached. A Mac on a WiFi network without internet can now be reached while mobile data is on. If a more specific VPN route matches the Mac's address, the app leaves routing to Android. If Android rejects the WiFi socket bind, the app tries the connection using default routing.
- **Android: the in-stream Settings scrolls to its end on small screens** (upstream 1.2.0).
- Android: a portrait screen is no longer required to install the app (upstream 1.2.0).

### Changed
- Android: the first decoder configuration attempt requests MediaTek's low-latency mode (upstream #124). The PR author measured average decode latency dropping from about 85 ms to 30 ms on an Android 5.1 MediaTek tablet. The change remains unverified on the supported Android 8+ devices.

### Upgrading
- **Mac:** 1.2.0 installs this update through Side Screen's updater and keeps its permissions.
- **Android:** updates 1.2.0 in place. A tablet still on 0.12.x needs the one-time uninstall described under 1.2.0.
- **Both apps** work with older versions of the other: this release does not change the wire protocol.

---

<a id="1.2.0"></a>
## [1.2.0] - 2026-11-11

Synced with upstream 1.1.1 (everything except Play Store, demo mode and website changes), plus fork fixes for bugs still open upstream.

### Added
- **Mac: automatic updates** (Sparkle, from upstream #107, on this fork's own feed and signing key). Side Screen checks once a day and asks before downloading; "Check for Updates…" is in the app menu. This is the first version with the updater: install 1.2.0 by hand once, later versions arrive on their own.
- **Mac: stable code signature.** Builds are signed with the fork's own certificate instead of ad-hoc, so macOS keeps the Screen Recording and Accessibility permissions across updates (the #77 "Status stays red after updating" problem). See *Upgrading* below for the one-time re-grant.
- **Mac: ADB path setting** (#100), and adb is now also found in nix-darwin, home-manager and nix profiles, `$ANDROID_HOME`, MacPorts and your login shell's PATH (#91).
- **Android: "Use default port (54321)"** link under the port field.
- **Per-tablet settings** (upstream #92). The Mac remembers each tablet's settings — resolution, refresh rate, HiDPI, rotation and flip, USB and WiFi bitrate, quality, Gaming Boost, touch, Pen / Draw mode — and where its display sits in the arrangement, and brings them back when that tablet connects again. The virtual display is rebuilt for the incoming tablet while it connects; a tablet seen for the first time starts from the current settings. The 20 most recently used tablets are kept. Needs the updated Android app: it sends a random per-install ID (new client→server wire type 18, not a hardware serial) before the handshake finishes, and now reports the device name you see in Android settings instead of the model code. Older apps behave as before; older wireless apps are told apart by device name.
- Android: app logo on the idle connect screen (upstream #106).

### Changed
- Android: built for Android 16 (`targetSdk`/`compileSdk` 36, AGP 8.9.1, Gradle 8.13), and release builds are shrunk with R8 (24 MB instead of 29 MB).
- Android: the wireless pairing token and the new per-install device ID are excluded from cloud backups and device-to-device transfer (#89).
- **Mac: "Low latency at 120 Hz"** (Gaming Boost section, on by default). Upstream #78/#88 lets the Mac stream the full size a tablet's decoder reports even at 120 Hz; on a 3392×2400 tablet that is 3024×1964 per frame instead of 2384×1536, which raised frame age from ~25 to ~35 ms and lowered the delivered frame rate. With the setting on (the 0.12.x sizing) the refresh rate stays 120 Hz and each frame is smaller; turn it off for the sharpest picture.
- Mac: bitrate presets are now 100–2000 Mbps plus **Max** (2147 Mbps, the most macOS's encoder accepts).
- Android: CameraX 1.3.1 → 1.4.2 and ML Kit barcode scanning 17.2.0 → 17.3.0. Their native libraries are aligned for 16 KB memory pages, which newer Android 15+ devices use; the old ones were 4 KB-aligned.

### Fixed
- **Mac: USB mode with more than one Android device attached.** A bare `adb reverse` refuses to run when several devices are connected, so nothing could connect. The tunnel is now set up and checked for each authorized device (upstream #101 / #102).
- **Android: crash after a failed connection.** Rotating the tablet or leaving the app while it was still connecting could crash it when the error dialog tried to show on the destroyed screen (upstream #103).
- **Android: crash when dragging the status overlay on narrow screens** such as phones in portrait (upstream #113).
- **Building with newer Swift toolchains.** `Package.swift` passes absolute module-map paths, so `swift build` no longer fails with "module map file not found" when the compiler runs outside the package directory; `install.sh` keeps an existing `JAVA_HOME` (upstream #81).
- **Native resolution on panels whose sides aren't multiples of 16.** A 2880×1800 tablet was streamed at 2864×1792 and upscaled back, and a 2340×1080 phone at 2336×1072, so text was slightly soft. The stream now uses the exact panel size whenever the decoder can sustain it. Both the Android and the Mac app need updating for HiDPI captures.
- **Mac: changing the bitrate while streaming froze the app.** Each step of the slider rebuilt the video encoder on the main thread while frames were still being encoded, which hung macOS's encoder service and with it Side Screen. Bitrate changes now apply to the running encoder without a rebuild, slider bursts collapse into the latest value, and the window stays responsive.
- **Mac: bitrates above 2147 Mbps were ignored or wrapped.** The encoder takes a 32-bit value, so 2148–4294 Mbps were rejected and the encoder kept its previous bitrate, and anything higher wrapped around (5000 Mbps became 705 Mbps). The encoder now caps at 2147 Mbps. In settings, the 2500/3000/4000/5000 presets are replaced by 1200–2000 and a **Max** button that sets 2147 Mbps, the highest the encoder accepts; saved values above that load as Max.
- **Android: crash when the Mac changed resolution mid-session.** On some tablets (seen on a Redmi Pad, Android 15) the decoder threw while restarting at the new size and the app closed. It now rebuilds the decoder, or shows a "disconnect and reconnect" message if that fails too (upstream #98; the Play review prompt from that change is not ported).
- **Any new connection dropped the streaming tablet** (#69). A network scan, a rejected token, a second tablet pairing by code, or the tablet's own USB checklist probe cut off the live stream before the newcomer was even checked. Newcomers are now admitted first and only then take over.
- **Android: the USB checklist kept probing the Mac from the background** (#70), every 2 s, flapping the Mac's "client connected" state, and a probe landing right after Connect could drop the new session. It now runs only while the app is on screen and never during a connect.
- **Android: a dead WiFi link showed a frozen picture with a green "Connected" for 15+ minutes** (#72). The app now notices within about 10 seconds and reconnects.
- **Android: tablets paired by code with the camera permission denied** opened on the camera-permission screen every launch instead of their saved pairing (#73).
- **Android: custom port forgotten on every launch** (#117, #118).
- **Mac: the Side Screen display lost its wallpaper (and arrangement) on every resolution change** (#108). The virtual display's identity no longer depends on the exact resolution, only on orientation and HiDPI, so macOS recognises it as the same display. The first launch of 1.2.0 counts as a new display once.
- **Android: one log line written to storage for every frame** while the app was in the background (#74).
- **Blurry picture on tablets whose stream was shrunk well below the panel** (upstream #78 / #88). The tablet now reports the size its decoder sustains at 30, 60 and 120 fps separately (new client→server wire type 14, sent after the old single figure, type 11), and the Mac uses the entry for the rate it streams at instead of scaling the 60 fps figure. At 30/60 Hz that is always on; at 120 Hz only with **Low latency at 120 Hz** turned off (it is on by default and keeps the scaled, lower-latency size — e.g. 1968×1280 instead of the full 2800×1840 on a MatePad Air). Tablets whose HEVC decoder sustains less than H.264 now ask for H.264. Needs both apps updated; either works with the older version of the other.

### Upgrading
- **Mac:** because the signature changes from ad-hoc to the fork's certificate, macOS asks for Screen Recording and Accessibility again the first time you run 1.2.0. If the Status row stays red, run `tccutil reset ScreenCapture com.sidescreen.app` and `tccutil reset Accessibility com.sidescreen.app`, then grant again. The DMG is not notarized: after copying the app to Applications, run `xattr -cr /Applications/SideScreen.app` once. Updates after 1.2.0 keep the permissions and install through the app.
- **Android:** release APKs are now signed with the fork's own release key (they used a new random key on every CI run, so every update needed an uninstall). Uninstall the old app once before installing 1.2.0 (wireless users re-pair once); later releases update in place.
- **Both apps** work with older versions of the other; per-tablet settings, the decoder-limit table and dead-link detection need both updated.

### Planned
- mDNS auto-discovery for wireless mode
- Multi-touch gestures
- Stylus/pen support

---

<a id="0.12.7"></a>
## [0.12.7] - 2026-09-15

Gesture model reverted to upstream: 1-finger move = scroll. The 0.12.5 experiment that turned 1-finger moves into drags broke scrolling and is reverted.

### Fixed
- **1-finger swipe scrolls the page.** Slow deliberate drags still work via long-press (hold still for 600ms, then drag).
- **Tap dead-zone fix and cursor-follow stay.** The 250–600ms no-click window from 0.12.3 remains fixed; the cursor follows your finger immediately from contact instead of freezing.

### Selection guide
- **Select text / drag a window / hit a button:** hold still on the spot for 600ms (a long press), then drag. Release.
- **Scroll a page:** swipe freely (one finger).
- **Right-click:** press and hold without moving for 600ms, then release.

---

## [0.12.6] - 2026-09-15

Gesture continuation — restores 1-finger scroll that 0.12.5 removed, while keeping drag-select.

### Fixed
- **1-finger scroll restored.** A fast swipe (> 800 px/s average velocity from contact) transitions into scroll state. Slow deliberate moves stay drags.
- **Momentum restored.** A lift from a fast flick starts momentum scrolling; a lift from a slow drag ends the drag.

---

<a id="0.12.5"></a>
## [0.12.5] - 2026-09-15

Gesture-model fix. One finger is now trackpad-style: tap = click, move = drag / select, hold = right click. Scrolling is exclusively two-finger.

### Fixed
- **"Ghost clicks" / wrong-selection.** One-finger move past the tap threshold now starts a drag (mousedown + cursor follows) instead of entering a scroll state. Text selection, window resize, and UI interaction now respond naturally — hold, then drag, exactly as on a Mac trackpad. Previously the model was inverted: move = scroll, drag = long-press + move, which made precise selection feel buggy.
- **Removed frozen-cursor window.** Cursor now follows the finger live from contact; it no longer freezes at the first touch point while the gesture classifier decides.

---

<a id="0.12.4"></a>
## [0.12.4] - 2026-09-10

Upstream sync release. Integrates all features and fixes from the original repo's 0.11.3 release that were missing from our fork, plus PR #68 which hasn't been merged upstream yet.

### Fixed
- **Washed-out / over-bright picture (#55).** The Mac captured full-range (0–255) video and flagged the stream accordingly, but several Android display paths (Xiaomi/HyperOS among them) apply a limited-range matrix regardless, so light greys clipped to white and shadows crushed to black. The capture is now video-range and the bitstream is tagged BT.709 explicitly — the default every decoder and GPU assumes, so it renders identically everywhere. *(upstream 0.11.3)*
- **Black screen on tablets whose decoder overstates its limit (#66, #41 follow-up).** The tablet advertised the decoder's nominal size limit (often 8192×8192), ignoring the blocks-per-second budget that actually binds. The tablet now advertises the largest frame its decoder sustains at 60 fps, no larger than its panel; the Mac scales the stream to fit and shrinks the budget further when streaming above 60 fps. *(upstream 0.11.3)*
- **Late decoder limit / geometry opt-in now honoured.** On a slow link or device the tablet's capability advertisement could land after the Mac had finished protocol startup, in which case it was recorded but ignored until the next restart. The Mac now re-negotiates and re-sends the display config immediately. *(upstream 0.11.3)*
- **Tablet goes black when an app is fullscreen on the Mac (#50).** Caused by macOS's "Displays have separate Spaces" being turned off — with it off, macOS blanks every other display, including the virtual one. The Mac app now detects this and shows a warning in the Status panel. *(upstream 0.11.3)*
- **Configuration changes no longer drop the connection (#68).** Connecting or disconnecting a Bluetooth keyboard, or an automatic dark-theme switch, destroyed and recreated MainActivity mid-stream — `onDestroy` ran `cleanup()` which closed the socket. The `configChanges` manifest attribute now declares `keyboard|keyboardHidden|navigation|uiMode` so Android doesn't recreate the activity. *(upstream PR #68, not yet merged)*

---


<a id="0.12.3"></a>
## [0.12.3] - 2026-09-10

Latency, energy, and touch-fix release. Reduces perceived input lag with a pre-encode frame gate + sender pacing, stops the Mac from burning GPU/CPU when no tablet is connected, and fixes the "invisible clicks" / buggy cursor feel during selection.

### Fixed
- **Tap dead-zone (250–600ms no-click window).** A press held between 250ms and the long-press threshold produced no click *and* no right-click — nothing. Buttons that "didn't respond" to a deliberate press now register reliably; the long-press timer is the sole cutoff between tap and right-click.
- **Cursor froze during the tap-vs-scroll decision window.** The cursor now follows the finger immediately in the `.pending` state instead of freezing at the contact point for up to 600ms — positioning feels live, not sluggish.
- **Scroll lurch at gesture transition.** The full accumulated finger travel was injected as one scroll event when crossing the tap→scroll threshold; the delta baseline now resets at the transition point.
- **Accidental right-clicks while positioning.** Long-press threshold raised from 500→600ms and tap distance from 15→18pt, reducing surprise context menus when carefully aiming.
- **High energy with no client connected.** When the tablet disconnects, the VideoToolbox encoder now pauses (gate short-circuits) instead of encoding 60–120fps into a void. SCStream keeps running (cheap, keeps the virtual display alive) but GPU/CPU drops to near-idle. Server starts paused; resumes with a forced keyframe on the next client connect.

### Added
- **Per-transport bitrate profiles.** USB and WiFi now have independent bitrate settings (USB default 80, WiFi default 30) with migration from the old single value and transport-specific floors (60/20 Mbps). The link, not the setting, decides how low is useful.
- **Honest latency stats.** The Android overlay shows "RTT / Surface" — round-trip time plus the measured receive→surface-render latency from `MediaCodec.OnFrameRenderedListener`, not a fake "glass-to-glass" number. Mac settings show FPS, bitrate, and capture→send frame age.
- **Gaming Boost rebuilds the full pipeline.** Toggling Boost now reconstructs the display + capture + encoder at the panel's effective refresh rate (no more 60Hz display pretending 120Hz), and the Android client auto-reconnects within ~2s on involuntary connection drops.

### Improved
- **Pre-encode latest-frame gate + sender pacing.** Capture only encodes frames the network can take; both SCStream and CGDisplayStream paths are unified with connection-generation tags and a 250ms stuck-encoder safety release.
- **Single ordered touch writer + latest-MOVE coalescing.** Android touch events now serialize through one executor with a replaceable MOVE slot, eliminating interleaved writes and stale-move races.
- **Idempotent dual-executor teardown.** StreamClient's network and touch executors shut down exactly once, fixing a race that leaked threads on reconnect.
- **Buffered async Mac logging.** `debugLog` is now async-buffered with congestion rate-limiting, reducing main-thread contention under heavy logging.

---


<a id="0.12.2"></a>
## [0.12.2] - 2026-09-01

Withdrawal + reliability hotfix. Removes the audio work that never became functional, and hardens the USB connect checklist that falsely reported "cable not connected" / "server not ready".

### Removed
- **Audio output experiment withdrawn.** The 0.12.1 "Audio Output" toggle (SCK app-audio capture + an in-progress HAL virtual audio driver for true output-device switching) never reached a working state; the entire audio path — toggle, capture, wire types 14/15 (retired, never reusable), and Android player — is removed. Audio plays on the Mac, as before 0.12.1.

### Fixed
- **USB checklist falsely red while everything works.** The "USB cable connected" row trusted the battery-is-charging heuristic, which lies on tablets with charge management; the row and the ready status now also accept a live Mac-server probe as proof. The probe itself was racing the server's 100ms capability window — it now signals protocol support first and waits 700ms instead of failing at 200ms, and while a session is up, the status reads "Connected" instead of a stale red.

### Added
- **"Max" bitrate chip** alongside the expanded preset ladder (pins to the encoder ceiling).

---

<a id="0.12.1"></a>
## [0.12.1] - 2026-09-01

Hotfix + features, device-validated. Fixes a frozen-picture regression that shipped in 0.12.0, adds audio routing to the tablet, and expands bitrate options.

### Added
- **Audio Output setting (Mac settings → Streaming Settings).** Pick where audio from apps on the SideScreen display plays: Mac (default) or Tablet. When Tablet is selected, app audio streams as low-latency AAC to the tablet's speaker — toggleable mid-session with no restart. Wire-compatible in both directions: older clients simply never receive audio (protocol-gated opt-in).
- **More bitrate presets.** 11 presets (100–5000 Mbps) instead of 5, alongside the existing 20–5000 slider.

### Fixed
- **Frozen picture after connecting (regression in 0.12.0).** Over-tightened capture queues starved ScreenCaptureKit on HiDPI/120Hz setups — SCK delivered one frame then silence, leaving a still image refreshed only by keepalives. Reverted to the proven queue sizes; verified on-device at 65–85 fps with 0 dropped frames.

---

<a id="0.12.0"></a>
## [0.12.0] - 2026-09-01

Fork release (SirRiddle/SideScreen): seven upstream PRs landed ahead of upstream, plus a latency pass end-to-end. Highlights: Pen/Draw Mode, HiDPI scaling options in macOS display settings, honest stream sizes on the wire, decoder-aware bounds, and a bounded video pipeline that can no longer fall seconds behind under WiFi congestion.

### Added
- **Pen / Draw Mode (#51).** New toggle under Touch Control on the Mac. With it on, a single pointer presses the left button the moment it touches down instead of waiting out the long-press threshold, so a stylus draws a continuous stroke in drawing apps rather than scrolling the canvas. Two-finger scroll and pinch are unchanged. Off by default. Direct-pointer input only: the touch protocol carries no pressure or tilt. Contributed by @crsxmd.
- **HiDPI scaling ladder (#63).** HiDPI virtual displays now register a ladder of logical modes, so macOS System Settings offers the "Larger Text … More Space" scaling picker for the tablet display, like a built-in Retina panel. Contributed by @meta-boy.
- **Responsive landscape settings dialog on Android (#58).** The settings dialog renders as a proper two-column layout in landscape and survives rotation instead of resetting. Contributed by @ryancooper73.
- **True stream size on the wire (#64).** The display config message now carries the actual encoded stream size; the logical desktop size travels separately to clients that opt in (protocol types 12/13, backward compatible in both directions). Touch mapping and overlay stats use the truthful size. Contributed by @meta-boy.

### Fixed
- **Left mouse button could stay stuck down (#46).** A drag that never received its touch-up — client disconnected, server stopped, touch input switched off, or the app quit mid-drag — left the left button physically pressed, so every later cursor movement dragged across the Mac until a real mouse was clicked. All of those paths now release the button (unified with Pen mode's stroke handling). Contributed by @franekmat.
- **Unreliable server startup (#57).** Starting the stream is now failure-atomic: the listener reports definitively ready/failed (10s timeout, EADDRINUSE detected), and a failed start tears down capture/server/virtual-display state instead of leaking a wedged half-started session. Contributed by @cwy433-png.
- **Stream size bounded by what the tablet can decode (#62).** The Mac now clamps the stream to the client's *sustainable* decode size (verified via `areSizeAndRateSupported`, orientation-aware), not merely the advertised ceiling. Contributed by @meta-boy.

### Performance
- **Bounded pipeline latency under congestion.** The Mac now drops non-keyframes older than 250ms instead of letting the socket buffer them unboundedly (previously latency could grow by seconds with no recovery), then requests a fresh keyframe to resync cleanly.
- **Tighter queues.** Encode backpressure 2→1 pending frame and capture queue depth 4→2 on the Mac remove up to ~50ms of stale-frame worst case per stage.
- **Truthful latency stats.** Frame age is stamped when a frame is captured, not when encoding starts — the readouts now include vsync wait, capture queue, and encode backlog.
- **WiFi QoS.** The stream socket is marked interactive-video class (DSCP/WMM), cutting queueing jitter on busy networks.
- **High-refresh panels actually run high-refresh.** Android requests the panel's highest-refresh mode while streaming — 90/120Hz tablets no longer present at 60Hz — and the frame receive loop moves to a display-priority thread, killing multi-ms scheduling spikes.
- **Smarter touch prediction.** Velocity now comes from event timestamps (not UI-thread time), direction reversals no longer overshoot, and the prediction horizon adapts to measured RTT + decoder latency instead of a fixed 12ms.
- **Decoder stall self-heals.** A stalled decoder (black screen with live stats) now rebuilds itself and requests a fresh keyframe once per session before showing any error toast.

### Installation
- **macOS (manual)**: Open `SideScreen-0.12.0-mac-universal.dmg`, drag SideScreen to Applications. If Gatekeeper says "damaged"/"cannot be opened": `sudo xattr -cr /Applications/SideScreen.app`. Requires macOS 13 (Ventura) or later.
- **Android**: Install `SideScreen-0.12.0-android.apk` (enable "Unknown sources" if needed).

---

<a id="0.11.2"></a>
## [0.11.2] - 2026-08-17

Sleep/wake reliability and camera-free pairing. The Mac now survives display sleep/wake without stranding the cursor or the stream (#42, #43), tablets without a camera can pair over WiFi by typing an 8-digit code instead of scanning a QR (#35), and a custom FPS slider lets budget tablets sit exactly at their artifact-free refresh rate (#41). The Mac app can also be installed via Homebrew now (#17).

### Added
- **Pair by code — no camera needed (#35).** The Mac shows an 8-digit one-time code under the wireless QR; on the tablet, "No camera? Enter code instead" opens a dialog for the Mac's address, port and code. Built for e-ink and other camera-less tablets. The code changes after every successful pairing, after 5 wrong attempts, and on every server start — it's a front door to the same pairing token the QR carries, so everything after pairing is unchanged. *Both apps must be updated to use it*: typing a code at an older Mac app shows a clear "Update Side Screen on the Mac" message, and older tablets simply keep pairing by QR.
- **Custom FPS (#41 follow-up).** A 15–120 Hz slider joins the 30/60/90/120 presets, for tablets that are artifact-free at, say, 45 Hz but not 60. Changing the rate while streaming rebuilds the display once the slider settles; changes that wouldn't alter the effective rate (including while Gaming Boost pins it) don't restart anything.
- **Homebrew install (#17).** `brew tap tranvuongquocdat/sidescreen && brew install --cask --no-quarantine sidescreen` — updating is a single `brew upgrade` from now on.

### Fixed
- **Cursor and capture lost after display sleep/wake (#42).** Display sleep kills the capture stream (ScreenCaptureKit error -3815), which silently degraded the session to a cursor-less fallback for the rest of its life. The capture now restarts when the screens wake and returns to the primary path; the fallback composites the cursor too. Contributed by @cwy433-png.
- **Display idle-sleep no longer interrupts streaming (#43).** The Mac holds a display-sleep assertion for the whole streaming session, so the sleep/wake cycle that stranded the cursor can't start while streaming; wake-triggered and stall-triggered restarts are also guarded so a stale restart can never resurrect capture after Stop. Contributed by @lhysilicon.
- **Rare crash while starting capture.** A restart, fallback or stop racing `setupStream()` could crash the Mac app with "Unexpectedly found nil". Contributed by @techkwon.

### Installation
- **macOS (Homebrew)**: `brew tap tranvuongquocdat/sidescreen && brew install --cask --no-quarantine sidescreen`. Requires macOS 13 (Ventura) or later.
- **macOS (manual)**: Open `SideScreen-0.11.2-mac-universal.dmg`, drag SideScreen to Applications. If Gatekeeper says "damaged"/"cannot be opened": `sudo xattr -cr /Applications/SideScreen.app`. Requires macOS 13 (Ventura) or later.
- **Android**: Install `SideScreen-0.11.2-android.apk` (enable "Unknown sources" if needed).

---

<a id="0.11.1"></a>
## [0.11.1] - 2026-07-19

Safety and quality-of-life release. Fixes the headless lockout that could force a recovery boot (#39), the remaining random black screen on reconnect (#44), and black screens on tablets whose video decoder can't keep up with high resolutions (#41) — plus display flip for teleprompter setups contributed by @peterdenham (#28).

### Added
- **Horizontal/Vertical flip (#28).** Two new toggles next to Rotation on the Mac mirror the picture left↔right and/or top↕bottom — built for teleprompter rigs. Touch input is mirrored to match. Contributed by @peterdenham. *Requires updating both the Mac app and the Android app*: with an older Android app, enabling flip shows an unflipped picture and temporarily forces landscape until the tablet is updated.
- **Decoder-aware resolution (#41).** The tablet now tells the Mac the maximum size its hardware video decoder can actually handle, and the Mac scales the stream to fit (aspect preserved). High resolutions + HiDPI no longer black-screen on budget tablets — they just stream at the largest size the device can decode. Fully backward compatible in both directions. If decoding still fails, the tablet now shows a clear message naming its decoder limit instead of staying silently black.
- **Hide settings icon (#36).** New toggle in the tablet's streaming settings hides the floating settings button — handy for drawing and teleprompter use. Swipe back to reveal it for a few seconds.
- **Menu bar quick actions.** The Mac menu bar icon now shows live status (stopped / waiting / connected with device name), Start/Stop Streaming, and a USB↔Wireless mode switch — no need to open the settings window. The icon dims while the server is stopped.

### Fixed
- **Headless lockout (#39, severity 0).** After using the tablet as the Mac's only screen, the app could restore the invisible virtual display as the *main* display on the next auto-start — menu bar, dock, and keyboard focus moved to a screen nobody could see, which looked like a completely dead Mac and forced a recovery boot. Three layers of protection now guarantee a physically attached display always owns the main slot: the saved main-slot position is never re-applied while a physical display is online, the invariant is re-asserted on every display-topology change (including hot-plugging a display into a running headless Mac, which now hands the main slot back immediately), and display arrangements are no longer written into WindowServer's permanent preferences.
- **Random black screen on reconnect (#44, follow-up to #40).** Display config and codec negotiation can arrive in either order on reconnect; a decoder created with the wrong codec now recreates itself instead of silently consuming the stream forever. Contributed by @ltminh88.
- **Start button double-trigger.** Rapid double Start (menu bar or settings window) can no longer create two virtual displays or bind the port twice.

### Installation
- **macOS**: Open `SideScreen-0.11.1-mac-universal.dmg`, drag SideScreen to Applications. If Gatekeeper says "damaged"/"cannot be opened": `sudo xattr -cr /Applications/SideScreen.app`. Requires macOS 13 (Ventura) or later.
- **Android**: Install `SideScreen-0.11.1-android.apk` (enable "Unknown sources" if needed).

---

<a id="0.11.0"></a>
## [0.11.0] - 2026-06-29

Headless auto-start. The Mac host can launch at login and start streaming automatically, so a Mac with no display of its own can boot up and serve the tablet with nothing to press on the Mac — the tablet's own Connect (USB) / Reconnect (Wireless) button is the only thing you touch. Building on the headless groundwork contributed by @shhrohan (#25), reworked to keep wireless mode and the existing settings UI intact, and to start the server *declaratively at launch* rather than reacting to USB plug/unplug events.

### Added
- **Launch at Login.** Registers the host as a login item (`SMAppService`) so it starts silently in the background after you log in. New toggle in the Settings → "Startup" group.
- **Auto-start streaming on launch + Startup mode.** When enabled, the server starts automatically when the app opens, in the connection mode (USB or Wireless) you choose. The server then stays up and listens; the tablet connects/reconnects whenever, with no action required on the Mac.
- **Self-healing USB bridge.** `adb reverse` is now re-established automatically whenever a device is present but the forward is missing (replug, adb-server restart, …), instead of only on the USB connect edge.

### Notes
- The server lifecycle is no longer tied to USB plug/unplug — it does not auto-stop on disconnect, so the virtual display (and your window layout) persists across tablet reconnects. The tablet's existing Connect / Reconnect buttons remain the connection path; nothing on the Mac needs pressing.
- First-time setup still needs a screen once (to grant Screen Recording permission); afterwards the Mac can run fully headless. For wireless headless use, pin the Mac to a static IP / DHCP reservation — automatic discovery (mDNS) is still planned.

### Installation
- **macOS**: Open `SideScreen-0.11.0-mac-universal.dmg`, drag SideScreen to Applications. If Gatekeeper says "damaged"/"cannot be opened": `sudo xattr -cr /Applications/SideScreen.app`. Requires macOS 13 (Ventura) or later.
- **Android**: Install `SideScreen-0.11.0-android.apk` (enable "Unknown sources" if needed).

---

<a id="0.10.1"></a>
## [0.10.1] - 2026-06-12

Wireless connection fix. Several people reported the tablet connecting at the TCP level but the Mac never responding — the loading screen hung forever and only flipped to "Couldn't reach Mac" when the server stopped. This was most common on mobile hotspots and carrier-NAT networks. Contributed by @akashraj9828 (#26, closes #10).

### Fixed
- **Wireless connection hangs in "Connecting…" on many networks.** The Mac host enabled TCP Fast Open on its listener, but the Android client uses standard TCP (no TFO). On networks with middleboxes (mobile hotspot, carrier NAT), the connection's `NWConnection` stayed in `.preparing` and never reached `.ready`, so the auth handshake never ran and the Mac stayed silent at the application layer — even though the TCP handshake itself completed. Removing the Fast Open option lets the connection establish normally. USB was unaffected (loopback has no middleboxes), which is why it always worked. `noDelay` (Nagle's algorithm disabled) — the optimization that actually matters for streaming latency — is kept.

### Installation
- **macOS**: Open `SideScreen-0.10.1-mac-universal.dmg`, drag SideScreen to Applications. If Gatekeeper says "damaged"/"cannot be opened": `sudo xattr -cr /Applications/SideScreen.app`. Requires macOS 13 (Ventura) or later.
- **Android**: Install `SideScreen-0.10.1-android.apk` (enable "Unknown sources" if needed).

---

<a id="0.10.0"></a>
## [0.10.0] - 2026-06-12

Compatibility release: H.264 fallback for tablets that have no HEVC decoder (e-ink devices like the Onyx Boox line), macOS 13 Ventura support for older Intel Macs, and a custom-resolution Apply that actually applies.

### Added
- **H.264 fallback for devices without an HEVC decoder.** Side Screen streamed HEVC only, so tablets whose firmware ships no HEVC decoder (e.g. Onyx Boox Nova Air C) connected fine but showed a black screen — frames arrived, nothing could decode them. The Android client now probes `MediaCodecList` once at connect and, when HEVC is missing, advertises it to the Mac, which switches the encoder to H.264 (Main profile) and clamps the encode resolution to the 1920×1088 floor that every AVC hardware decoder meets — preserving aspect ratio, 16-aligned. Devices with HEVC keep streaming HEVC exactly as before; the fallback only activates where today there was nothing. Thanks to Devin Lange for the report and the adb diagnostics that pinned the root cause.
- **macOS 13 (Ventura) support.** The deployment target dropped from macOS 14 to 13, so 2017+ Intel Macs stuck on Ventura can run the host. The binary was already universal (arm64 + x86_64); only one macOS 14-only API stood in the way. App-bundle metadata (`LSMinimumSystemVersion`) now matches. Heads-up: ScreenCaptureKit and the virtual-display private API are less battle-tested on 13 — reports welcome.

### Fixed
- **Custom resolution "Apply" did nothing.** Three stacked bugs: the W/H fields only committed their text when you pressed Return (clicking Apply read stale values, and locale formatting injected grouping separators like "1.920"); nothing listened for resolution changes while the server ran, so even a committed change sat idle until a manual stop/start; and out-of-range values were rejected silently. Now Apply reads exactly what you typed, the server restarts itself (~2 s, the tablet reconnects) whenever the resolution changes mid-run — picker rows included — the applied custom value shows up highlighted in the resolution list, and out-of-range input disables Apply and shows the supported range (640–7680 × 480–4320).

### Notes
- Two new wire-protocol messages (`9` client-is-AVC-only, `10` codec-selected), both strictly opt-in: an old Mac safely ignores type 9 (payload-free by design), and type 10 is only ever sent to clients that asked. Every mixed old/new pairing on HEVC-capable devices behaves byte-identically to 0.9.1. The one combination that still can't stream — AVC-only tablet against an old Mac — now shows "update the Mac app" on the tablet instead of a silent black screen. Update both sides to get the fallback.
- H.264 is a less efficient codec than HEVC; on AVC-only devices expect the clamped resolution (e.g. a 1872×1404 panel streams at 1440×1088) and slightly softer text than an HEVC device would get. That trade buys a working screen on hardware that previously had none.

### Installation
- **macOS**: Open `SideScreen-0.10.0-mac-universal.dmg`, drag SideScreen to Applications. If Gatekeeper says "damaged"/"cannot be opened": `sudo xattr -cr /Applications/SideScreen.app`. Now requires macOS 13 (Ventura) or later — was 14.
- **Android**: Install `SideScreen-0.10.0-android.apk` (enable "Unknown sources" if needed).

---

<a id="0.9.1"></a>
## [0.9.1] - 2026-05-18

Hotfix for a "cursor trail" / ghost-cursor artifact visible on shaky WiFi (e.g. iPhone hotspot) under 0.9.0. Android-only — Mac host is unchanged.

### Fixed
- **Cursor trail / ghost cursors on WiFi jitter.** When a brief WiFi burst saturated MediaCodec's input pool on Android, the decoder kept receiving P-frames whose reference state had quietly diverged from the encoder's. The mismatch painted ghost cursors at old positions until the next scheduled keyframe arrived (~1 s later). The client now **force-requests a fresh keyframe** the moment the input pool exhausts, bypassing the 1 s / 500 ms / 500 ms throttle chain that was holding recovery back — the reference rebuilds in ~150 ms instead. The pipeline keeps feeding through the recovery so the cursor stays live (a brief trail is visible while the keyframe is in flight, then it clears). A new 200 ms throttle on forced requests prevents the host being keyframe-flooded under sustained congestion.

### Installation
- **macOS**: 0.9.0 DMG works — no Mac changes in this release. Otherwise install `SideScreen-0.9.1-mac-universal.dmg` and run `sudo xattr -cr /Applications/SideScreen.app` if Gatekeeper complains.
- **Android**: Install `SideScreen-0.9.1-android.apk` (enable "Unknown sources" if needed).

---

<a id="0.9.0"></a>
## [0.9.0] - 2026-05-18

Stream resilience pass — faster recovery after backgrounding/reconnect, less lag pile-up on rapidly changing content, and two latent bugs squashed in the wire layer. Contributed by @luisdavim (#16, relates to #13).

### Added
- **Keyframe tracking and recovery**. The Android client now parses per-frame metadata from the Mac host (keyframe flag + capture timestamp), waits for a fresh keyframe before feeding the decoder after startup or codec error, and explicitly requests a keyframe from the host on demand. Returning to Side Screen from home / multi-task now recovers in ~50–100 ms instead of staying garbled until the next scheduled keyframe (~1 s). An opt-in handshake message keeps older clients on the legacy frame format so mixed versions still work.
- **Stale decoder-output drop**. When the decoder's output queue piles up under heavy scenes (fast terminal scroll, large window scroll, etc.), frames whose decoder-pipeline latency exceeds 100 ms are dropped rather than rendered. Cursor and touch feel stay live instead of slowly trailing reality.

### Fixed
- **Touch thread priority was being set on the wrong thread.** `Executors.newSingleThreadExecutor` runs the thread factory on the caller, so the `Process.setThreadPriority(THREAD_PRIORITY_DISPLAY)` call inside the factory was elevating whichever thread happened to call `connect()` instead of `TouchThread` itself. The priority call now runs from inside the worker, so touch handling actually gets the boost under CPU pressure.
- **Coalesced messages on the Mac host could silently lose touch/ping events.** The Mac input loop read up to 22 bytes per receive and processed only the first message; when TCP combined a touch frame plus a ping into one segment, the trailing message was dropped. Replaced with a buffered parser that consumes one message at a time and keeps the rest for the next round.
- **Async diagnostic log writes.** `DiagLog` no longer blocks on file I/O on the calling thread — writes run on a dedicated single-thread executor. Helps on devices where the previous synchronous `appendText` showed up in input latency profiles.

### Notes
- This release adds three new wire-protocol message types (`6` video-frame-with-metadata, `7` keyframe-request, `8` client-supports-metadata) but keeps the legacy type `0` path. Mixed pairs are safe: a new Android client + old Mac host falls back to legacy frames; a new Mac host + old Android client never sees the new types because the client doesn't advertise capability. Update both sides to get the recovery benefits.

### Installation
- **macOS**: Open `SideScreen-0.9.0-mac-universal.dmg`, drag SideScreen to Applications. If Gatekeeper says "damaged"/"cannot be opened": `sudo xattr -cr /Applications/SideScreen.app`
- **Android**: Install `SideScreen-0.9.0-android.apk` (enable "Unknown sources" if needed).

---

<a id="0.8.1"></a>
## [0.8.1] - 2026-05-12

Small fix on top of the 0.8.0 wireless release. Wireless mode (QR pairing, auto-reconnect, paired-devices management) and everything else from 0.8.0 stay the same — this patch only fixes a UI bug in the Mac Status section.

### Fixed
- **Info tooltips next to status rows now show their hint text.** Clicking the `ⓘ` icon next to a status row previously opened an empty horizontal bar instead of the explanation. Now it pops up the hint properly (e.g. what "ADB reverse" or "Listening on" actually mean).

### Installation
- **macOS**: Open `SideScreen-0.8.1-mac-universal.dmg`, drag SideScreen to Applications. If Gatekeeper says "damaged"/"cannot be opened": `sudo xattr -cr /Applications/SideScreen.app`
- **Android**: APK from 0.8.0 still works — no Android changes in this release. Otherwise install `SideScreen-0.8.1-android.apk` (enable "Unknown sources" if needed).

---

<a id="0.8.0"></a>
## [0.8.0] - 2026-05-09

Wireless connection mode — Android client can now connect to the Mac host over WiFi LAN via one-time QR pairing, no USB cable required. USB mode unchanged and remains the default.

### Added
- **Wireless mode** — pair via QR scan, auto-reconnect on every launch, secure by token. Built on the same short-GOP encoder pipeline that landed in 0.7.0, so quality matches USB whenever your WiFi is healthy.
- **Mode-aware status checklist** — Mac status section now adapts to your connection mode. USB mode tells you when ADB is missing (with the `brew install` command right there). Wireless mode shows your WiFi state and listening address.
- **Paired devices on Mac** — see every tablet you've paired with, forget devices individually, or rotate the auth token to revoke access for all of them at once.

### Changed
- Android connection screen now has a top-level **USB / Wireless** segmented switcher. Manual host/port entry stays in the USB tab unchanged.
- **Default port changed from 8888 to 54321** (8888 collides with HP printers, Splunk, Jupyter, and many dev tools — fresh installs now default to 54321; existing users keep their saved value).
- Status section rows now have an `info.circle` icon next to each label — hover to see what the row means and how to fix it.

### Notes
- Wireless adds 10–50 ms of latency depending on WiFi quality. For text/web/video it's not noticeable. For drawing precision or fast-paced gaming, USB still wins.
- The token authorizing wireless connections is generated on first launch and stored locally — anyone with your Mac's QR can pair, so don't share it broadcast-style. "Reset Token" on Mac revokes all paired devices.

### Installation
- **macOS**: Open `SideScreen-0.8.0-mac-universal.dmg`, drag SideScreen to Applications. If Gatekeeper says "damaged"/"cannot be opened": `sudo xattr -cr /Applications/SideScreen.app`
- **Android**: Install `SideScreen-0.8.0-android.apk` (enable "Unknown sources" if needed). Wireless mode requires camera permission to scan the pairing QR.
- **First wireless pairing**: open Side Screen on Mac → toggle to Wireless tab → scan the displayed QR with the Android app's Wireless tab.

---

<a id="0.7.1"></a>
## [0.7.1] - 2026-05-06

Hotfix — Mac app was being quarantined as malware by macOS XProtect on install.

### Fixed
- **Mac app flagged as virus and auto-moved to Trash on 0.7.0**: the new "Reset Permission" helper from #8 spawned `tccutil reset ScreenCapture <bundle-id>` from inside the app. This is the exact pattern XProtect's YARA rules use to detect TCC-bypass malware (Atomic Stealer / Cthulhu Stealer family). Combined with the existing ad-hoc signature and `disable-library-validation` / `allow-unsigned-executable-memory` entitlements, the binary scored high enough to be quarantined automatically. The auto-reset feature has been removed; stale-TCC handling is back to 0.6.8 behavior — users who hit it after a reinstall need to remove the SideScreen entry manually under System Settings → Privacy & Security → Screen Recording. All other 0.7.0 improvements (short-GOP encoding, instant decode handshake, default 60 Hz, touch parsing gate, Arrange Displays shortcut, decoder latency log) are preserved.

### Installation
- **macOS**: Open `SideScreen-0.7.1-mac-universal.dmg`, drag SideScreen to Applications. If Gatekeeper says "damaged" or "cannot be opened": `sudo xattr -cr /Applications/SideScreen.app`
- **Android**: Install `SideScreen-0.7.1-android.apk` (enable "Unknown sources" if needed)
- **If you installed 0.7.0 and the app was moved to Trash by macOS**: empty Trash first, then download 0.7.1 fresh — the 0.7.0 binary was rejected by XProtect, redownloading the same file won't help. After installing 0.7.1, run the `xattr -cr` command above.

---

<a id="0.7.0"></a>
## [0.7.0] - 2026-05-05

User-experience improvements (permission recovery, display arrangement) and pipeline performance work to reduce input lag on high-resolution tablets.

### Fixed
- **Stuck Screen Recording permission after reinstall** (#8): when macOS holds onto a stale TCC entry from a previous SideScreen install, `CGRequestScreenCaptureAccess()` no-ops silently and the user is locked out. The Status section now detects this state (preflight returns false despite a previous successful grant), surfaces a "Permission stuck" banner, and offers a one-click "Reset Permission" button that runs `tccutil reset ScreenCapture com.sidescreen.app`. If the spawn fails, a fallback banner shows the exact command with a Copy button.
- **Input lag on dynamic content / high-res tablets** (#13): the encoder previously used all-intra (every frame a keyframe), producing 3-5x more data per frame than necessary. This saturated tablet decode/compose pipelines at high panel resolutions and starved Mac WindowServer rendering when capturing fast-changing content. Switched to short-GOP IPP encoding (1 keyframe per second, P-frames in between), which keeps frame-loss recovery within 1 second over reliable USB-C TCP while dramatically lowering per-frame work end-to-end.
- **Touch parsing wasted CPU when touch was disabled**: incoming touch frames from the client were parsed and dispatched to the main queue even when host-side touch control was off; only the `guard` in the handler discarded them. Touch frames now drop early without parsing or dispatch when `touchEnabled` is off; ping/pong continues unaffected.
- **Slow first frame after client connects on idle screen**: with short-GOP encoding, a client connecting during a static screen would wait up to a full second for the next scheduled keyframe before its decoder could start. The host now forces an IDR keyframe the moment a client appears, replays the last cached pixel buffer if capture is currently idle, and drops orphan P-frames at the streaming server until that first keyframe is sent — so a fresh decoder always starts on a sync frame. (Cherry-picked from #15 — thanks to @luisdavim for the contribution and @busybox11 for testing.)

### Changed
- **Default refresh rate is now 60 Hz** for new installs (was 120 Hz). 120 fps stream on a 120 Hz tablet leaves zero VSync headroom — any pipeline jitter immediately queues frames. 60 fps gives 2:1 headroom on 120 Hz panels and a 16.7 ms budget on 60 Hz panels. Existing users keep their saved value; users can still opt back to 120 from settings.
- **Display Configuration UI**: refresh-rate selector moved into its own section, full-width custom buttons replace the native segmented picker, and the resolution list height now adapts to whether "Show all" is on.

### Added
- **"Arrange Displays…" shortcut** (#12) in the Display Configuration section. Opens System Settings → Displays directly on the arrangement pane.
- **Decoder pipeline latency log** on the Android client. Every 60 output frames, DiagLog records average/max decoder input-to-output latency plus available input buffer count, so users reporting lag can attach a log that pinpoints whether the bottleneck is decoder queuing, compose/present, or upstream Mac.

---

<a id="0.6.8"></a>
## [0.6.8] - 2026-03-18

Bug fixes — connection reliability and stream stability.

### Fixed
- **ADB race condition on first connect**: `setupADBReverse()` now completes before the streaming server starts. Previously, the server could begin listening before the ADB tunnel was established, causing the tablet to show "Mac Server Running" in red on first install. Includes automatic retry (up to 3×) to handle first-time USB authorization delays.
- **SCStream false-positive restart on idle screen**: When the display was idle (no content changes), macOS stops delivering frames as an optimization. The frame flow monitor incorrectly treated this as a stream crash and triggered unnecessary restarts, eventually falling back to CGDisplayStream. The monitor now sends a keepalive frame from the last captured buffer instead of restarting. Real SCStream errors are still handled via the error delegate.

---

<a id="0.6.5"></a>
## [0.6.5] - 2026-03-17

HiDPI support and Universal Binary.

### Added
- **HiDPI / Retina mode**: Virtual display now supports HiDPI scaling. macOS renders at 2× physical pixels for sharp, Retina-quality output — even at lower logical resolutions (e.g. choose 1280×800 logical on a 2K tablet for comfortable UI size with full sharpness).
- **Universal Binary**: Mac app now ships as a Universal Binary (arm64 + x86_64), supporting both Apple Silicon and Intel Macs natively.

---

<a id="0.6.2"></a>
## [0.6.2] - 2026-03-17

Universal Binary build system.

### Changed
- Build pipeline updated to produce Universal Binary (arm64 + x86_64).

---

<a id="0.5.2"></a>
## [0.5.2] - 2026-02-21

Documentation update — ADB prerequisite instructions.

### Added
- ADB installation guide in README and website for users who don't have `adb` installed (Homebrew + `android-platform-tools`)
- Clarified that the Mac app requires `adb` to show "Running" status

### Website
- Added ADB prerequisite note to download section

---

<a id="0.2.3"></a>
## [0.2.3] - 2026-02-19

Packaging and documentation fixes.

### Fixed
- Ad-hoc code signing for macOS DMG to reduce Gatekeeper issues
- Gatekeeper workaround (`xattr -cr`) added to website, README, and release notes
- Removed outdated `TAASD` folder references from README and CONTRIBUTING
- Simplified installation guide — users download from GitHub Releases instead of building from source
- Removed redundant terminal code block from website "How It Works" section

---

<a id="0.2.2"></a>
## [0.2.2] - 2026-02-19

Bug fixes and UX improvements for website and DMG installer.

### Fixed
- DMG installer now includes Applications folder shortcut for drag-and-drop installation
- Theme toggle button vertically centered in website header
- Hero action buttons no longer overlap with stats section above
- Removed outdated `adb reverse` manual instructions — Mac app handles port forwarding automatically

### Improved
- Faster scroll-in animations (0.6s → 0.3s) for snappier website experience
- Updated website FAQ and README to reflect automatic ADB setup

---

<a id="1.1.0"></a>
## [1.1.0] - 2026-02-19

Performance overhaul targeting sub-30ms end-to-end latency.

### Performance Improvements
- SCStream `queueDepth` optimization (-33ms worst-case capture latency)
- Async MediaCodec API with Choreographer vsync alignment on Android
- Pipeline decoupling: capture, encode, and send stages now run independently
- Timestamp accuracy fixes on both macOS and Android
- TCP_NODELAY and BufferedInputStream optimizations for network layer
- Touch path latency reduction (removed verbose logging from hot path)

### Developer Experience
- SwiftLint integration for macOS codebase
- ktlint integration for Android codebase
- GitHub Actions CI/CD for automated builds and lint checks
- Professional README with badges, hero section, and structured docs

### Website
- Updated performance claims to reflect <30ms latency target
- Added hero stats section with latency, FPS, and codec info
- Placeholder image instructions for all screenshot locations

---

<a id="1.0.0"></a>
## [1.0.0] - 2025-12-27

Initial public release of Side Screen.

### Features

#### macOS Host
- Virtual display creation using CGVirtualDisplay API
- Screen capture with ScreenCaptureKit
- H.265/HEVC hardware encoding via VideoToolbox
- TCP streaming server (port 8888)
- Settings window with Apple design language
  - Resolution selection (1920x1200, 1920x1080, custom)
  - Frame rate options (30, 60, 90, 120 FPS)
  - Bitrate control (10-50 Mbps)
  - Quality presets (Low, Medium, High)
- Gaming Boost mode for optimized low-latency streaming
- Menu bar integration with real-time performance stats

#### Android Client
- H.265/HEVC hardware decoding via MediaCodec
- TCP client with automatic reconnection
- Full-screen video rendering
- Touch input with prediction for latency compensation
- Floating draggable settings button
- Real-time stats overlay (FPS, bitrate, resolution)
- Performance mode for sustained CPU/GPU performance
- Device rotation support
- Material Design 3 UI

### Technical Highlights
- Hardware-accelerated video pipeline on both platforms
- TCP_NODELAY for minimum network latency
- Frame dropping for frames older than 50ms
- Input prediction using linear extrapolation
- High-priority threads for display operations
- Choreographer-based vsync alignment on Android

---

## Version History Format

Each release follows this format:

```
## [Version] - YYYY-MM-DD

### New Features
- Feature descriptions

### Improvements
- Performance and UX improvements

### Bug Fixes
- Bug fix descriptions

### Breaking Changes
- Any breaking changes (if applicable)
```

---

[Unreleased]: https://github.com/tranvuongquocdat/SideScreen/compare/0.6.8...HEAD
[0.6.8]: https://github.com/tranvuongquocdat/SideScreen/compare/0.6.5...0.6.8
[0.6.5]: https://github.com/tranvuongquocdat/SideScreen/compare/0.6.2...0.6.5
[0.6.2]: https://github.com/tranvuongquocdat/SideScreen/compare/0.5.2...0.6.2
[0.5.2]: https://github.com/tranvuongquocdat/SideScreen/compare/0.2.3...0.5.2
[0.2.3]: https://github.com/tranvuongquocdat/SideScreen/compare/0.2.2...0.2.3
[0.2.2]: https://github.com/tranvuongquocdat/SideScreen/compare/0.2.1...0.2.2
[0.2.1]: https://github.com/tranvuongquocdat/SideScreen/compare/0.2.0...0.2.1
[0.2.0]: https://github.com/tranvuongquocdat/SideScreen/compare/0.1.0...0.2.0
[0.12.7]: https://github.com/SirRiddle/SideScreen/compare/0.12.6...0.12.7
[0.12.6]: https://github.com/SirRiddle/SideScreen/compare/0.12.5...0.12.6
[0.12.5]: https://github.com/SirRiddle/SideScreen/compare/0.12.4...0.12.5
[0.12.4]: https://github.com/SirRiddle/SideScreen/compare/0.12.3...0.12.4
[0.12.3]: https://github.com/SirRiddle/SideScreen/compare/0.12.2...0.12.3
[0.1.0]: https://github.com/tranvuongquocdat/SideScreen/releases/tag/0.1.0

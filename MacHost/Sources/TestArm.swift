import Foundation
import os

// THROWAWAY TEST BUILD ONLY - never merge.
// The combination under test is read twice a second from /tmp/sidescreen.arm,
// for example "i2+d6+ll+f2+kw2384x1536@15+force", or "base".
//   i2      minimumFrameInterval 1/(2 x fps)      (upstream #141)
//   dN      SCStream queueDepth N                 (upstream #141: 6)
//   ll      low-latency rate control              (upstream #134, 62c6564)
//   fN      up to N frames in the encoder at once (upstream #134: 2)
//   kwWxH@F keep-warm with this frame size and rate (F 0 = open session only)
//   gap     keep-warm waits until no real frame is being encoded
//   novid   keep-warm also runs alongside evenly paced video
//   force   keep-warm ignores the input-recency rule (synthetic activity)
struct TestArm: Equatable {
    var name = "base"
    var intervalDivisor = 1
    var queueDepth = 4
    var lowLatency = false
    var maxInFlight = 1
    var warmWidth = 0
    var warmHeight = 0
    var warmFps = 0.0
    var force = false
    var gap = false
    var sparesVideo = true
    var warm: Bool { warmWidth > 0 }

    static let path = "/tmp/sidescreen.arm"
    private static let lock = OSAllocatedUnfairLock(initialState: TestArm())
    static var current: TestArm { lock.withLock { $0 } }
    static func set(_ arm: TestArm) { lock.withLock { $0 = arm } }

    static func readFile() -> TestArm? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        return parse(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Nil for anything unknown or out of range, so a typo can't pass as a result.
    static func parse(_ text: String) -> TestArm? {
        var arm = TestArm()
        arm.name = text
        for part in text.split(separator: "+").map(String.init) where part != "base" {
            if part == "ll" {
                arm.lowLatency = true
            } else if part == "force" {
                arm.force = true
            } else if part == "gap" {
                arm.gap = true
            } else if part == "novid" {
                arm.sparesVideo = false
            } else if part.hasPrefix("kw") {
                let halves = part.dropFirst(2).split(separator: "@")
                let size = (halves.first ?? "").split(separator: "x").compactMap { Int($0) }
                guard halves.count == 2, size.count == 2, let fps = Double(halves[1]),
                      size.allSatisfy({ (64...4096).contains($0) }), fps == 0 || (0.5...60).contains(fps) else { return nil }
                arm.warmWidth = size[0]
                arm.warmHeight = size[1]
                arm.warmFps = fps
            } else if let value = Int(part.dropFirst()), (1...8).contains(value) {
                switch part.first {
                case "i": arm.intervalDivisor = value
                case "d" where value >= 3: arm.queueDepth = value
                case "f": arm.maxInFlight = value
                default: return nil
                }
            } else {
                return nil
            }
        }
        return text.isEmpty ? nil : arm
    }
}

/// One line per frame, so the comparison can compute percentiles:
/// "a <unix time> <ms>" is the age when it was sent, "c <unix time> <ms>" the
/// wait inside ScreenCaptureKit. Goes to /tmp/sidescreen.ages twice a second;
/// what is left when the app quits is lost. Emptied when the first stream of a
/// launch starts.
final class FrameTrace: @unchecked Sendable {
    static let shared = FrameTrace()
    private static let path = "/tmp/sidescreen.ages"
    private let queue = DispatchQueue(label: "FrameTrace", qos: .utility)
    private let buffer = OSAllocatedUnfairLock(initialState: "")
    private let timer: DispatchSourceTimer

    private init() {
        FileManager.default.createFile(atPath: Self.path, contents: nil)
        let file = FileHandle(forWritingAtPath: Self.path)
        debugLog(file == nil ? "TEST trace failed: can't open \(Self.path)" : "TEST trace started")
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.5, repeating: 0.5, leeway: .milliseconds(50))
        timer.setEventHandler { [buffer] in
            let text = buffer.withLock { text -> String in
                defer { text = "" }
                return text
            }
            guard !text.isEmpty else { return }
            do {
                try file?.write(contentsOf: Data(text.utf8))
            } catch {
                debugLog("TEST trace failed: \(error.localizedDescription)")
            }
        }
        timer.resume()
    }

    func note(_ kind: String, ageNs: UInt64) {
        let line = String(format: "%@ %.3f %.2f\n", kind, Date().timeIntervalSince1970, Double(ageNs) / 1_000_000)
        buffer.withLock { $0 += line }
    }
}

/// Once a second: frames ScreenCaptureKit delivered, and how long each one had
/// waited since its display refresh. The "Pipeline" frame age starts only after that.
final class CaptureLagStats: @unchecked Sendable {
    private let lock = NSLock()
    private var lags: [Double] = []
    private var windowStart = DispatchTime.now().uptimeNanoseconds

    func note(displayTime: UInt64, arrival: UInt64) {
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        let shown = displayTime * UInt64(base.numer) / UInt64(base.denom)
        FrameTrace.shared.note("c", ageNs: arrival > shown ? arrival - shown : 0)
        let line: String? = lock.withLock {
            // A late callback from the previous capture can be older than the window.
            guard arrival >= windowStart else { return nil }
            lags.append(arrival > shown ? Double(arrival - shown) / 1_000_000 : 0)
            let elapsed = Double(arrival - windowStart) / 1_000_000_000
            guard elapsed >= 1 else { return nil }
            let sorted = lags.sorted()
            let mean = sorted.reduce(0, +) / Double(sorted.count)
            let p90 = sorted[min(sorted.count - 1, sorted.count * 9 / 10)]
            let text = String(format: "Capture: %.1ffps, lag avg %.1fms p90 %.1fms", Double(sorted.count) / elapsed, mean, p90)
            lags.removeAll(keepingCapacity: true)
            windowStart = arrival
            return text
        }
        if let line { debugLog(line) }
    }
}

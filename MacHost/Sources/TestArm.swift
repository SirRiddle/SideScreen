import Foundation
import os

// THROWAWAY TEST BUILD ONLY - never merge.
// The combination under test is read twice a second from /tmp/sidescreen.arm,
// for example "rule+force+i2", or "base" (no keep-warm, today's capture values).
//   rule    keep-warm as it is meant to ship
//   sNN     frames of NN ms or more count as slow (10 to 40, default 18)
//   always  keep-warm without waiting for slow frames
//   force   keep-warm takes synthetic activity for user input
//   i2      minimumFrameInterval 1/(2 x fps)      (upstream #141)
//   dN      SCStream queueDepth N, 3 to 8         (upstream #141: 6)
struct TestArm: Equatable {
    var name = "base"
    var warm = false
    var always = false
    var slowEncodeNs: UInt64 = 18_000_000
    var force = false
    var intervalDivisor = 1
    var queueDepth = 4

    static let path = "/tmp/sidescreen.arm"
    private static let lock = OSAllocatedUnfairLock(initialState: TestArm())
    static var current: TestArm { lock.withLock { $0 } }
    static func set(_ arm: TestArm) { lock.withLock { $0 = arm } }

    static func readFile() -> TestArm? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        return parse(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Nil for anything unknown, so a typo can't pass as a result.
    static func parse(_ text: String) -> TestArm? {
        var arm = TestArm()
        arm.name = text
        for part in text.split(separator: "+") {
            switch part {
            case "base": break
            case "rule": arm.warm = true
            case "always":
                arm.warm = true
                arm.always = true
            case "force": arm.force = true
            case "i2": arm.intervalDivisor = 2
            case "d3", "d4", "d5", "d6", "d7", "d8": arm.queueDepth = Int(part.dropFirst()) ?? 4
            default:
                guard part.hasPrefix("s"), let limit = UInt64(part.dropFirst()), (10...40).contains(limit) else { return nil }
                arm.slowEncodeNs = limit * 1_000_000
            }
        }
        return text.isEmpty ? nil : arm
    }
}

/// One line per frame, so the comparison can compute percentiles:
/// "a <unix time> <ms>" is the age when it was sent, "c <unix time> <ms>" the
/// wait inside ScreenCaptureKit, "e <unix time> <ms>" the time in the encoder. Goes to /tmp/sidescreen.ages twice a second;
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

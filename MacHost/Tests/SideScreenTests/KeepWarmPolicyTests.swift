import XCTest
@testable import SideScreen

final class KeepWarmPolicyTests: XCTestCase {
    private let ms: UInt64 = 1_000_000
    private let longAgo: UInt64 = 3_600_000_000_000
    /// Arbitrary uptime; the policy must not assume it starts near zero.
    private let t0: UInt64 = 86_400_000_000_000

    /// Feeds `count` frames `every` ms apart and returns the last frame's time.
    @discardableResult
    private func feed(_ policy: inout KeepWarmPolicy, from start: UInt64, count: Int, every step: UInt64) -> UInt64 {
        var now = start
        for i in 0..<count {
            now = start + UInt64(i) * step * ms
            policy.noteFrame(at: now)
        }
        return now
    }

    func testDoesNotRunBeforeAnyFrame() {
        XCTAssertFalse(KeepWarmPolicy().shouldRun(at: t0, inputAgeNs: 0))
    }

    func testRunsFromTheFirstFrameAfterInput() {
        var policy = KeepWarmPolicy()
        policy.noteFrame(at: t0)
        XCTAssertTrue(policy.shouldRun(at: t0, inputAgeNs: 5 * ms))
    }

    func testStopsShortlyAfterTheLastFrame() {
        var policy = KeepWarmPolicy()
        policy.noteFrame(at: t0)
        let linger = KeepWarmPolicy.frameLingerNs
        XCTAssertTrue(policy.shouldRun(at: t0 + linger - 1, inputAgeNs: linger - 1))
        XCTAssertFalse(policy.shouldRun(at: t0 + linger, inputAgeNs: 0))
    }

    func testGapsBetweenKeystrokesDoNotStopIt() {
        var policy = KeepWarmPolicy()
        for key in 0..<10 {
            let now = t0 + UInt64(key) * 400 * ms
            policy.noteFrame(at: now)
            XCTAssertTrue(policy.shouldRun(at: now + 399 * ms, inputAgeNs: 399 * ms))
        }
    }

    func testBlinkingCaretWithoutInputDoesNotRun() {
        var policy = KeepWarmPolicy()
        // Two redraws a second for a minute, nobody typing.
        let last = feed(&policy, from: t0, count: 120, every: 500)
        XCTAssertFalse(policy.shouldRun(at: last, inputAgeNs: longAgo))
        // The next key press brings it back.
        XCTAssertTrue(policy.shouldRun(at: last, inputAgeNs: 5 * ms))
    }

    func testFadingCaretWithoutInputDoesNotRun() {
        var policy = KeepWarmPolicy()
        let last = feed(&policy, from: t0, count: 600, every: 50) // 20 fps
        XCTAssertFalse(policy.shouldRun(at: last, inputAgeNs: longAgo))
    }

    func testFastMotionRunsWithoutInput() {
        for step: UInt64 in [8, 11] { // about 120 and 90 fps
            var policy = KeepWarmPolicy()
            let last = feed(&policy, from: t0, count: 300, every: step)
            XCTAssertTrue(policy.shouldRun(at: last, inputAgeNs: longAgo), "\(step) ms apart")
        }
    }

    /// Evenly paced video is fast by itself; the keep-warm only gets in its way.
    func testVideoNobodyTouchesDoesNotRun() {
        for step: UInt64 in [16, 33, 41] { // about 60, 30 and 24 fps
            var policy = KeepWarmPolicy()
            let last = feed(&policy, from: t0, count: 300, every: step)
            XCTAssertFalse(policy.shouldRun(at: last, inputAgeNs: longAgo), "\(step) ms apart")
            XCTAssertTrue(policy.shouldRun(at: last, inputAgeNs: 0), "\(step) ms apart, in use")
        }
    }

    func testMotionThatStoppedNoLongerCountsAsContinuous() {
        var policy = KeepWarmPolicy()
        let last = feed(&policy, from: t0, count: 300, every: 8)
        XCTAssertFalse(policy.shouldRun(at: last + KeepWarmPolicy.denseWindowNs, inputAgeNs: longAgo))
    }

    func testSparseFramesStopCountingWhenTheInputIsTooOld() {
        var policy = KeepWarmPolicy()
        policy.noteFrame(at: t0)
        let limit = KeepWarmPolicy.inputLingerNs
        XCTAssertTrue(policy.shouldRun(at: t0, inputAgeNs: limit - 1))
        XCTAssertFalse(policy.shouldRun(at: t0, inputAgeNs: limit))
    }

    func testContinuousMotionNeedsEveryFrameInsideTheWindow() {
        let count = KeepWarmPolicy.denseFrameCount
        var policy = KeepWarmPolicy()
        feed(&policy, from: t0, count: count - 1, every: 1)
        XCTAssertFalse(policy.shouldRun(at: t0 + 100 * ms, inputAgeNs: longAgo), "one frame short")

        feed(&policy, from: t0 + 100 * ms, count: 1, every: 1)
        let window = KeepWarmPolicy.denseWindowNs
        XCTAssertTrue(policy.shouldRun(at: t0 + window - 1, inputAgeNs: longAgo))
        XCTAssertFalse(policy.shouldRun(at: t0 + window, inputAgeNs: longAgo), "oldest frame left the window")
    }

    /// The Mac can wake (Power Nap) while its displays stay off.
    func testSystemWakeAloneDoesNotLiftDisplaySleep() {
        var policy = KeepWarmPolicy()
        policy.setBlocked(true, by: .displayAsleep)
        policy.setBlocked(true, by: .systemAsleep)
        policy.setBlocked(false, by: .systemAsleep)
        policy.noteFrame(at: t0)
        XCTAssertFalse(policy.shouldRun(at: t0, inputAgeNs: 0))
    }

    func testEveryBlockerStopsItAndFramesMeanwhileAreIgnored() {
        for blocker: KeepWarmPolicy.Blockers in [.noClient, .displayAsleep, .systemAsleep, .stopped, .encoderRebuild] {
            var policy = KeepWarmPolicy()
            let last = feed(&policy, from: t0, count: 300, every: 8)
            policy.setBlocked(true, by: blocker)
            policy.noteFrame(at: last + ms)
            XCTAssertFalse(policy.shouldRun(at: last + ms, inputAgeNs: 0))

            // Lifting the blocker needs a new frame, not the old activity.
            policy.setBlocked(false, by: blocker)
            XCTAssertFalse(policy.shouldRun(at: last + 2 * ms, inputAgeNs: 0))
            policy.noteFrame(at: last + 3 * ms)
            XCTAssertTrue(policy.shouldRun(at: last + 3 * ms, inputAgeNs: 0))
        }
    }

    func testAllBlockersMustLift() {
        var policy = KeepWarmPolicy()
        policy.setBlocked(true, by: .noClient)
        policy.setBlocked(true, by: .displayAsleep)
        policy.setBlocked(false, by: .displayAsleep)
        policy.noteFrame(at: t0)
        XCTAssertFalse(policy.shouldRun(at: t0, inputAgeNs: 0))
        policy.setBlocked(false, by: .noClient)
        policy.noteFrame(at: t0)
        XCTAssertTrue(policy.shouldRun(at: t0, inputAgeNs: 0))
    }

    /// Frames are stamped on the capture queue, the check runs on another one:
    /// a frame can be newer than the check's `now`.
    func testFrameNewerThanTheCheckDoesNotUnderflow() {
        var policy = KeepWarmPolicy()
        let last = feed(&policy, from: t0, count: 300, every: 8)
        XCTAssertTrue(policy.shouldRun(at: last - 5_000 * ms, inputAgeNs: longAgo))
    }
}

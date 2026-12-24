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

    /// Plays a pattern on the 120 Hz grid with constant input and asks the way
    /// EncoderKeepWarm does: on a frame while off, on a timer while on.
    private func play(_ policy: inout KeepWarmPolicy, slots: Int, frame: (Int) -> Bool) -> (last: Bool, switches: Int) {
        var running = false
        var switches = 0
        var nextCheck: UInt64 = 0
        for slot in 0..<slots {
            let now = t0 + UInt64(slot) * 8_333_333
            let hasFrame = frame(slot)
            if hasFrame { policy.noteFrame(at: now) }
            guard now >= nextCheck, running || hasFrame else { continue }
            nextCheck = now + (running ? 83 : 50) * ms
            let run = policy.shouldRun(at: now, inputAgeNs: 0)
            if run != running {
                running = run
                switches += 1
            }
        }
        return (running, switches)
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
    func testVideoDoesNotRunEvenWhileTheMacIsInUse() {
        for step: UInt64 in [16, 33, 41] { // about 60, 30 and 24 fps
            var policy = KeepWarmPolicy()
            let last = feed(&policy, from: t0, count: 300, every: step)
            XCTAssertFalse(policy.shouldRun(at: last, inputAgeNs: longAgo), "\(step) ms apart")
            XCTAssertFalse(policy.shouldRun(at: last, inputAgeNs: 0), "\(step) ms apart, in use")
        }
    }

    /// 24 fps on a 60 Hz display: 33 and 50 ms in turn.
    func testVideoWithPulldownDoesNotRun() {
        var policy = KeepWarmPolicy()
        let run = play(&policy, slots: 1200) { [0, 4].contains($0 % 10) }
        XCTAssertFalse(run.last)
        XCTAssertLessThanOrEqual(run.switches, 2)
    }

    /// One missing frame every two seconds must not start it over and over.
    func testVideoWithDroppedFramesDoesNotKeepSwitching() {
        for every in [2, 4, 5] { // 60, 30 and 24 fps
            var policy = KeepWarmPolicy()
            let run = play(&policy, slots: 7200) { $0 % every == 0 && $0 % 240 != 0 }
            XCTAssertFalse(run.last, "every \(every) slots")
            // On until the first second shows it is video, then off for good.
            XCTAssertLessThanOrEqual(run.switches, 2, "every \(every) slots")
        }
    }

    func testFastMotionOverVideoRuns() {
        var policy = KeepWarmPolicy()
        let video = feed(&policy, from: t0, count: 100, every: 16)
        let last = feed(&policy, from: video + 8 * ms, count: 100, every: 8)
        XCTAssertTrue(policy.shouldRun(at: last, inputAgeNs: 0))
    }

    /// The end of a fast scroll has as few frames per second as a video.
    func testStaysOnWhenFastMotionEnds() {
        var policy = KeepWarmPolicy()
        let last = feed(&policy, from: t0, count: 200, every: 8)
        for wait: UInt64 in [100, 300, 500, 700, 900, 1400] {
            XCTAssertTrue(policy.shouldRun(at: last + wait * ms, inputAgeNs: wait * ms), "\(wait) ms later")
        }
    }

    /// As many frames as a video, but in bursts: ten keys a second with two to
    /// four redraws each, 17 ms or 8 ms apart.
    func testFastTypingIsNotMistakenForVideo() {
        for redraws in [[0, 2], [0, 2, 4], [0, 2, 4, 6], [0, 1, 2], [0, 1, 2, 3]] {
            var policy = KeepWarmPolicy()
            let run = play(&policy, slots: 7200) { redraws.contains($0 % 12) }
            XCTAssertTrue(run.last, "\(redraws)")
            XCTAssertEqual(run.switches, 1, "\(redraws)")
        }
    }

    /// Two or three frames back to back, 40 to 45 fps: slow scrolling.
    func testUnevenMotionRuns() {
        for (period, burst) in [(6, 2), (8, 3)] {
            var policy = KeepWarmPolicy()
            let run = play(&policy, slots: 7200) { $0 % period < burst }
            XCTAssertTrue(run.last, "\(burst) of \(period)")
            XCTAssertEqual(run.switches, 1, "\(burst) of \(period)")
        }
    }

    /// Scrolls that start and stop, with 0.8 s between them.
    func testRepeatedScrollingDoesNotSwitch() {
        var policy = KeepWarmPolicy()
        let run = play(&policy, slots: 7200) { slot in
            let phase = slot % 240
            if phase < 48 { return phase % 4 == 0 }
            return phase < 144
        }
        XCTAssertTrue(run.last)
        XCTAssertEqual(run.switches, 1)
    }

    /// The video's own frames have to leave the one-second window first.
    func testTypingAfterVideoRunsWithinASecond() {
        var policy = KeepWarmPolicy()
        let video = feed(&policy, from: t0, count: 300, every: 16)
        XCTAssertFalse(policy.shouldRun(at: video, inputAgeNs: 0))
        for key in 1...10 {
            feed(&policy, from: video + UInt64(key) * 100 * ms, count: 2, every: 8)
        }
        XCTAssertTrue(policy.shouldRun(at: video + 1008 * ms, inputAgeNs: 8 * ms))
    }

    /// Frames of a steady 60 fps video that reach the app 3 ms early and late in
    /// turn: the pace on screen counts, not the pace of arrival.
    func testVideoArrivingUnevenlyDoesNotRun() {
        var byArrival = KeepWarmPolicy()
        var byDisplay = KeepWarmPolicy()
        var last = t0
        for i in 0..<300 {
            let shown = t0 + UInt64(i) * 16_666_667
            last = shown + (i % 2 == 0 ? 1 : 7) * ms
            byArrival.noteFrame(at: last)
            byDisplay.noteFrame(at: last, shownAt: shown)
        }
        XCTAssertTrue(byArrival.shouldRun(at: last, inputAgeNs: 0), "the arrival times alone look uneven")
        XCTAssertFalse(byDisplay.shouldRun(at: last, inputAgeNs: 0))
    }

    /// A display time in the future or long ago (another clock) is not used.
    func testImpossibleDisplayTimesFallBackToArrival() {
        for wrong: UInt64 in [0, 5, t0 * 2] {
            var policy = KeepWarmPolicy()
            var last = t0
            for i in 0..<300 {
                last = t0 + UInt64(i) * 8 * ms
                policy.noteFrame(at: last, shownAt: wrong)
            }
            XCTAssertTrue(policy.shouldRun(at: last, inputAgeNs: longAgo), "\(wrong)")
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

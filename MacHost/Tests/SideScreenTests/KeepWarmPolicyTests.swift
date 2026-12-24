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

    /// A policy that has just seen enough slow encodes, at `t0`.
    private func slowPolicy() -> KeepWarmPolicy {
        var policy = KeepWarmPolicy()
        encode(&policy, [27, 27, 27], at: t0)
        return policy
    }

    /// Real frames leaving the encoder at `now` that took this many ms each.
    private func encode(_ policy: inout KeepWarmPolicy, _ took: [UInt64], at now: UInt64) {
        for time in took { policy.noteEncode(from: now - time * ms, to: now) }
    }

    /// Plays a frame pattern on the 120 Hz grid the way EncoderKeepWarm sees it:
    /// asks after a frame while off, on a timer while on. `encodeMs` gets the
    /// slot and whether the keep-warm is on.
    private func play(
        seconds: Int, inputAgeNs: UInt64 = 0, frame: (Int) -> Bool, encodeMs: (Int, Bool) -> UInt64
    ) -> (onShare: Double, starts: Int) {
        var policy = KeepWarmPolicy()
        var onSlots = 0
        var starts = 0
        for slot in 0..<(seconds * 120) {
            let now = t0 + UInt64(slot) * 8_333_333
            let hasFrame = frame(slot)
            if hasFrame {
                policy.noteFrame(at: now)
                encode(&policy, [encodeMs(slot, policy.isRunning)], at: now)
            }
            let run = policy.shouldRun(at: now, inputAgeNs: inputAgeNs)
            if policy.isRunning, !run, slot % 10 == 0 {
                policy.setRunning(false, at: now)
            } else if !policy.isRunning, run, hasFrame {
                policy.setRunning(true, at: now)
                starts += 1
            }
            if policy.isRunning { onSlots += 1 }
        }
        return (Double(onSlots) / Double(seconds * 120), starts)
    }

    /// Ten keys a second with two redraws each.
    private func typing(_ slot: Int) -> Bool { [0, 2].contains(slot % 12) }

    // MARK: - Slow frames

    func testDoesNotRunWhileFramesEncodeQuickly() {
        var policy = KeepWarmPolicy()
        for i in 0..<1000 {
            let now = t0 + UInt64(i) * 50 * ms
            policy.noteFrame(at: now)
            encode(&policy, [17], at: now)
            XCTAssertFalse(policy.shouldRun(at: now, inputAgeNs: 0))
        }
    }

    func testRunsAfterThreeSlowFrames() {
        var policy = KeepWarmPolicy()
        policy.noteFrame(at: t0)
        encode(&policy, [27, 27], at: t0)
        XCTAssertFalse(policy.shouldRun(at: t0, inputAgeNs: 0))
        encode(&policy, [27], at: t0)
        XCTAssertTrue(policy.shouldRun(at: t0, inputAgeNs: 0))
    }

    /// Fast motion on an idle Mac: every fourth frame takes about 20 ms.
    func testRunsWhenEveryFourthFrameIsSlow() {
        var policy = KeepWarmPolicy()
        policy.noteFrame(at: t0)
        encode(&policy, [7, 7, 7, 20, 7, 7, 7, 20, 7, 7, 7], at: t0)
        XCTAssertFalse(policy.shouldRun(at: t0, inputAgeNs: 0))
        encode(&policy, [20], at: t0)
        XCTAssertTrue(policy.shouldRun(at: t0, inputAgeNs: 0))
    }

    func testRareSlowFramesDoNotCount() {
        var policy = KeepWarmPolicy()
        policy.noteFrame(at: t0)
        for _ in 0..<100 {
            encode(&policy, [20, 8, 8, 8, 8, 8, 20, 8, 8, 8, 8, 8], at: t0)
            XCTAssertFalse(policy.shouldRun(at: t0, inputAgeNs: 0))
        }
    }

    func testLimitItself() {
        for (took, slow) in [(KeepWarmPolicy.slowEncodeNs - 1, false), (KeepWarmPolicy.slowEncodeNs, true)] {
            var policy = KeepWarmPolicy()
            policy.noteFrame(at: t0)
            for _ in 0..<3 { policy.noteEncode(from: t0 - took, to: t0) }
            XCTAssertEqual(policy.shouldRun(at: t0, inputAgeNs: 0), slow)
        }
    }

    /// Should a start time ever lie after the end, nothing may overflow.
    func testImpossibleTimesAreIgnored() {
        var policy = KeepWarmPolicy()
        policy.noteFrame(at: t0)
        for _ in 0..<3 { policy.noteEncode(from: t0 + ms, to: t0) }
        for _ in 0..<3 { policy.noteEncode(from: .max, to: t0) }
        XCTAssertFalse(policy.shouldRun(at: t0, inputAgeNs: 0))
    }

    // MARK: - Limited time

    func testTheFirstRunIsAShortTrial() {
        var policy = slowPolicy()
        let end = t0 + KeepWarmPolicy.trialNs
        policy.noteFrame(at: end)
        XCTAssertTrue(policy.shouldRun(at: end - 1, inputAgeNs: 0))
        XCTAssertFalse(policy.shouldRun(at: end, inputAgeNs: 0))
    }

    /// Runs a trial with `count` frames of `took` ms, then feeds `after` once
    /// the stop is `wait` ago. How long may it run from there?
    private func runLength(took: UInt64, count: Int, wait: UInt64, after: [UInt64] = [27, 27, 27]) -> UInt64 {
        var policy = slowPolicy()
        let stop = encodeWhileRunning(&policy, [took], count: count)
        policy.setRunning(false, at: stop)
        let start = stop + wait
        policy.noteFrame(at: start)
        encode(&policy, after, at: start)
        var length: UInt64 = 0
        while policy.shouldRun(at: start + length, inputAgeNs: 0) {
            length += 500 * ms
            policy.noteFrame(at: start + length)
            encode(&policy, [10], at: start + length)
        }
        return length
    }

    /// Slow without it, quick with it, slow again: now it runs for longer.
    func testRunsLongerOnlyWhenTheTrialHelpedAndFramesTurnSlowAgain() {
        let proof = KeepWarmPolicy.proofEncodes
        let soon = 1_000 * ms
        XCTAssertEqual(runLength(took: 13, count: proof, wait: soon), KeepWarmPolicy.verdictNs)
        XCTAssertEqual(runLength(took: 13, count: proof - 1, wait: soon), KeepWarmPolicy.trialNs, "too few frames to tell")
        XCTAssertEqual(runLength(took: 26, count: proof, wait: soon), KeepWarmPolicy.trialNs, "not quicker")
        XCTAssertEqual(runLength(took: 13, count: proof, wait: KeepWarmPolicy.confirmWithinNs), KeepWarmPolicy.trialNs, "too long ago")
    }

    /// Two short hold-ups on a busy Mac, the second right after the first
    /// trial. They raise the average, so the trial seems to have helped.
    func testTwoShortHoldUpsDoNotEarnALongRun() {
        let quickThenHeldUp: [UInt64] = [10, 10, 10, 10, 10, 10, 10, 10, 10, 25, 25, 25]
        XCTAssertEqual(runLength(took: 11, count: 24, wait: 1_000 * ms, after: quickThenHeldUp), KeepWarmPolicy.trialNs)
    }

    /// After a long gap the Mac may be busy: only new slow frames count.
    func testTheVerdictExpiresAfterAGapWithoutFrames() {
        var policy = slowPolicy()
        let stop = encodeWhileRunning(&policy, [13], count: 40)
        policy.setRunning(false, at: stop)
        let last = stop + 1_000 * ms
        encode(&policy, [27, 27, 27], at: last) // good for 30 s
        for (gap, runs) in [(KeepWarmPolicy.encodeGapNs - 1, true), (KeepWarmPolicy.encodeGapNs, false)] {
            var later = policy
            later.noteFrame(at: last + gap)
            XCTAssertEqual(later.shouldRun(at: last + gap, inputAgeNs: 0), runs)
        }
    }

    /// The client came back before the keep-warm had stopped: frames from
    /// before that prove nothing.
    func testAnInterruptedTrialDoesNotCountAsHelpful() {
        var policy = slowPolicy()
        let now = encodeWhileRunning(&policy, [13], count: 40)
        policy.setBlocked(true, by: .noClient)
        policy.setBlocked(false, by: .noClient)
        policy.setRunning(false, at: now)
        encode(&policy, [27, 27, 27], at: now + 1_000 * ms)
        let end = now + 1_000 * ms + KeepWarmPolicy.trialNs
        policy.noteFrame(at: end)
        XCTAssertFalse(policy.shouldRun(at: end, inputAgeNs: 0))
    }

    /// Slow frames from before a long gap must not count with a quick one now.
    func testSlowFramesExpire() {
        var policy = slowPolicy()
        let now = t0 + 600_000 * ms
        policy.noteFrame(at: now)
        encode(&policy, [10], at: now)
        XCTAssertFalse(policy.shouldRun(at: now, inputAgeNs: 0))
    }

    /// Frames get quick because the keep-warm works. That must not extend it,
    /// and once it has stopped, quick frames keep it off.
    func testStaysOffWhenTheMacGotBusyMeanwhile() {
        var policy = slowPolicy()
        policy.setRunning(true, at: t0)
        var now = t0
        while now < t0 + KeepWarmPolicy.trialNs {
            now += 50 * ms
            policy.noteFrame(at: now)
            encode(&policy, [10], at: now)
        }
        XCTAssertFalse(policy.shouldRun(at: now, inputAgeNs: 0))
        policy.setRunning(false, at: now)
        for _ in 0..<200 {
            now += 50 * ms
            policy.noteFrame(at: now)
            encode(&policy, [10], at: now)
            XCTAssertFalse(policy.shouldRun(at: now, inputAgeNs: 0))
        }
    }

    /// The same verdict covers a pause: the next key press starts it again.
    func testStartsAgainWithoutNewSlowFramesAfterAShortPause() {
        var policy = slowPolicy()
        policy.noteFrame(at: t0)
        XCTAssertFalse(policy.shouldRun(at: t0 + 3_000 * ms, inputAgeNs: 0), "nothing on screen for 3 s")
        policy.noteFrame(at: t0 + 3_000 * ms)
        XCTAssertTrue(policy.shouldRun(at: t0 + 3_000 * ms, inputAgeNs: 0))
    }

    // MARK: - No effect

    /// Frames from before it took effect are still slow.
    func testSlowFramesRightAfterTheStartAreIgnored() {
        var policy = slowPolicy()
        policy.setRunning(true, at: t0)
        let settled = t0 + KeepWarmPolicy.settleNs
        policy.noteFrame(at: settled)
        encode(&policy, [27, 27, 27, 27, 27, 27], at: settled + 26 * ms) // went in before that
        XCTAssertTrue(policy.shouldRun(at: settled + 26 * ms, inputAgeNs: 0))
    }

    /// Feeds `count` encodes of `took` ms with the keep-warm on, from 1 s after
    /// the start, and returns when the last one ended.
    private func encodeWhileRunning(_ policy: inout KeepWarmPolicy, _ took: [UInt64], count: Int) -> UInt64 {
        policy.setRunning(true, at: t0)
        var now = t0 + 1_000 * ms
        for i in 0..<count {
            now += 50 * ms
            policy.noteFrame(at: now)
            encode(&policy, [took[i % took.count]], at: now)
        }
        return now
    }

    func testStopsForAWhileWhenItDoesNotHelp() {
        var policy = slowPolicy()
        let almost = encodeWhileRunning(&policy, [27], count: KeepWarmPolicy.giveUpEncodes - 1)
        XCTAssertTrue(policy.shouldRun(at: almost, inputAgeNs: 0), "too few frames to tell")
        let now = almost + 50 * ms
        policy.noteFrame(at: now)
        encode(&policy, [27], at: now)
        XCTAssertFalse(policy.shouldRun(at: now, inputAgeNs: 0))
        policy.setRunning(false, at: now)

        let retry = now + KeepWarmPolicy.uselessPauseNs
        policy.noteFrame(at: retry)
        encode(&policy, [27, 27, 27], at: retry - 1)
        XCTAssertFalse(policy.shouldRun(at: retry, inputAgeNs: 0))
        encode(&policy, [27, 27, 27], at: retry)
        XCTAssertTrue(policy.shouldRun(at: retry, inputAgeNs: 0))
    }

    /// Some frames stay slow, but on average they take half as long.
    func testGoesOnWhenItHelpsMostFrames() {
        var policy = slowPolicy()
        let now = encodeWhileRunning(&policy, [11, 11, 11, 23], count: 50)
        XCTAssertTrue(policy.shouldRun(at: now, inputAgeNs: 0))
    }

    /// A little quicker is not worth a second encoder session.
    func testStopsWhenItHardlyHelps() {
        var policy = slowPolicy()
        let now = encodeWhileRunning(&policy, [24], count: KeepWarmPolicy.giveUpEncodes)
        XCTAssertFalse(policy.shouldRun(at: now, inputAgeNs: 0))
    }

    /// Leaving and coming back must not cut the pause short.
    func testReconnectingDoesNotEndThePause() {
        var policy = slowPolicy()
        let now = encodeWhileRunning(&policy, [27], count: KeepWarmPolicy.giveUpEncodes)
        policy.setBlocked(true, by: .noClient)
        policy.setRunning(false, at: now)
        policy.setBlocked(false, by: .noClient)
        let later = now + 5_000 * ms
        policy.noteFrame(at: later)
        encode(&policy, [27, 27, 27], at: later)
        XCTAssertFalse(policy.shouldRun(at: later, inputAgeNs: 0))
    }

    /// Frames that were in the encoder while it was still on, or shortly after.
    func testFramesAroundTheStopAreIgnored() {
        var policy = slowPolicy()
        policy.setRunning(true, at: t0)
        let stop = t0 + KeepWarmPolicy.trialNs
        policy.setRunning(false, at: stop)
        policy.noteFrame(at: stop + 499 * ms)
        encode(&policy, [27, 27, 27], at: stop + 20 * ms)
        encode(&policy, [27, 27, 27], at: stop + 499 * ms)
        XCTAssertFalse(policy.shouldRun(at: stop + 499 * ms, inputAgeNs: 0))
        policy.noteFrame(at: stop + 600 * ms)
        encode(&policy, [27, 27, 27], at: stop + 600 * ms)
        XCTAssertTrue(policy.shouldRun(at: stop + 600 * ms, inputAgeNs: 0))
    }

    // MARK: - A minute of use

    func testTypingOnAnIdleMacIsCoveredAlmostAllTheTime() {
        let run = play(seconds: 60, frame: typing) { _, on in on ? 13 : 27 }
        XCTAssertGreaterThanOrEqual(run.onShare, 0.96)
        XCTAssertLessThanOrEqual(run.starts, 3)
    }

    func testTypingOnABusyMacNeverStartsIt() {
        let run = play(seconds: 60, frame: typing) { slot, on in (on ? 11 : 10) + (slot % 120 == 0 ? 7 : 0) }
        XCTAssertEqual(run.starts, 0)
    }

    /// Something else holds up a few frames in a row. The others take 10 ms
    /// without the keep-warm and 11 with it: the trial is all it gets.
    func testShortBurstOnABusyMacRunsItOnlyBriefly() {
        let run = play(seconds: 60, frame: typing) { slot, on in
            (1200..<1226).contains(slot) ? 25 : (on ? 11 : 10)
        }
        XCTAssertEqual(run.starts, 1)
        XCTAssertLessThanOrEqual(run.onShare, 0.075)
    }

    /// One trial after the other, with a check of about 0.6 s in between.
    func testFastMotionOnAnIdleMacRunsWithoutInput() {
        let run = play(seconds: 60, inputAgeNs: longAgo, frame: { _ in true }, encodeMs: { slot, on in on || slot % 4 != 0 ? 7 : 20 })
        XCTAssertGreaterThanOrEqual(run.onShare, 0.85)
    }

    func testSlowForAnotherReasonRunsOnlyBriefly() {
        let run = play(seconds: 60, frame: typing) { _, _ in 27 }
        XCTAssertEqual(run.starts, 1)
        XCTAssertLessThanOrEqual(run.onShare, 0.04)
    }

    // MARK: - Someone is there

    func testDoesNotRunBeforeAnyFrame() {
        XCTAssertFalse(slowPolicy().shouldRun(at: t0, inputAgeNs: 0))
    }

    func testRunsFromTheFirstFrameWhenTheEncoderIsKnownToBeSlow() {
        var policy = slowPolicy()
        policy.noteFrame(at: t0)
        XCTAssertTrue(policy.shouldRun(at: t0, inputAgeNs: 5 * ms))
    }

    func testStopsShortlyAfterTheLastFrame() {
        var policy = slowPolicy()
        policy.noteFrame(at: t0)
        let linger = KeepWarmPolicy.frameLingerNs
        XCTAssertTrue(policy.shouldRun(at: t0 + linger - 1, inputAgeNs: linger - 1))
        XCTAssertFalse(policy.shouldRun(at: t0 + linger, inputAgeNs: 0))
    }

    func testGapsBetweenKeystrokesDoNotStopIt() {
        var policy = slowPolicy()
        for key in 0..<9 {
            let now = t0 + UInt64(key) * 400 * ms
            policy.noteFrame(at: now)
            XCTAssertTrue(policy.shouldRun(at: now + 399 * ms, inputAgeNs: 399 * ms))
        }
    }

    func testBlinkingCaretWithoutInputDoesNotRun() {
        var policy = slowPolicy()
        // Two redraws a second for a minute, nobody typing.
        let last = feed(&policy, from: t0, count: 120, every: 500)
        encode(&policy, [27, 27, 27], at: last)
        XCTAssertFalse(policy.shouldRun(at: last, inputAgeNs: longAgo))
        // The next key press brings it back.
        XCTAssertTrue(policy.shouldRun(at: last, inputAgeNs: 5 * ms))
    }

    func testFadingCaretWithoutInputDoesNotRun() {
        var policy = slowPolicy()
        let last = feed(&policy, from: t0, count: 600, every: 50) // 20 fps
        encode(&policy, [27, 27, 27], at: last)
        XCTAssertFalse(policy.shouldRun(at: last, inputAgeNs: longAgo))
    }

    func testFastMotionRunsWithoutInput() {
        for step: UInt64 in [8, 11] { // about 120 and 90 fps
            var policy = slowPolicy()
            let last = feed(&policy, from: t0, count: 300, every: step)
            encode(&policy, [27, 27, 27], at: last)
            XCTAssertTrue(policy.shouldRun(at: last, inputAgeNs: longAgo), "\(step) ms apart")
        }
    }

    func testMotionThatStoppedNoLongerCountsAsContinuous() {
        var policy = slowPolicy()
        let last = feed(&policy, from: t0, count: 300, every: 8)
        XCTAssertFalse(policy.shouldRun(at: last + KeepWarmPolicy.denseWindowNs, inputAgeNs: longAgo))
    }

    func testSparseFramesStopCountingWhenTheInputIsTooOld() {
        var policy = slowPolicy()
        policy.noteFrame(at: t0)
        let limit = KeepWarmPolicy.inputLingerNs
        XCTAssertTrue(policy.shouldRun(at: t0, inputAgeNs: limit - 1))
        XCTAssertFalse(policy.shouldRun(at: t0, inputAgeNs: limit))
    }

    func testContinuousMotionNeedsEveryFrameInsideTheWindow() {
        let count = KeepWarmPolicy.denseFrameCount
        var policy = slowPolicy()
        feed(&policy, from: t0, count: count - 1, every: 1)
        XCTAssertFalse(policy.shouldRun(at: t0 + 100 * ms, inputAgeNs: longAgo), "one frame short")

        feed(&policy, from: t0 + 100 * ms, count: 1, every: 1)
        let window = KeepWarmPolicy.denseWindowNs
        XCTAssertTrue(policy.shouldRun(at: t0 + window - 1, inputAgeNs: longAgo))
        XCTAssertFalse(policy.shouldRun(at: t0 + window, inputAgeNs: longAgo), "oldest frame left the window")
    }

    /// The Mac can wake (Power Nap) while its displays stay off.
    func testSystemWakeAloneDoesNotLiftDisplaySleep() {
        var policy = slowPolicy()
        policy.setBlocked(true, by: .displayAsleep)
        policy.setBlocked(true, by: .systemAsleep)
        policy.setBlocked(false, by: .systemAsleep)
        policy.noteFrame(at: t0)
        encode(&policy, [27, 27, 27], at: t0)
        XCTAssertFalse(policy.shouldRun(at: t0, inputAgeNs: 0))
    }

    func testEveryBlockerStopsItAndFramesMeanwhileAreIgnored() {
        for blocker: KeepWarmPolicy.Blockers in [.noClient, .displayAsleep, .systemAsleep, .stopped, .encoderRebuild] {
            var policy = slowPolicy()
            let last = feed(&policy, from: t0, count: 300, every: 8)
            policy.setBlocked(true, by: blocker)
            policy.noteFrame(at: last + ms)
            encode(&policy, [27, 27, 27], at: last + ms)
            XCTAssertFalse(policy.shouldRun(at: last + ms, inputAgeNs: 0))

            // Lifting the blocker needs new slow frames, not the old verdict.
            policy.setBlocked(false, by: blocker)
            policy.noteFrame(at: last + 2 * ms)
            XCTAssertFalse(policy.shouldRun(at: last + 2 * ms, inputAgeNs: 0))
            encode(&policy, [27, 27, 27], at: last + 3 * ms)
            XCTAssertTrue(policy.shouldRun(at: last + 3 * ms, inputAgeNs: 0))
        }
    }

    func testAllBlockersMustLift() {
        var policy = slowPolicy()
        policy.setBlocked(true, by: .noClient)
        policy.setBlocked(true, by: .displayAsleep)
        policy.setBlocked(false, by: .displayAsleep)
        policy.noteFrame(at: t0)
        encode(&policy, [27, 27, 27], at: t0)
        XCTAssertFalse(policy.shouldRun(at: t0, inputAgeNs: 0))
        policy.setBlocked(false, by: .noClient)
        policy.noteFrame(at: t0)
        encode(&policy, [27, 27, 27], at: t0)
        XCTAssertTrue(policy.shouldRun(at: t0, inputAgeNs: 0))
    }

    /// Frames are stamped on the capture queue, the check runs on another one:
    /// a frame can be newer than the check's `now`.
    func testFrameNewerThanTheCheckDoesNotUnderflow() {
        var policy = slowPolicy()
        let last = feed(&policy, from: t0, count: 300, every: 8)
        XCTAssertTrue(policy.shouldRun(at: last - 5_000 * ms, inputAgeNs: longAgo))
    }
}

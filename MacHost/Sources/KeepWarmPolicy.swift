import Foundation

/// When the encoder keep-warm runs (see EncoderKeepWarm). Pure timing logic:
/// times are uptime nanoseconds supplied by the caller.
///
/// It starts only after real frames were slow to encode, first for a short
/// trial, and goes on only if they got clearly quicker. Then it stops: only if
/// they turn slow again without it does it run for longer, and that ends with
/// the same check. The content can't make that call: the same typing is slow on
/// an idle Mac and quick on a busy one, where a second encoder session only gets
/// in the way.
///
/// On top of that, someone has to be there: frames keep coming, and either
/// there was input a moment ago or the picture moves faster than video. A caret
/// blinking on a Mac nobody uses must not keep the encoder awake for hours.
struct KeepWarmPolicy {
    /// Reasons not to run at all, whatever the activity.
    struct Blockers: OptionSet {
        let rawValue: Int
        static let noClient = Blockers(rawValue: 1 << 0)
        static let displayAsleep = Blockers(rawValue: 1 << 1)
        static let stopped = Blockers(rawValue: 1 << 2)
        /// Apart from displayAsleep: the Mac can wake with its displays still off.
        static let systemAsleep = Blockers(rawValue: 1 << 3)
        /// The real encoder is being replaced: slow frames before that say
        /// nothing about the new one.
        static let encoderRebuild = Blockers(rawValue: 1 << 4)
    }

    /// An encode that took this long is slow.
    static var slowEncodeNs: UInt64 { TestArm.current.slowEncodeNs }
    /// The encoder is slow when this many of the last `encodeWindow` frames were.
    /// Typing on an idle Mac makes nearly all of them slow, fast motion there
    /// every fourth; on a busy Mac it is one in a hundred.
    static let slowEncodeCount = 3
    static let encodeWindow = 12
    /// After a gap this long, neither earlier frames nor the verdict say anything
    /// about the encoder now.
    static let encodeGapNs: UInt64 = 5_000_000_000
    /// How long that verdict holds before new frames have to confirm it: a short
    /// trial first, because something else may have held up those few frames.
    static let trialNs: UInt64 = 4_000_000_000
    /// Longer when the keep-warm helped and most frames are slow this soon after
    /// it stopped. Fast motion, where only every fourth is, gets one trial after
    /// the other: a hold-up on a busy Mac can look the same. If the Mac gets busy meanwhile, that costs real frames about 1 ms
    /// until the next check. Checking more often would cost more: each check
    /// leaves typing slow for almost a second.
    static let verdictNs: UInt64 = 30_000_000_000
    static let confirmWithinNs: UInt64 = 5_000_000_000
    /// It takes 250 ms to work, and as long to wear off. Frames that entered the
    /// encoder sooner than this after a start or stop don't count.
    static let settleNs: UInt64 = 500_000_000
    /// It helped if at least `proofEncodes` frames took at most `helpedShare` of
    /// the time from before, on average.
    static let proofEncodes = 12
    static let helpedShare = 0.85
    /// If it hasn't helped after this many frames, they were slow for another
    /// reason: leave the hardware alone for `uselessPauseNs`.
    static let giveUpEncodes = 24
    static let uselessPauseNs: UInt64 = 60_000_000_000

    /// Stop this long after the last captured frame.
    static let frameLingerNs: UInt64 = 1_500_000_000
    /// Sparse frames count as activity only this soon after user input.
    static let inputLingerNs: UInt64 = 3_000_000_000
    /// This many frames inside `denseWindowNs` count as activity without any
    /// input.
    static let denseFrameCount = 70
    static let denseWindowNs: UInt64 = 1_000_000_000

    private(set) var blockers: Blockers = []
    private var lastFrameNs: UInt64?
    /// Ring of when the last `denseFrameCount` frames arrived.
    private var recentFrames: [UInt64] = []
    private var nextSlot = 0
    private(set) var isRunning = false
    private var settledNs: UInt64 = 0
    private var confirmUntilNs: UInt64 = 0
    /// The last `encodeWindow` encode times while it is off, oldest first.
    private var encodes: [UInt64] = []
    private var lastEncodeNs: UInt64 = 0
    /// Sum and number of the encode times while it is on.
    private var runEncodeNs: UInt64 = 0
    private var runEncodes = 0
    private var slowAverageNs = 0.0
    private var slowUntilNs: UInt64 = 0
    private var pausedUntilNs: UInt64 = 0

    init() {
        recentFrames.reserveCapacity(Self.denseFrameCount)
        encodes.reserveCapacity(Self.encodeWindow + 1)
    }

    mutating func setRunning(_ running: Bool, at now: UInt64) {
        guard running != isRunning else { return }
        isRunning = running
        settledNs = now + Self.settleNs
        confirmUntilNs = !running && helped && blockers.isEmpty ? now + Self.confirmWithinNs : 0
        encodes.removeAll(keepingCapacity: true)
        runEncodeNs = 0
        runEncodes = 0
    }

    mutating func noteFrame(at now: UInt64) {
        guard blockers.isEmpty else { return }
        lastFrameNs = now
        if recentFrames.count < Self.denseFrameCount {
            recentFrames.append(now)
        } else {
            recentFrames[nextSlot] = now
            nextSlot = (nextSlot + 1) % Self.denseFrameCount
        }
    }

    /// A real frame was in the encoder from `start` to `end`.
    mutating func noteEncode(from start: UInt64, to end: UInt64) {
        guard blockers.isEmpty, end >= start else { return }
        if start >= lastEncodeNs + Self.encodeGapNs {
            encodes.removeAll(keepingCapacity: true)
            slowUntilNs = 0
        }
        lastEncodeNs = end
        guard start >= settledNs, end >= pausedUntilNs else { return }
        let took = end - start
        if isRunning {
            runEncodeNs += took
            runEncodes += 1
            guard runEncodes >= Self.giveUpEncodes, !helped else { return }
            slowUntilNs = 0
            pausedUntilNs = end + Self.uselessPauseNs
        } else {
            encodes.append(took)
            if encodes.count > Self.encodeWindow { encodes.removeFirst() }
            guard took >= Self.slowEncodeNs else { return }
            let slow = encodes.lazy.filter({ $0 >= Self.slowEncodeNs }).count
            guard slow >= Self.slowEncodeCount else { return }
            slowAverageNs = Double(encodes.reduce(0, +)) / Double(encodes.count)
            let confirmed = end < confirmUntilNs && slow * 2 > encodes.count
            slowUntilNs = max(slowUntilNs, end + (confirmed ? Self.verdictNs : Self.trialNs))
        }
    }

    private var helped: Bool {
        runEncodes >= Self.proofEncodes && Double(runEncodeNs) / Double(runEncodes) <= Self.helpedShare * slowAverageNs
    }

    /// Blocking also forgets past activity and slow frames, so lifting the
    /// blocker does not restart the keep-warm until new frames turn out slow.
    /// A pause because it didn't help goes on.
    mutating func setBlocked(_ blocked: Bool, by blocker: Blockers) {
        if blocked {
            blockers.insert(blocker)
            lastFrameNs = nil
            recentFrames.removeAll(keepingCapacity: true)
            nextSlot = 0
            encodes.removeAll(keepingCapacity: true)
            slowUntilNs = 0
            confirmUntilNs = 0
            runEncodeNs = 0
            runEncodes = 0
        } else {
            blockers.remove(blocker)
        }
    }

    func isEncoderSlow(at now: UInt64) -> Bool {
        blockers.isEmpty && (TestArm.current.always || (now < slowUntilNs && now < lastEncodeNs + Self.encodeGapNs))
    }

    func shouldRun(at now: UInt64, inputAgeNs: UInt64) -> Bool {
        guard isEncoderSlow(at: now), let last = lastFrameNs else { return false }
        // A frame stamped just after `now` was read counts as current.
        guard now <= last || now - last < Self.frameLingerNs else { return false }
        return inputAgeNs < Self.inputLingerNs || isDense(at: now)
    }

    private func isDense(at now: UInt64) -> Bool {
        guard recentFrames.count == Self.denseFrameCount else { return false }
        let oldest = recentFrames[nextSlot]
        return now <= oldest || now - oldest < Self.denseWindowNs
    }
}

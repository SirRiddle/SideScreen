import Foundation

/// When the encoder keep-warm runs (see EncoderKeepWarm). Pure timing logic:
/// times are uptime nanoseconds supplied by the caller.
///
/// It runs while captured frames keep coming AND either someone used the Mac
/// recently or the picture moves faster than video does. Frame rate alone can't
/// make the call: typing redraws only a handful of frames per second, and so
/// does a blinking caret nobody is typing at, which must not keep the encoder
/// awake for hours.
struct KeepWarmPolicy {
    /// Reasons not to run at all, whatever the activity.
    struct Blockers: OptionSet {
        let rawValue: Int
        static let noClient = Blockers(rawValue: 1 << 0)
        static let displayAsleep = Blockers(rawValue: 1 << 1)
        static let stopped = Blockers(rawValue: 1 << 2)
        /// Apart from displayAsleep: the Mac can wake with its displays still off.
        static let systemAsleep = Blockers(rawValue: 1 << 3)
        /// The real encoder is being replaced and must find the hardware free.
        static let encoderRebuild = Blockers(rawValue: 1 << 4)
    }

    /// Stop this long after the last captured frame.
    static let frameLingerNs: UInt64 = 1_500_000_000
    /// Sparse frames count as activity only this soon after user input.
    static let inputLingerNs: UInt64 = 3_000_000_000
    /// This many frames inside `denseWindowNs` count as activity without any
    /// input. Above 60 on purpose: in the same measurements as EncoderKeepWarm's
    /// frame size, evenly paced frames at 24 to 60 fps took 10.5 ms without the
    /// keep-warm, and up to 1 ms more with it.
    static let denseFrameCount = 70
    static let denseWindowNs: UInt64 = 1_000_000_000

    private(set) var blockers: Blockers = []
    private var lastFrameNs: UInt64?
    /// Ring of the last `denseFrameCount` frame times.
    private var recentFrames: [UInt64] = []
    private var nextSlot = 0

    init() {
        recentFrames.reserveCapacity(Self.denseFrameCount)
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

    /// Blocking also forgets past activity, so lifting the blocker does not
    /// restart the keep-warm until new frames arrive.
    mutating func setBlocked(_ blocked: Bool, by blocker: Blockers) {
        if blocked {
            blockers.insert(blocker)
            lastFrameNs = nil
            recentFrames.removeAll(keepingCapacity: true)
            nextSlot = 0
        } else {
            blockers.remove(blocker)
        }
    }

    func shouldRun(at now: UInt64, inputAgeNs: UInt64) -> Bool {
        guard blockers.isEmpty, let last = lastFrameNs else { return false }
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

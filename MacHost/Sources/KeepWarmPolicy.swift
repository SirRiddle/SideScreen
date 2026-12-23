import Foundation

/// When the encoder keep-warm runs (see EncoderKeepWarm). Pure timing logic:
/// times are uptime nanoseconds supplied by the caller.
///
/// It runs while captured frames keep coming AND either the picture moves
/// faster than video does, or someone used the Mac recently and the frames
/// don't already come at a video's even pace. Frame rate alone can't make the
/// call: typing redraws only a handful of frames per second, and so does a
/// blinking caret nobody is typing at, which must not keep the encoder awake
/// for hours.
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
    /// input. Above 60 on purpose, see `videoFrameCount`.
    static let denseFrameCount = 70
    static let denseWindowNs: UInt64 = 1_000_000_000
    /// At least this many frames inside `denseWindowNs`, evenly spaced, is
    /// video. In the same measurements as EncoderKeepWarm's frame size, evenly
    /// paced frames at 24 to 60 fps took 10.5 ms without the keep-warm, and up
    /// to 1 ms more with it, so it stays out of the way even while someone uses
    /// the Mac.
    static let videoFrameCount = 20
    /// Even: leaving out the shortest and longest tenth of the gaps (a dropped
    /// frame now and then), the longest is at most 2.5 times the shortest. That
    /// allows 24 fps shown at 60 Hz (33 and 50 ms in turn). Keystrokes whose
    /// redraws follow within 8 or 17 ms of each other are further apart than
    /// that; redraws spread evenly between the keys do count as video.
    static let videoGapSpread = 2.5
    /// Gaps shorter than this are faster motion, also when it has just ended.
    static let videoShortestGapNs: UInt64 = 11_000_000

    private(set) var blockers: Blockers = []
    private var lastFrameNs: UInt64?
    /// Ring of when the last `denseFrameCount` frames were shown.
    private var recentFrames: [UInt64] = []
    private var nextSlot = 0

    init() {
        recentFrames.reserveCapacity(Self.denseFrameCount)
    }

    /// `shownAt` is the display refresh the frame belongs to. The pace is judged
    /// by that, because frames reach the app a few milliseconds early or late.
    /// A time that can't be right is replaced by the arrival time.
    mutating func noteFrame(at now: UInt64, shownAt: UInt64? = nil) {
        guard blockers.isEmpty else { return }
        lastFrameNs = now
        var time = now
        if let shownAt, shownAt <= now, now - shownAt < Self.denseWindowNs { time = shownAt }
        if recentFrames.count < Self.denseFrameCount {
            recentFrames.append(time)
        } else {
            recentFrames[nextSlot] = time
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
        return isDense(at: now) || (inputAgeNs < Self.inputLingerNs && !(TestArm.current.sparesVideo && isVideo(at: now)))
    }

    private func isDense(at now: UInt64) -> Bool {
        guard recentFrames.count == Self.denseFrameCount else { return false }
        let oldest = recentFrames[nextSlot]
        return now <= oldest || now - oldest < Self.denseWindowNs
    }

    private func isVideo(at now: UInt64) -> Bool {
        let total = recentFrames.count
        guard total >= Self.videoFrameCount else { return false }
        var gaps: [UInt64] = []
        gaps.reserveCapacity(total)
        var newer: UInt64?
        for age in 1...total { // newest first
            let time = recentFrames[(nextSlot + total - age) % total]
            guard now <= time || now - time < Self.denseWindowNs else { break }
            if let newer { gaps.append(newer > time ? newer - time : 0) }
            newer = time
        }
        guard gaps.count >= Self.videoFrameCount - 1 else { return false }
        gaps.sort()
        let outliers = gaps.count / 10
        let shortest = gaps[outliers]
        let longest = gaps[gaps.count - 1 - outliers]
        return shortest >= Self.videoShortestGapNs && Double(longest) <= Self.videoGapSpread * Double(shortest)
    }
}

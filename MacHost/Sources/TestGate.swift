import CoreMedia

// THROWAWAY TEST BUILD ONLY - never merge.
/// Frames handed to the encoder and not yet reported back, by submission ID, so
/// a late or lost completion can only ever free its own slot.
struct EncoderSlots {
    private struct Submission {
        let id: UInt64
        let sinceNs: UInt64
    }
    static let timeoutNs: UInt64 = 250_000_000

    var limit = 1
    private var active: [Submission] = []
    private var lastID: UInt64 = 0
    private var lastPts = CMTime.invalid

    var isEmpty: Bool { active.isEmpty }
    var isFull: Bool { active.count >= limit }

    /// Returns the ID and a timestamp later than every earlier one: a replayed
    /// frame is stamped "now" and may be followed by one captured just before.
    mutating func submit(pts: CMTime, at now: UInt64) -> (id: UInt64, pts: CMTime) {
        lastID += 1
        active.append(Submission(id: lastID, sinceNs: now))
        if lastPts.isValid, pts <= lastPts {
            lastPts = CMTimeAdd(lastPts, CMTime(value: 1, timescale: 1_000_000))
        } else {
            lastPts = pts
        }
        return (lastID, lastPts)
    }

    mutating func finish(_ id: UInt64) {
        active.removeAll { $0.id == id }
    }

    /// True when the oldest frame never came back and was given up.
    mutating func expireOldest(at now: UInt64) -> Bool {
        guard isFull, let oldest = active.first, now > oldest.sinceNs, now - oldest.sinceNs > Self.timeoutNs else { return false }
        active.removeFirst()
        return true
    }

    mutating func reset() { active.removeAll() }
}

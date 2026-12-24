import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox
import os

/// Keeps the hardware video encoder responsive between bursts of frames.
///
/// When the picture changes only now and then (typing), the media engine runs
/// at its lowest clocks and each frame takes two to three times as long to
/// encode. This encodes a blank frame a few times a second in a separate
/// session, and throws the result away, which keeps the clocks up.
///
/// When the engine is already awake (a busy Mac, other video work), the second
/// session makes real frames about 1 ms slower instead. So it starts only after
/// real frames were slow, see KeepWarmPolicy.
///
/// It never touches the real stream: its own session, its own queue, and no
/// lock held on the capture path for longer than a few comparisons.
final class EncoderKeepWarm {
    /// Measured on an M4 Pro with a 2384x1536 HEVC stream at 120 Hz.
    /// Typing: 29 ms per frame without this, 13.5 ms with it, the same at any
    /// rate from 8 to 20 fps. At 6 fps, or at 1280x720 below 30 fps, it works
    /// only some of the time, and at 640x360 not at all. Smaller frames that do
    /// work save no power (about 0.3 W either way). It takes effect within
    /// 250 ms and is gone 250 ms after it stops.
    static let frameWidth = 2384
    static let frameHeight = 1536
    static let framesPerSecond = 12.0

    /// `defaults write com.sidescreen.app SideScreen_encoderKeepWarm -bool NO`
    /// turns it off without a restart, to compare frame age with and without.
    private static let overrideKey = "SideScreen_encoderKeepWarm"
    /// While the encoder is slow but this isn't running (caret blinking,
    /// nobody typing), look at the input state at most this often.
    private static let recheckIntervalNs: UInt64 = 50_000_000
    /// After an encoder error, leave the hardware alone this long.
    private static let retryDelayNs: UInt64 = 10_000_000_000

    private struct State {
        var policy = KeepWarmPolicy()
        var checkQueued = false
        var nextCheckNs: UInt64 = 0

        mutating func claimCheck(at now: UInt64) -> Bool {
            guard policy.isEncoderSlow(at: now), !policy.isRunning, !checkQueued, now >= nextCheckNs else { return false }
            checkQueued = true
            nextCheckNs = now + EncoderKeepWarm.recheckIntervalNs
            return true
        }
    }
    private let stateLock = OSAllocatedUnfairLock(initialState: State())
    private let queue = DispatchQueue(label: "EncoderKeepWarm", qos: .utility)

    // Confined to `queue`
    private var helper: HelperEncoder?
    private var timer: DispatchSourceTimer?
    private var retryAfterNs: UInt64 = 0
    private var loggedStart = false

    /// A new picture was captured. Called on the capture queue for every
    /// frame, after it was handed on: only bookkeeping happens here, and none at
    /// all when another thread holds the lock, so the next one isn't held up.
    func noteFrame(at now: UInt64) {
        let shouldCheck = stateLock.withLockIfAvailable { state -> Bool in
            state.policy.noteFrame(at: now)
            return state.claimCheck(at: now)
        }
        if shouldCheck == true { queueCheck() }
    }

    /// A real frame was in the encoder from `start` to `end`. Called on the
    /// encoder's output thread, with the same care.
    func noteEncode(from start: UInt64, to end: UInt64) {
        let shouldCheck = stateLock.withLockIfAvailable { state -> Bool in
            state.policy.noteEncode(from: start, to: end)
            return state.claimCheck(at: end)
        }
        if shouldCheck == true { queueCheck() }
    }

    private func queueCheck() {
        queue.async { [weak self] in self?.startIfNeeded() }
    }

    /// Blocking stops it and frees the encoder session.
    func setBlocked(_ blocked: Bool, by blocker: KeepWarmPolicy.Blockers) {
        stateLock.withLock { $0.policy.setBlocked(blocked, by: blocker) }
        guard blocked else { return }
        // Strong self: the session is closed on `queue`, not by whichever
        // thread happens to drop the last reference.
        queue.async { self.stop() }
    }

    deinit {
        timer?.cancel()
    }

    // MARK: - On `queue`

    private func startIfNeeded() {
        let inputAge = Self.inputAgeNs()
        let start = stateLock.withLock { state -> Bool in
            state.checkQueued = false
            let now = DispatchTime.now().uptimeNanoseconds
            guard !state.policy.isRunning, state.policy.shouldRun(at: now, inputAgeNs: inputAge) else { return false }
            state.policy.setRunning(true, at: now)
            return true
        }
        guard start else { return }
        guard Self.isEnabled, DispatchTime.now().uptimeNanoseconds >= retryAfterNs else {
            stop()
            return
        }
        do {
            helper = try HelperEncoder(width: Self.frameWidth, height: Self.frameHeight)
        } catch {
            fail(error)
            return
        }
        if !loggedStart {
            loggedStart = true
            debugLog("Encoder keep-warm active (\(Self.frameWidth)x\(Self.frameHeight) at \(Self.framesPerSecond) fps while frames are slow to encode)")
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1 / Self.framesPerSecond, leeway: .milliseconds(5))
        timer.setEventHandler { [weak self] in self?.tick() }
        self.timer = timer
        timer.resume()
    }

    private func tick() {
        let inputAge = Self.inputAgeNs()
        let keepRunning = stateLock.withLock { $0.policy.shouldRun(at: DispatchTime.now().uptimeNanoseconds, inputAgeNs: inputAge) }
        guard keepRunning, Self.isEnabled, let helper else {
            stop()
            return
        }
        do {
            try helper.encodeFrame(at: DispatchTime.now().uptimeNanoseconds)
        } catch {
            fail(error)
        }
    }

    private func stop() {
        timer?.cancel()
        timer = nil
        helper = nil
        stateLock.withLock { $0.policy.setRunning(false, at: DispatchTime.now().uptimeNanoseconds) }
    }

    private func fail(_ error: Error) {
        debugLog("Encoder keep-warm failed, next try in 10 s: \(error.localizedDescription)")
        retryAfterNs = DispatchTime.now().uptimeNanoseconds + Self.retryDelayNs
        stop()
    }

    private static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: overrideKey) as? Bool ?? true
    }

    /// Time since the last key press, pointer move or tablet touch (those
    /// arrive as posted events) in this login session.
    private static func inputAgeNs() -> UInt64 {
        guard let anyInput = CGEventType(rawValue: ~0) else { return .max }
        let seconds = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        guard seconds.isFinite, seconds >= 0, seconds < 1_000_000 else { return .max }
        return UInt64(seconds * 1_000_000_000)
    }
}

/// One hardware session that encodes the same blank frame and drops the output.
/// VideoToolbox can deliver output after the session is gone, so the callback
/// only touches this session's own `progress`, never a later one's.
private final class HelperEncoder {
    private struct Progress {
        var encoding = false
        /// First submission since the last frame that really came out.
        var waitingSinceNs: UInt64?
        var failure: OSStatus = noErr
    }
    /// Give up when frames go in and none comes out: lost, or all dropped.
    private static let stuckAfterNs: UInt64 = 1_000_000_000

    private let session: VTCompressionSession
    private let frame: CVPixelBuffer
    private let progress = OSAllocatedUnfairLock(initialState: Progress())

    init(width: Int, height: Int) throws {
        var newFrame: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]] as CFDictionary
        let frameStatus = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attributes, &newFrame
        )
        guard let newFrame else { throw Self.error(frameStatus, "no frame buffer") }

        var newSession: VTCompressionSession?
        // Require hardware: a software session would burn CPU and warm nothing.
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_HEVC,
            encoderSpecification: [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &newSession
        )
        guard status == noErr, let newSession else { throw Self.error(status, "no encoder session") }
        session = newSession
        frame = newFrame
        VTSessionSetProperty(newSession, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(newSession, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        let prepared = VTCompressionSessionPrepareToEncodeFrames(newSession)
        guard prepared == noErr else { throw Self.error(prepared, "encoder not ready") }
    }

    deinit {
        VTCompressionSessionInvalidate(session)
    }

    /// Does nothing while the previous frame is unfinished: never queue behind
    /// an encoder that is already behind.
    func encodeFrame(at now: UInt64) throws {
        let (idle, failure) = progress.withLock { state -> (Bool, OSStatus) in
            guard state.failure == noErr else { return (false, state.failure) }
            if let since = state.waitingSinceNs, now > since, now - since > Self.stuckAfterNs {
                return (false, kVTVideoEncoderMalfunctionErr)
            }
            guard !state.encoding else { return (false, noErr) }
            state.encoding = true
            state.waitingSinceNs = state.waitingSinceNs ?? now
            return (true, noErr)
        }
        guard failure == noErr else { throw Self.error(failure, "no output") }
        guard idle else { return }
        let status = VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: frame,
            presentationTimeStamp: CMTime(value: CMTimeValue(now / 1000), timescale: 1_000_000),
            duration: .invalid,
            frameProperties: nil,
            infoFlagsOut: nil
        ) { [progress] status, _, output in
            let produced = output != nil
            progress.withLock { state in
                state.encoding = false
                if produced { state.waitingSinceNs = nil }
                if status != noErr { state.failure = status }
            }
        }
        guard status == noErr else { throw Self.error(status, "frame rejected") }
    }

    private static func error(_ status: OSStatus, _ what: String) -> NSError {
        NSError(domain: "EncoderKeepWarm", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "\(what) (\(status))"])
    }
}

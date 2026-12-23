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
/// It never touches the real stream: its own session, its own queue, and no
/// lock held on the capture path for longer than a few comparisons.
/// KeepWarmPolicy decides when it runs.
final class EncoderKeepWarm {
    static var frameWidth: Int { TestArm.current.warmWidth }
    static var frameHeight: Int { TestArm.current.warmHeight }
    /// 0 fps keeps the session open without frames; 4 is then only the check rate.
    static var framesPerSecond: Double { TestArm.current.warmFps > 0 ? TestArm.current.warmFps : 4 }

    /// True while a real frame is in the encoder (test arm "gap").
    var realFrameActive: (() -> Bool)?
    /// While frames arrive but it isn't running (caret blinking, nobody
    /// typing), look at the input state at most this often.
    private static let recheckIntervalNs: UInt64 = 50_000_000
    /// After an encoder error, leave the hardware alone this long.
    private static let retryDelayNs: UInt64 = 10_000_000_000

    private struct State {
        var policy = KeepWarmPolicy()
        var running = false
        var checkQueued = false
        var nextCheckNs: UInt64 = 0
    }
    private let stateLock = OSAllocatedUnfairLock(initialState: State())
    private let queue = DispatchQueue(label: "EncoderKeepWarm", qos: .utility)

    // Confined to `queue`
    private var helper: HelperEncoder?
    private var timer: DispatchSourceTimer?
    private var retryAfterNs: UInt64 = 0
    private var loggedStart = false

    /// A new picture was captured. Called on the capture queue for every
    /// frame: only bookkeeping happens here, and none at all when another
    /// thread holds the lock, because a real frame is waiting behind this call.
    /// `shown` is the frame's own timestamp, on the host clock like `now`.
    func noteFrame(at now: UInt64, shown: CMTime = .invalid) {
        // NaN for an invalid time, which is outside the range as well.
        let delay = Double(now) / 1_000_000_000 - shown.seconds
        let shownAt = (0..<1).contains(delay) ? now - UInt64(delay * 1_000_000_000) : nil
        let shouldCheck = stateLock.withLockIfAvailable { state -> Bool in
            state.policy.noteFrame(at: now, shownAt: shownAt)
            guard state.policy.blockers.isEmpty, !state.running, !state.checkQueued, now >= state.nextCheckNs else { return false }
            state.checkQueued = true
            state.nextCheckNs = now + Self.recheckIntervalNs
            return true
        }
        guard shouldCheck == true else { return }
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

    /// Runs `rebuild` with the helper's encoder session closed. The next
    /// captured frame starts it again.
    func releasingEncoder(during rebuild: () -> Void) {
        setBlocked(true, by: .encoderRebuild)
        queue.sync {} // the close queued by setBlocked is done after this
        rebuild()
        setBlocked(false, by: .encoderRebuild)
    }

    /// The arm changed: the next frame starts it again with the new size.
    func reset() {
        queue.async {
            self.stop()
            self.retryAfterNs = 0
            self.loggedStart = false
        }
    }

    deinit {
        timer?.cancel()
    }

    // MARK: - On `queue`

    private func startIfNeeded() {
        let inputAge = Self.inputAgeNs()
        let start = stateLock.withLock { state -> Bool in
            state.checkQueued = false
            guard !state.running, state.policy.shouldRun(at: DispatchTime.now().uptimeNanoseconds, inputAgeNs: inputAge) else { return false }
            state.running = true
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
            debugLog("Encoder keep-warm active (\(Self.frameWidth)x\(Self.frameHeight) at \(Self.framesPerSecond) fps while the screen is in use)")
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1 / Self.framesPerSecond, leeway: .milliseconds(5))
        timer.setEventHandler { [weak self] in self?.tick() }
        self.timer = timer
        timer.resume()
        debugLog("TEST keep-warm on")
    }

    private func tick(attempt: Int = 0) {
        let inputAge = Self.inputAgeNs()
        let keepRunning = stateLock.withLock { $0.policy.shouldRun(at: DispatchTime.now().uptimeNanoseconds, inputAgeNs: inputAge) }
        guard keepRunning, Self.isEnabled, let helper else {
            guard attempt == 0 else { return }
            stop()
            return
        }
        guard TestArm.current.warmFps > 0 else { return }
        if TestArm.current.gap, realFrameActive?() == true {
            // Look again every millisecond until just before the next tick.
            guard attempt < Int(1000 / Self.framesPerSecond) - 5 else { return }
            queue.asyncAfter(deadline: .now() + .milliseconds(1)) { [weak self] in self?.tick(attempt: attempt + 1) }
            return
        }
        do {
            try helper.encodeFrame(at: DispatchTime.now().uptimeNanoseconds)
        } catch {
            fail(error)
        }
    }

    private func stop() {
        if timer != nil { debugLog("TEST keep-warm off") }
        timer?.cancel()
        timer = nil
        helper = nil
        stateLock.withLock { $0.running = false }
    }

    private func fail(_ error: Error) {
        debugLog("Encoder keep-warm failed, next try in 10 s: \(error.localizedDescription)")
        retryAfterNs = DispatchTime.now().uptimeNanoseconds + Self.retryDelayNs
        stop()
    }

    private static var isEnabled: Bool {
        TestArm.current.warm
    }

    /// Time since the last key press, pointer move or tablet touch (those
    /// arrive as posted events) in this login session.
    private static func inputAgeNs() -> UInt64 {
        if TestArm.current.force { return 0 }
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

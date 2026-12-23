import Foundation
import VideoToolbox
import CoreMedia
import os

class VideoEncoder {
    private struct Settings: Equatable {
        var bitrateMbps: Int
        var quality: String
        var gamingBoost: Bool
    }

    private struct EncoderState {
        var pendingForceKeyframe = false
        /// Latest settings not yet applied. Non-nil means an apply pass is
        /// already queued, so a burst of slider steps applies only the last one.
        var pendingSettings: Settings?
        /// Encoder errors / dropped frames logged for the current session.
        var loggedErrors = 0
        var loggedDrops = 0
    }

    /// Serializes every use of `compressionSession`. Frames arrive on the
    /// capture queues while settings changes arrive on the main thread.
    /// Rebuilding the session on the main thread while a frame was mid-encode
    /// handed VideoToolbox an invalidated session (-12903) and hung its XPC
    /// service, freezing the app until it died.
    private let sessionQueue = DispatchQueue(label: "VideoEncoder.session", qos: .userInteractive)

    private var compressionSession: VTCompressionSession?
    var onEncodedFrame: ((Data, UInt64, Bool) -> Void)?  // data, timestamp, isKeyframe
    private var width: Int
    private var height: Int
    let codec: StreamCodec
    private var bitrateMbps: Int = 20
    private var quality: String = "medium"
    private var gamingBoost: Bool = false
    private var frameRate: Int = 60
    private let bitrateFloorMbps: Int
    private let stateLock = OSAllocatedUnfairLock(initialState: EncoderState())
    init(width: Int, height: Int, codec: StreamCodec = .hevc, bitrateMbps: Int = 20, quality: String = "ultralow", gamingBoost: Bool = false, frameRate: Int = 60, bitrateFloorMbps: Int = 60) {
        self.width = width
        self.bitrateFloorMbps = bitrateFloorMbps
        self.height = height
        self.codec = codec
        self.bitrateMbps = gamingBoost ? 50 : bitrateMbps
        self.quality = gamingBoost ? "ultralow" : quality
        self.gamingBoost = gamingBoost
        self.frameRate = frameRate
        setupCompressionSession()
    }

    /// Apply new rate-control settings. Safe from any thread and returns at
    /// once: the change runs on `sessionQueue`, between frames. While one is
    /// queued, later calls only replace it, so dragging the bitrate slider
    /// applies the latest value instead of every step.
    func updateSettings(bitrateMbps: Int, quality: String, gamingBoost: Bool) {
        let settings = Settings(
            bitrateMbps: gamingBoost ? 50 : bitrateMbps,
            quality: gamingBoost ? "ultralow" : quality,
            gamingBoost: gamingBoost
        )
        let alreadyQueued = stateLock.withLock { state -> Bool in
            let queued = state.pendingSettings != nil
            state.pendingSettings = settings
            return queued
        }
        guard !alreadyQueued else { return }
        sessionQueue.async { [weak self] in
            self?.applyPendingSettings()
        }
    }

    /// Runs on `sessionQueue`. A bitrate-only change updates the live session,
    /// so the stream continues without a gap or a forced keyframe. A quality
    /// or Gaming Boost change rebuilds the session as before.
    private func applyPendingSettings() {
        guard let settings = stateLock.withLock({ state -> Settings? in
            defer { state.pendingSettings = nil }
            return state.pendingSettings
        }) else { return }

        let current = Settings(bitrateMbps: bitrateMbps, quality: quality, gamingBoost: gamingBoost)
        guard settings != current else { return }

        bitrateMbps = settings.bitrateMbps
        quality = settings.quality
        gamingBoost = settings.gamingBoost

        let onlyBitrateChanged = settings.quality == current.quality && settings.gamingBoost == current.gamingBoost
        if onlyBitrateChanged, let session = compressionSession, setAverageBitRate(on: session) == noErr {
            debugLog("VideoToolbox bitrate updated live (\(bitrateMbps)Mbps)")
            return
        }

        // Drain pending frames before invalidation
        if let session = compressionSession {
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(session)
            compressionSession = nil
        }
        setupCompressionSession()
    }

    @discardableResult
    private func setAverageBitRate(on session: VTCompressionSession) -> OSStatus {
        let bitrateBps = Self.averageBitRateBps(bitrateMbps: bitrateMbps, gamingBoost: gamingBoost, floorMbps: bitrateFloorMbps)
        return VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bitrateBps as CFNumber)
    }

    /// Largest bitrate VideoToolbox accepts, in Mbps (Int32.max bps, rounded
    /// down). Settings UI and stored values are clamped to this.
    static let maxBitrateMbps = Int(Int32.max) / 1_000_000

    /// Bits per second for kVTCompressionPropertyKey_AverageBitRate.
    ///
    /// VideoToolbox reads this as a signed 32-bit value: above Int32.max
    /// (about 2147 Mbps) it rejects the value (-12900) up to 4294 Mbps, and
    /// wraps it beyond that (5000 Mbps is stored as 705 Mbps). Cap at the
    /// largest value it accepts.
    ///
    /// Transport floor: the link, not the setting, decides how low is useful.
    /// USB holds 60 for text sharpness; WiFi honors anything down to 20.
    /// Gaming Boost bypasses the floor.
    static func averageBitRateBps(bitrateMbps: Int, gamingBoost: Bool, floorMbps: Int = 60) -> Int {
        let effectiveBitrate = gamingBoost ? bitrateMbps : max(bitrateMbps, floorMbps)
        return min(effectiveBitrate * 1_000_000, Int(Int32.max))
    }

    private(set) var lowLatencyActive = false
    /// The submission came out, was dropped or was refused.
    var onSubmissionFinished: ((UInt64) -> Void)?

    private func setupCompressionSession() {
        var session: VTCompressionSession?

        func create(lowLatency: Bool) -> OSStatus {
            var specification: [CFString: Any] = [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true]
            if lowLatency {
                specification[kVTVideoEncoderSpecification_EnableLowLatencyRateControl] = true
            }
            return VTCompressionSessionCreate(
                allocator: kCFAllocatorDefault,
                width: Int32(width),
                height: Int32(height),
                codecType: codec == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264,
                encoderSpecification: specification as CFDictionary,
                imageBufferAttributes: nil,
                compressedDataAllocator: nil,
                outputCallback: encodingOutputCallback,
                refcon: Unmanaged.passUnretained(self).toOpaque(),
                compressionSessionOut: &session
            )
        }
        lowLatencyActive = TestArm.current.lowLatency
        var status = create(lowLatency: lowLatencyActive)
        if status != noErr, lowLatencyActive {
            lowLatencyActive = false
            status = create(lowLatency: false)
        }

        guard status == noErr, let session = session else {
            debugLog("Failed to create compression session: \(status)")
            return
        }

        compressionSession = session
        stateLock.withLock { state in
            state.loggedErrors = 0
            state.loggedDrops = 0
        }

        // Ultra-low latency config for real-time streaming
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        // H.264 Main profile: decodable by every AVC hardware decoder
        // (Baseline/Main/High all accept Main-constrained streams' feature
        // set we use). High adds 8x8 transform that some low-end vendor OMX
        // decoders reject — not worth the marginal gain for screen content.
        let profile: CFString = codec == .hevc
            ? kVTProfileLevel_HEVC_Main_AutoLevel
            : kVTProfileLevel_H264_Main_AutoLevel
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: profile)

        // Dynamic bitrate (no strict rate limiting), floored per transport and
        // capped at what VideoToolbox accepts — see averageBitRateBps.
        setAverageBitRate(on: session)
        // Removed DataRateLimits - was causing bursty traffic and buffer stalls

        // Frame rate settings
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: frameRate as CFNumber)

        // Short-GOP IPP: 1 keyframe per second, P-frames in between.
        // All-intra (every frame keyframe) was producing 3-5x more data than needed,
        // saturating tablet decode/compose pipeline at high panel resolutions and
        // starving Mac WindowServer with encoder load. Short-GOP IPP gives 99% of
        // the resilience (frame loss recovery within 1 second) at a fraction of
        // the per-frame cost. TCP over USB-C rarely drops, so 1s GOP is safe.
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: frameRate as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: 1.0 as CFNumber)

        // Critical for low latency - NO frame reordering (no B-frames)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)

        // ALWAYS zero frame delay for real-time streaming (not just gaming boost)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: 0 as CFNumber)

        // Quality based on preset
        let qualityValue: Float
        if gamingBoost {
            qualityValue = 0.3  // Ultra low quality for maximum speed
        } else {
            qualityValue = switch quality {
            case "ultralow": 0.5  // Still fast but better text readability
            case "low": 0.65
            case "medium": 0.8   // Sharp text for productivity
            case "high": 0.9     // Very sharp, higher bitrate
            default: 0.5
            }
        }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_Quality, value: qualityValue as CFNumber)

        // Use VBR (variable bitrate) instead of CBR for burst capacity during fast scene changes
        // CBR causes over-quantization (blocky artifacts) when scene complexity spikes
        // Removed: kVTCompressionPropertyKey_ConstantBitRate

        // Tag the bitstream as BT.709 explicitly so the VUI carries
        // colour_primaries / transfer / matrix rather than "unspecified".
        // Combined with video-range capture buffers this pins the tablet's
        // YUV->RGB conversion to the same matrix on every vendor (#55).
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_709_2)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_TransferFunction, value: kCVImageBufferTransferFunction_ITU_R_709_2)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_YCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)

        VTCompressionSessionPrepareToEncodeFrames(session)

        let mode = gamingBoost ? "🎮 GAMING BOOST" : quality.uppercased()
        debugLog("VideoToolbox encoder configured (\(codec == .hevc ? "H.265" : "H.264"), \(bitrateMbps)Mbps, \(frameRate)fps, \(mode))")
    }

    /// Force the next encoded frame to be an IDR (sync) frame.
    /// Used when a fresh client connects so its decoder can start immediately
    /// instead of waiting up to one full GOP for the next scheduled keyframe.
    func requestKeyframe() {
        stateLock.withLock { $0.pendingForceKeyframe = true }
    }

    /// Whether a compression session exists (false when VideoToolbox refused
    /// to create one, e.g. no hardware encoder).
    var hasSession: Bool {
        sessionQueue.sync { compressionSession != nil }
    }

    /// Reports whether VideoToolbox confirms hardware acceleration for the current session.
    /// The session only asks for it (EnableHardwareAcceleratedVideoEncoder).
    var usesHardwareEncoder: Bool {
        sessionQueue.sync {
            guard let session = compressionSession else { return false }
            // An unsupported property or failed query leaves hardware acceleration unconfirmed.
            var usingHardware: CFTypeRef?
            let status = withUnsafeMutablePointer(to: &usingHardware) { valueOut in
                VTSessionCopyProperty(
                    session,
                    key: kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder,
                    allocator: kCFAllocatorDefault,
                    valueOut: valueOut
                )
            }
            return status == noErr && (usingHardware as? Bool) == true
        }
    }

    /// Callable from any capture queue: the frame is submitted on
    /// `sessionQueue`, so it never meets a session that a settings change is
    /// tearing down.
    func encode(pixelBuffer: CVPixelBuffer, presentationTimeStamp: CMTime, captureNanos: UInt64? = nil, submissionID: UInt64 = 0) {
        sessionQueue.sync {
            encodeOnSessionQueue(pixelBuffer: pixelBuffer, presentationTimeStamp: presentationTimeStamp, captureNanos: captureNanos, submissionID: submissionID)
        }
    }

    private func encodeOnSessionQueue(pixelBuffer: CVPixelBuffer, presentationTimeStamp: CMTime, captureNanos: UInt64?, submissionID: UInt64) {
        guard let session = compressionSession else {
            onSubmissionFinished?(submissionID)
            return
        }

        let duration = CMTime(value: 1, timescale: CMTimeScale(frameRate))

        // Uptime clock — MUST match DispatchTime.now().uptimeNanoseconds. Callers
        // in the SCStream path pass the frame's arrival time so downstream
        // frame-age stats include capture-queue residence, not just encode→send;
        // keepalive/fallback callers omit it and are stamped at encode entry.
        let frameAgeOrigin = captureNanos ?? DispatchTime.now().uptimeNanoseconds
        let refconValue = UnsafeMutableRawPointer.allocate(byteCount: 16, alignment: 8)
        refconValue.storeBytes(of: frameAgeOrigin, as: UInt64.self)
        refconValue.storeBytes(of: submissionID, toByteOffset: 8, as: UInt64.self)

        let shouldForceKeyframe = stateLock.withLock { state -> Bool in
            guard state.pendingForceKeyframe else { return false }
            state.pendingForceKeyframe = false
            return true
        }
        let frameProperties: CFDictionary? = shouldForceKeyframe
            ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary
            : nil

        let status = VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: presentationTimeStamp,
            duration: duration,
            frameProperties: frameProperties,
            sourceFrameRefcon: refconValue,
            infoFlagsOut: nil
        )
        if status != noErr {
            // Don't free refconValue here: VideoToolbox may still call the output
            // callback for a rejected submission, which frees it (Chromium and
            // FFmpeg both hit that double free). If no callback comes, 8 bytes leak.
            logEncoderIssue("VTCompressionSessionEncodeFrame failed: \(status)", isDrop: false)
            onSubmissionFinished?(submissionID)
        }
    }

    /// VideoToolbox failures used to vanish silently, leaving a black tablet
    /// and a clean log (upstream #126). Log the first few per session; errors
    /// and frames the encoder dropped have separate budgets, so a burst of
    /// real-time drops can't hide a later error.
    fileprivate func logEncoderIssue(_ message: String, isDrop: Bool) {
        let count = stateLock.withLock { state -> Int in
            if isDrop {
                state.loggedDrops += 1
                return state.loggedDrops
            }
            state.loggedErrors += 1
            return state.loggedErrors
        }
        let limit = isDrop ? 5 : 20
        guard count <= limit else { return }
        let suffix = count == limit ? " (further \(isDrop ? "drops" : "errors") this session not logged)" : ""
        debugLog("⚠️ Encoder: \(message)\(suffix)")
    }

    deinit {
        if let session = compressionSession {
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(session)
        }
    }
}

// Static start code to avoid repeated allocations
private let nalStartCode: [UInt8] = [0, 0, 0, 1]

private let encodingOutputCallback: VTCompressionOutputCallback = { (outputCallbackRefCon, sourceFrameRefCon, status, infoFlags, sampleBuffer) in
    // Get timestamp for frame age tracking. The callback owns the refcon: it is
    // freed here on every path, including errors and drops (it used to leak on
    // those), and nowhere else. A failed or
    // dropped frame still holds the capture-side encode gate until its 250 ms
    // timeout, as before: releasing it early needs per-submission IDs.
    let timestamp: UInt64
    var submissionID: UInt64 = 0
    if let frameRefcon = sourceFrameRefCon {
        submissionID = frameRefcon.load(fromByteOffset: 8, as: UInt64.self)
        timestamp = frameRefcon.load(as: UInt64.self)
        frameRefcon.deallocate()
    } else {
        timestamp = DispatchTime.now().uptimeNanoseconds
    }

    guard let refcon = outputCallbackRefCon else { return }
    let encoder = Unmanaged<VideoEncoder>.fromOpaque(refcon).takeUnretainedValue()
    // Every way out frees the slot, after the frame (if any) reached the sender.
    defer { encoder.onSubmissionFinished?(submissionID) }

    guard status == noErr, let sampleBuffer = sampleBuffer else {
        if status != noErr {
            encoder.logEncoderIssue("output callback status \(status)", isDrop: false)
        } else {
            encoder.logEncoderIssue("frame dropped by encoder (info flags \(infoFlags.rawValue))", isDrop: true)
        }
        return
    }

    // Extract encoded data
    guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }

    var lengthAtOffset: Int = 0
    var totalLength: Int = 0
    var dataPointer: UnsafeMutablePointer<Int8>?

    let statusCode = CMBlockBufferGetDataPointer(
        dataBuffer,
        atOffset: 0,
        lengthAtOffsetOut: &lengthAtOffset,
        totalLengthOut: &totalLength,
        dataPointerOut: &dataPointer
    )

    guard statusCode == kCMBlockBufferNoErr,
          let dataPointer = dataPointer else {
        return
    }

    // Check if this is a keyframe
    let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]]
    let isKeyframe = !(attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)

    // Pre-allocate estimated size to reduce reallocations
    let estimatedSize = totalLength + (isKeyframe ? 256 : 0) + 32
    var frameData = Data(capacity: estimatedSize)

    if isKeyframe {
        if let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer) {
            // Prepend parameter sets: VPS/SPS/PPS for HEVC, SPS/PPS for H.264.
            var parameterSetCount: Int = 0
            let countStatus: OSStatus
            if encoder.codec == .hevc {
                countStatus = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(formatDescription, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil, parameterSetCountOut: &parameterSetCount, nalUnitHeaderLengthOut: nil)
            } else {
                countStatus = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(formatDescription, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil, parameterSetCountOut: &parameterSetCount, nalUnitHeaderLengthOut: nil)
            }
            if countStatus != noErr {
                debugLog("Parameter set count query failed: \(countStatus) — keyframe sent without SPS/PPS")
                parameterSetCount = 0
            }

            for i in 0..<parameterSetCount {
                var parameterSetPointer: UnsafePointer<UInt8>?
                var parameterSetSize: Int = 0
                if encoder.codec == .hevc {
                    CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(formatDescription, parameterSetIndex: i, parameterSetPointerOut: &parameterSetPointer, parameterSetSizeOut: &parameterSetSize, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                } else {
                    CMVideoFormatDescriptionGetH264ParameterSetAtIndex(formatDescription, parameterSetIndex: i, parameterSetPointerOut: &parameterSetPointer, parameterSetSizeOut: &parameterSetSize, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                }

                if let pointer = parameterSetPointer {
                    frameData.append(contentsOf: nalStartCode)
                    frameData.append(pointer, count: parameterSetSize)
                }
            }
        }
    }

    // Convert length-prefixed NAL units to Annex-B format (start codes)
    var offset = 0
    while offset < totalLength {
        // Read 4-byte length
        var nalLength: UInt32 = 0
        memcpy(&nalLength, dataPointer.advanced(by: offset), 4)
        nalLength = UInt32(bigEndian: nalLength)
        offset += 4

        // Add start code and NAL unit data
        frameData.append(contentsOf: nalStartCode)
        let nalPointer = UnsafeRawPointer(dataPointer.advanced(by: offset))
        frameData.append(nalPointer.assumingMemoryBound(to: UInt8.self), count: Int(nalLength))
        offset += Int(nalLength)
    }

    encoder.onEncodedFrame?(frameData, timestamp, isKeyframe)
}

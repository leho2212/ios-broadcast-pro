import Foundation
import VideoToolbox
import CoreMedia

/// Codificador H.264 por hardware (VideoToolbox) en modo tiempo real: sin B-frames, fotograma
/// clave periódico y a petición (cliente nuevo, reconexión). Entrega unidades de acceso Annex B.
final class VideoEncoder: @unchecked Sendable {
    struct Params: Equatable {
        var width: Int
        var height: Int
        var fps: Int
        var bitrate: Int
        var keyFrameIntervalSec: Double
        var profile: H264Profile
    }

    var onConfig: ((VideoConfig) -> Void)?
    var onFrame: ((EncodedFrame) -> Void)?

    private var session: VTCompressionSession?
    private var params: Params?
    private let lock = NSLock()
    private var forceKeyFrame = true
    private var lastConfig: VideoConfig?
    private(set) var encodedFrames: Int64 = 0
    private(set) var droppedFrames: Int64 = 0

    func start(_ p: Params) throws {
        stop()
        var s: VTCompressionSession?
        // Control de tasa de baja latencia (iOS 14.5+); si el codificador no lo admite
        // (p. ej. en el simulador) se crea la sesión estándar.
        let lowLatency = [kVTVideoEncoderSpecification_EnableLowLatencyRateControl: kCFBooleanTrue] as CFDictionary
        var status = VTCompressionSessionCreate(allocator: nil, width: Int32(p.width), height: Int32(p.height),
                                                codecType: kCMVideoCodecType_H264, encoderSpecification: lowLatency,
                                                imageBufferAttributes: nil, compressedDataAllocator: nil,
                                                outputCallback: nil, refcon: nil, compressionSessionOut: &s)
        if status != noErr || s == nil {
            AppLog.w("VideoToolbox sin modo de baja latencia (\(status)); se usa el modo estándar")
            status = VTCompressionSessionCreate(allocator: nil, width: Int32(p.width), height: Int32(p.height),
                                                codecType: kCMVideoCodecType_H264, encoderSpecification: nil,
                                                imageBufferAttributes: nil, compressedDataAllocator: nil,
                                                outputCallback: nil, refcon: nil, compressionSessionOut: &s)
        }
        guard status == noErr, let session = s else {
            throw NSError(domain: "VideoEncoder", code: Int(status),
                          userInfo: [NSLocalizedDescriptionKey: "No se pudo crear el codificador H.264 (\(status))"])
        }
        func set(_ k: CFString, _ v: CFTypeRef) {
            let st = VTSessionSetProperty(session, key: k, value: v)
            if st != noErr { AppLog.w("VideoToolbox: propiedad \(k) no aceptada (\(st))") }
        }
        let level: CFString
        switch p.profile {
        case .baseline: level = kVTProfileLevel_H264_Baseline_AutoLevel
        case .main: level = kVTProfileLevel_H264_Main_AutoLevel
        case .high: level = kVTProfileLevel_H264_High_AutoLevel
        }
        set(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue)
        set(kVTCompressionPropertyKey_ProfileLevel, level)
        set(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
        set(kVTCompressionPropertyKey_AverageBitRate, NSNumber(value: p.bitrate))
        // Límite de picos: 1,5 × la tasa media en ventanas de 1 s (evita ráfagas que saturen la red).
        let bytesPerSec = Double(p.bitrate) * 1.5 / 8
        set(kVTCompressionPropertyKey_DataRateLimits, [NSNumber(value: bytesPerSec), NSNumber(value: 1.0)] as CFArray)
        set(kVTCompressionPropertyKey_ExpectedFrameRate, NSNumber(value: p.fps))
        let gop = max(1, Int((Double(p.fps) * p.keyFrameIntervalSec).rounded()))
        set(kVTCompressionPropertyKey_MaxKeyFrameInterval, NSNumber(value: gop))
        set(kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, NSNumber(value: p.keyFrameIntervalSec))
        if p.profile != .baseline { set(kVTCompressionPropertyKey_H264EntropyMode, kVTH264EntropyMode_CABAC) }
        VTCompressionSessionPrepareToEncodeFrames(session)
        lock.lock()
        self.session = session
        self.params = p
        forceKeyFrame = true
        lastConfig = nil
        encodedFrames = 0
        droppedFrames = 0
        lock.unlock()
        AppLog.i("Codificador H.264 \(p.width)x\(p.height)@\(p.fps) \(p.bitrate / 1000) kb/s, GOP \(gop), perfil \(p.profile.label)")
    }

    func stop() {
        lock.lock()
        let s = session
        session = nil
        lock.unlock()
        if let s {
            VTCompressionSessionCompleteFrames(s, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(s)
        }
    }

    func requestKeyFrame() {
        lock.lock(); forceKeyFrame = true; lock.unlock()
    }

    func encode(_ pixelBuffer: CVPixelBuffer, ptsUs: Int64) {
        lock.lock()
        guard let session, let p = params else { lock.unlock(); return }
        let key = forceKeyFrame
        forceKeyFrame = false
        lock.unlock()
        let pts = CMTime(value: ptsUs, timescale: 1_000_000)
        let duration = CMTime(value: 1, timescale: CMTimeScale(p.fps))
        let props: CFDictionary? = key ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary : nil
        let st = VTCompressionSessionEncodeFrame(session, imageBuffer: pixelBuffer, presentationTimeStamp: pts,
                                                 duration: duration, frameProperties: props, infoFlagsOut: nil) { [weak self] status, _, sb in
            self?.handleOutput(status: status, sampleBuffer: sb, fps: p.fps, bitrate: p.bitrate)
        }
        if st != noErr {
            droppedFrames += 1
            if key { requestKeyFrame() }
        }
    }

    private func handleOutput(status: OSStatus, sampleBuffer: CMSampleBuffer?, fps: Int, bitrate: Int) {
        guard status == noErr, let sb = sampleBuffer, CMSampleBufferDataIsReady(sb) else {
            droppedFrames += 1
            return
        }
        var isKey = true
        if let atts = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]],
           let first = atts.first, let notSync = first[kCMSampleAttachmentKey_NotSync] as? Bool {
            isKey = !notSync
        }
        guard let fd = CMSampleBufferGetFormatDescription(sb) else { return }
        var nalLen: Int32 = 4
        if isKey, let cfg = parameterSets(fd, fps: fps, bitrate: bitrate, nalLength: &nalLen) {
            if cfg != lastConfig {
                lastConfig = cfg
                AppLog.i("H.264: \(cfg)")
                onConfig?(cfg)
            }
        } else {
            var count = 0
            CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fd, parameterSetIndex: 0, parameterSetPointerOut: nil,
                                                               parameterSetSizeOut: nil, parameterSetCountOut: &count,
                                                               nalUnitHeaderLengthOut: &nalLen)
        }
        guard lastConfig != nil, let bb = CMSampleBufferGetDataBuffer(sb) else { return }
        let total = CMBlockBufferGetDataLength(bb)
        var avcc = [UInt8](repeating: 0, count: total)
        let copy = avcc.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(bb, atOffset: 0, dataLength: total, destination: $0.baseAddress!) }
        guard copy == kCMBlockBufferNoErr else { return }
        let annexB = avcc.withUnsafeBytes { H264.avccToAnnexB($0, lengthSize: Int(nalLen)) }
        let pts = CMSampleBufferGetPresentationTimeStamp(sb)
        let ptsUs = Int64(CMTimeGetSeconds(CMTimeConvertScale(pts, timescale: 1_000_000, method: .roundHalfAwayFromZero)) * 1_000_000)
        encodedFrames += 1
        onFrame?(EncodedFrame(kind: .video, data: annexB, ptsUs: ptsUs, isKeyFrame: isKey))
    }

    private func parameterSets(_ fd: CMFormatDescription, fps: Int, bitrate: Int, nalLength: inout Int32) -> VideoConfig? {
        var count = 0
        var sets: [[UInt8]] = []
        var idx = 0
        repeat {
            var ptr: UnsafePointer<UInt8>?
            var size = 0
            let st = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fd, parameterSetIndex: idx, parameterSetPointerOut: &ptr,
                                                                        parameterSetSizeOut: &size, parameterSetCountOut: &count,
                                                                        nalUnitHeaderLengthOut: &nalLength)
            guard st == noErr, let ptr else { return nil }
            sets.append(Array(UnsafeBufferPointer(start: ptr, count: size)))
            idx += 1
        } while idx < count
        guard let sps = sets.first(where: { H264.nalType($0) == H264.nalSps }),
              let pps = sets.first(where: { H264.nalType($0) == H264.nalPps }) else { return nil }
        let dims = CMVideoFormatDescriptionGetDimensions(fd)
        return VideoConfig(width: Int(dims.width), height: Int(dims.height), fps: fps, sps: sps, pps: pps, bitrate: bitrate)
    }
}

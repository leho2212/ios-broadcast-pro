import Foundation
import AVFoundation
import CoreMedia

/// Codificador AAC-LC (AVAudioConverter, por hardware cuando está disponible). Acepta PCM en
/// cualquier formato/frecuencia del micrófono y entrega tramas AAC crudas de 1024 muestras
/// con marcas de tiempo en el reloj común.
final class AudioEncoder: @unchecked Sendable {
    var onConfig: ((AudioConfig) -> Void)?
    var onFrame: ((EncodedFrame) -> Void)?

    let sampleRate: Int
    private let requestedChannels: Int
    private let bitrate: Int
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private var outputFormat: AVAudioFormat?
    private var nextPtsUs: Int64?
    private var producedFrames: Int64 = 0
    private var basePtsUs: Int64 = 0
    private let queue = DispatchQueue(label: "audio-encoder")

    init(sampleRate: Int, channels: Int, bitrate: Int) {
        self.sampleRate = sampleRate
        self.requestedChannels = channels
        self.bitrate = bitrate
    }

    private func setup(for input: AVAudioFormat) -> Bool {
        let channels = min(requestedChannels, Int(input.channelCount))
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
        ]
        guard let out = AVAudioFormat(settings: settings), let conv = AVAudioConverter(from: input, to: out) else {
            AppLog.e("AAC: no se pudo crear el convertidor desde \(input)")
            return false
        }
        conv.bitRate = bitrate
        converter = conv
        inputFormat = input
        outputFormat = out
        nextPtsUs = nil
        let cfg = AudioConfig(sampleRate: sampleRate, channels: channels,
                              audioSpecificConfig: Aac.audioSpecificConfig(sampleRate: sampleRate, channels: channels), bitrate: bitrate)
        AppLog.i("AAC-LC \(sampleRate) Hz, \(channels) canal(es), \(bitrate / 1000) kb/s (entrada: \(Int(input.sampleRate)) Hz, \(input.channelCount) canal(es))")
        onConfig?(cfg)
        return true
    }

    /// Muestras del micrófono (AVCaptureAudioDataOutput).
    func encode(sampleBuffer sb: CMSampleBuffer) {
        guard let fd = CMSampleBufferGetFormatDescription(sb),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd) else { return }
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sb))
        guard frames > 0, let fmt = AVAudioFormat(streamDescription: asbd),
              let pcm = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames) else { return }
        pcm.frameLength = frames
        let st = CMSampleBufferCopyPCMDataIntoAudioBufferList(sb, at: 0, frameCount: Int32(frames), into: pcm.mutableAudioBufferList)
        guard st == noErr else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sb)
        let ptsUs = Int64(CMTimeGetSeconds(pts) * 1_000_000)
        encode(pcm: pcm, ptsUs: ptsUs)
    }

    /// PCM ya preparado (p. ej. el tono de la señal de prueba).
    func encode(pcm: AVAudioPCMBuffer, ptsUs: Int64) {
        queue.async { [self] in
            if converter == nil || inputFormat != pcm.format {
                guard setup(for: pcm.format) else { return }
            }
            // Marca de tiempo: se cuenta por muestras para que las tramas AAC sean exactamente
            // contiguas; si la entrada salta (interrupción) más de 100 ms, se resincroniza.
            let expected = basePtsUs + producedFrames * 1_000_000 / Int64(sampleRate)
            if nextPtsUs == nil || abs(ptsUs - expected) > 100_000 {
                basePtsUs = ptsUs
                producedFrames = 0
                nextPtsUs = ptsUs
            }
            convert(pcm)
        }
    }

    private func convert(_ pcm: AVAudioPCMBuffer) {
        guard let converter, let out = outputFormat else { return }
        var consumed = false
        while true {
            let buf = AVAudioCompressedBuffer(format: out, packetCapacity: 8, maximumPacketSize: max(converter.maximumOutputPacketSize, 2048))
            var error: NSError?
            let status = converter.convert(to: buf, error: &error) { _, inputStatus in
                if consumed {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                consumed = true
                inputStatus.pointee = .haveData
                return pcm
            }
            if status == .error {
                AppLog.e("AAC: error de conversión \(error?.localizedDescription ?? "")")
                return
            }
            emitPackets(buf)
            if status != .haveData { return }
        }
    }

    private func emitPackets(_ buf: AVAudioCompressedBuffer) {
        guard buf.packetCount > 0, let descs = buf.packetDescriptions else { return }
        let base = buf.data.assumingMemoryBound(to: UInt8.self)
        for i in 0..<Int(buf.packetCount) {
            let d = descs[i]
            let size = Int(d.mDataByteSize)
            if size <= 0 { continue }
            let bytes = Array(UnsafeBufferPointer(start: base + Int(d.mStartOffset), count: size))
            let pts = basePtsUs + producedFrames * 1_000_000 / Int64(sampleRate)
            producedFrames += 1024
            onFrame?(EncodedFrame(kind: .audio, data: bytes, ptsUs: pts, isKeyFrame: true))
        }
    }

    func reset() {
        queue.async { [self] in converter = nil; inputFormat = nil; nextPtsUs = nil }
    }
}

import Foundation
import AVFoundation

/// Cadena de transmisión sin interfaz: fuente → codificadores → StreamHub → salidas.
/// Todo lo que ocurre aquí corre en colas de fondo; la interfaz solo lee estados y estadísticas.
final class Pipeline: @unchecked Sendable {
    let settings: StreamSettings
    let hub: StreamHub
    private let videoEncoder = VideoEncoder()
    private var audioEncoder: AudioEncoder?
    private let lock = NSLock()
    private var encoderSize: (Int, Int)?
    private var framesIn: Int64 = 0
    private(set) var rtp: RtpUdpOutput?
    private(set) var videoConfig: VideoConfig?

    init(settings: StreamSettings, onState: @escaping (OutputSink, SinkState, String?) -> Void) {
        self.settings = settings
        let enc = videoEncoder
        hub = StreamHub { enc.requestKeyFrame() }
        hub.stateListener = onState
        videoEncoder.onConfig = { [weak self] c in
            self?.lock.lock(); self?.videoConfig = c; self?.lock.unlock()
            self?.hub.onVideoConfig(c)
        }
        videoEncoder.onFrame = { [weak self] f in self?.hub.onFrame(f) }
        if settings.audioEnabled {
            let a = AudioEncoder(sampleRate: settings.audioSampleRate, channels: settings.audioStereo ? 2 : 1,
                                 bitrate: settings.audioBitrateKbps * 1000)
            a.onConfig = { [weak self] c in self?.hub.onAudioConfig(c) }
            a.onFrame = { [weak self] f in self?.hub.onFrame(f) }
            audioEncoder = a
        }
    }

    /// Crea y arranca las salidas activas. Lanza el primer error de configuración.
    func startOutputs() throws {
        let s = settings
        let log: (String) -> Void = { AppLog.i($0) }
        if s.srtEnabled {
            let mode = SrtMode(rawValue: s.srtMode) ?? .caller
            try hub.add(SrtOutput(mode: mode, host: s.srtHost.trimmingCharacters(in: .whitespaces), port: s.srtPort,
                                  latencyMs: s.srtLatencyMs, passphrase: s.srtPassphrase, keyLength: s.srtKeyLength,
                                  streamId: s.srtStreamId, log: log))
        }
        if s.rtspEnabled {
            try hub.add(RtspServer(port: s.rtspPort, path: s.rtspPath, includeAudio: s.audioEnabled, log: log))
        }
        if s.rtpEnabled {
            let r = try RtpUdpOutput(destination: s.rtpHost.trimmingCharacters(in: .whitespaces), videoPort: s.rtpPort,
                                     includeAudio: s.audioEnabled)
            try hub.add(r)
            rtp = r
        }
    }

    /// Fotograma de la cámara o de la señal de prueba (cola serie de la fuente).
    func video(_ pb: CVPixelBuffer, ptsUs: Int64) {
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        lock.lock()
        framesIn += 1
        let needsStart = encoderSize == nil || encoderSize! != (w, h)
        if needsStart { encoderSize = (w, h) }
        lock.unlock()
        if needsStart {
            do {
                try videoEncoder.start(.init(width: w, height: h, fps: settings.fps, bitrate: settings.videoBitrateKbps * 1000,
                                             keyFrameIntervalSec: settings.keyFrameIntervalSec, profile: settings.profile))
            } catch {
                AppLog.e("\(error.localizedDescription)")
                return
            }
        }
        videoEncoder.encode(pb, ptsUs: ptsUs)
    }

    func audio(_ sb: CMSampleBuffer) { audioEncoder?.encode(sampleBuffer: sb) }
    func audio(_ pcm: AVAudioPCMBuffer, ptsUs: Int64) { audioEncoder?.encode(pcm: pcm, ptsUs: ptsUs) }

    func requestKeyFrame() { videoEncoder.requestKeyFrame() }

    /// Fotogramas recibidos de la fuente desde la última llamada.
    func takeFrameCount() -> Int64 {
        lock.lock(); defer { lock.unlock() }
        let n = framesIn; framesIn = 0; return n
    }

    var encoderDropped: Int64 { videoEncoder.droppedFrames }
    var currentVideoConfig: VideoConfig? { lock.lock(); defer { lock.unlock() }; return videoConfig }

    func stop() {
        videoEncoder.stop()
        hub.removeAll()
    }
}

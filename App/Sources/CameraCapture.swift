import Foundation
import AVFoundation

/// Captura de cámara y micrófono con AVFoundation. Las marcas de tiempo de vídeo y audio vienen
/// del mismo reloj de host, así que la sincronía A/V se conserva sin ajustes manuales.
final class CameraCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    var onVideo: ((CVPixelBuffer, Int64) -> Void)?
    var onAudio: ((CMSampleBuffer) -> Void)?
    var onInterruption: ((String?) -> Void)?

    private let sessionQueue = DispatchQueue(label: "capture-session")
    private let videoQueue = DispatchQueue(label: "capture-video", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "capture-audio", qos: .userInteractive)
    private(set) var device: AVCaptureDevice?
    private var observers: [NSObjectProtocol] = []

    struct CaptureError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func device(for kind: VideoSourceKind) -> AVCaptureDevice? {
        switch kind {
        case .backWide: return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        case .backUltraWide: return AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back)
        case .backTelephoto: return AVCaptureDevice.default(.builtInTelephotoCamera, for: .video, position: .back)
        case .front: return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
        case .external:
            if #available(iOS 17.0, *) {
                return AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .video, position: .unspecified).devices.first
            }
            return nil
        case .testPattern: return nil
        }
    }

    /// Fuentes disponibles en este dispositivo (para el selector de Ajustes).
    static func availableSources() -> [VideoSourceKind] {
        VideoSourceKind.allCases.filter { $0 == .testPattern || device(for: $0) != nil }
    }

    /// Busca un formato con la resolución y la cadencia pedidas (preferencia: 4:2:0 de rango completo).
    private static func bestFormat(_ d: AVCaptureDevice, width: Int, height: Int, fps: Int) -> AVCaptureDevice.Format? {
        let candidates = d.formats.filter { f in
            let dims = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return Int(dims.width) == width && Int(dims.height) == height &&
                f.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= Double(fps) && Double(fps) <= $0.maxFrameRate }
        }
        let full = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        let video = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        return candidates.first { CMFormatDescriptionGetMediaSubType($0.formatDescription) == video }
            ?? candidates.first { CMFormatDescriptionGetMediaSubType($0.formatDescription) == full }
            ?? candidates.first
    }

    func configure(_ s: StreamSettings) throws {
        var thrown: Error?
        sessionQueue.sync {
            do { try configureOnQueue(s) } catch { thrown = error }
        }
        if let thrown { throw thrown }
    }

    private func configureOnQueue(_ s: StreamSettings) throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        for i in session.inputs { session.removeInput(i) }
        for o in session.outputs { session.removeOutput(o) }

        guard let dev = Self.device(for: s.source) else {
            throw CaptureError(message: s.source == .external
                ? "No hay ninguna cámara USB conectada. Las cámaras UVC solo funcionan en iPad con iPadOS 17 o posterior."
                : "Esta cámara no está disponible en este dispositivo.")
        }
        device = dev
        let input = try AVCaptureDeviceInput(device: dev)
        guard session.canAddInput(input) else { throw CaptureError(message: "No se pudo usar la cámara") }
        session.addInput(input)

        // Formato exacto (resolución + fps). Si no existe se informa, sin escalar a escondidas.
        guard let format = Self.bestFormat(dev, width: s.resolution.width, height: s.resolution.height, fps: s.fps) else {
            throw CaptureError(message: "Esta cámara no admite \(s.resolution.label) a \(s.fps) fps. Prueba otra resolución o cadencia.")
        }
        try dev.lockForConfiguration()
        dev.activeFormat = format
        dev.activeVideoMinFrameDuration = CMTime(value: 1, timescale: CMTimeScale(s.fps))
        dev.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: CMTimeScale(s.fps))
        if dev.isFocusModeSupported(.continuousAutoFocus) { dev.focusMode = .continuousAutoFocus }
        if dev.isExposureModeSupported(.continuousAutoExposure) { dev.exposureMode = .continuousAutoExposure }
        dev.unlockForConfiguration()

        let vout = AVCaptureVideoDataOutput()
        vout.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        vout.alwaysDiscardsLateVideoFrames = true
        vout.setSampleBufferDelegate(self, queue: videoQueue)
        guard session.canAddOutput(vout) else { throw CaptureError(message: "No se pudo crear la salida de vídeo") }
        session.addOutput(vout)
        if let c = vout.connection(with: .video) {
            if s.orientation == .landscape {
                if c.isVideoOrientationSupported { c.videoOrientation = .landscapeRight }
            } else if c.isVideoOrientationSupported {
                c.videoOrientation = .portrait
            }
            if c.isVideoStabilizationSupported { c.preferredVideoStabilizationMode = s.stabilization ? .standard : .off }
            if dev.position == .front && c.isVideoMirroringSupported { c.isVideoMirrored = false }
        }

        if s.audioEnabled, let mic = AVCaptureDevice.default(for: .audio) {
            let ain = try AVCaptureDeviceInput(device: mic)
            if session.canAddInput(ain) { session.addInput(ain) }
            let aout = AVCaptureAudioDataOutput()
            aout.setSampleBufferDelegate(self, queue: audioQueue)
            if session.canAddOutput(aout) { session.addOutput(aout) }
        }
        let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        AppLog.i("Cámara: \(dev.localizedName), \(dims.width)x\(dims.height)@\(s.fps), audio \(s.audioEnabled ? "sí" : "no")")
    }

    func start() {
        observe()
        sessionQueue.async { [session] in if !session.isRunning { session.startRunning() } }
    }

    func stop() {
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers.removeAll()
        sessionQueue.sync { [session] in if session.isRunning { session.stopRunning() } }
    }

    private func observe() {
        guard observers.isEmpty else { return }
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .AVCaptureSessionWasInterrupted, object: session, queue: .main) { [weak self] n in
            var reason = "La cámara se ha interrumpido."
            if let raw = n.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int,
               let r = AVCaptureSession.InterruptionReason(rawValue: raw) {
                switch r {
                case .videoDeviceNotAvailableInBackground: reason = "iOS no permite usar la cámara en segundo plano. Vuelve a la app para seguir transmitiendo."
                case .audioDeviceInUseByAnotherClient, .videoDeviceInUseByAnotherClient: reason = "Otra app está usando la cámara o el micrófono."
                case .videoDeviceNotAvailableDueToSystemPressure: reason = "iOS ha detenido la cámara por temperatura o carga del sistema."
                case .videoDeviceNotAvailableWithMultipleForegroundApps: reason = "La cámara no está disponible en multitarea (Split View)."
                default: break
                }
            }
            AppLog.w("Captura interrumpida: \(reason)")
            self?.onInterruption?(reason)
        })
        observers.append(nc.addObserver(forName: .AVCaptureSessionInterruptionEnded, object: session, queue: .main) { [weak self] _ in
            AppLog.i("Captura reanudada")
            self?.onInterruption?(nil)
        })
        observers.append(nc.addObserver(forName: .AVCaptureSessionRuntimeError, object: session, queue: .main) { [weak self] n in
            let e = n.userInfo?[AVCaptureSessionErrorKey] as? NSError
            AppLog.e("Error de captura: \(e?.localizedDescription ?? "desconocido")")
            self?.sessionQueue.async { self?.session.startRunning() }
        })
    }

    // MARK: - Zoom, enfoque y luz

    func setZoom(_ factor: CGFloat) {
        guard let d = device else { return }
        sessionQueue.async {
            guard (try? d.lockForConfiguration()) != nil else { return }
            d.videoZoomFactor = max(d.minAvailableVideoZoomFactor, min(factor, min(d.maxAvailableVideoZoomFactor, 10)))
            d.unlockForConfiguration()
        }
    }

    var zoomFactor: CGFloat { device?.videoZoomFactor ?? 1 }

    func setTorch(_ on: Bool) {
        guard let d = device, d.hasTorch else { return }
        sessionQueue.async {
            guard (try? d.lockForConfiguration()) != nil else { return }
            d.torchMode = on ? .on : .off
            d.unlockForConfiguration()
        }
    }

    /// Bloquea o libera enfoque y exposición (útil en plano fijo para que no «respire»).
    func setFocusExposureLocked(_ locked: Bool) {
        guard let d = device else { return }
        sessionQueue.async {
            guard (try? d.lockForConfiguration()) != nil else { return }
            if locked {
                if d.isFocusModeSupported(.locked) { d.focusMode = .locked }
                if d.isExposureModeSupported(.locked) { d.exposureMode = .locked }
            } else {
                if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
                if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
            }
            d.unlockForConfiguration()
        }
    }

    // MARK: - Delegados

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output is AVCaptureVideoDataOutput {
            guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            onVideo?(pb, Int64(CMTimeGetSeconds(pts) * 1_000_000))
        } else {
            onAudio?(sampleBuffer)
        }
    }
}

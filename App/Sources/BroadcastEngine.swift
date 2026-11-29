import Foundation
import AVFoundation
import UIKit
import Combine

/// Estado de la app para la interfaz. Las actualizaciones publicadas se hacen en el hilo principal.
final class BroadcastEngine: ObservableObject {
    enum Phase { case idle, live }

    struct OutputStatus: Identifiable {
        let name: String
        var state: SinkState
        var message: String?
        var endpoint: String
        var snapshot: TransportStats.Snapshot?
        var id: String { name }
    }

    @Published var settings: StreamSettings { didSet { if settings != oldValue { settings.save() } } }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var outputs: [OutputStatus] = []
    @Published var errorMessage: String?
    @Published private(set) var warnings: [String] = []
    @Published private(set) var interruption: String?
    @Published private(set) var fps: Double = 0
    @Published private(set) var videoInfo: String = ""
    @Published private(set) var links: [LinkInfo] = []
    @Published private(set) var thermal: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var previewRunning = false
    @Published var torch = false { didSet { camera.setTorch(torch) } }
    @Published var focusLocked = false { didSet { camera.setFocusExposureLocked(focusLocked) } }

    let camera = CameraCapture()
    private var pattern: TestPatternSource?
    private var pipeline: Pipeline?
    private var timer: Timer?
    private var startDate: Date?
    private var configuredSettings: StreamSettings?

    init() {
        settings = StreamSettings.load()
        links = NetworkInfo.links()
        NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.thermal = ProcessInfo.processInfo.thermalState
        }
        camera.onInterruption = { [weak self] reason in
            self?.interruption = reason
            if reason == nil { self?.pipeline?.requestKeyFrame() }
        }
    }

    var isLive: Bool { phase == .live }

    // MARK: - Vista previa

    /// Prepara la cámara (o la señal de prueba) para la vista previa, pidiendo permisos si hace falta.
    func preparePreview() {
        links = NetworkInfo.links()
        guard phase == .idle else { return }
        if settings.source == .testPattern {
            camera.stop()
            previewRunning = false
            configuredSettings = settings
            return
        }
        requestPermissions { [weak self] ok in
            guard let self else { return }
            guard ok else {
                self.errorMessage = "Sin permiso de cámara o micrófono. Actívalo en Ajustes › Privacidad › Cámara / Micrófono."
                return
            }
            do {
                if self.configuredSettings != self.settings || !self.camera.session.isRunning {
                    try self.camera.configure(self.settings)
                    self.configuredSettings = self.settings
                }
                self.camera.start()
                self.previewRunning = true
            } catch {
                self.previewRunning = false
                self.errorMessage = error.localizedDescription
            }
        }
    }

    private func requestPermissions(_ done: @escaping (Bool) -> Void) {
        let wantAudio = settings.audioEnabled
        AVCaptureDevice.requestAccess(for: .video) { v in
            if !wantAudio { DispatchQueue.main.async { done(v) }; return }
            AVCaptureDevice.requestAccess(for: .audio) { a in DispatchQueue.main.async { done(v && a) } }
        }
    }

    // MARK: - Transmisión

    func start() {
        guard phase == .idle else { return }
        errorMessage = nil
        let problems = settings.validate()
        if !problems.isEmpty { errorMessage = problems.joined(separator: "\n"); return }

        links = NetworkInfo.links()
        var notes: [String] = []
        func check(_ dest: String?, _ dir: Direction) -> Bool {
            let plan = RoutePlanner.plan(links: links, destination: dest, direction: dir)
            if let e = plan.error { errorMessage = e; return false }
            notes += plan.warnings
            return true
        }
        let s = settings
        if s.srtEnabled {
            let listener = s.srtMode == "listener"
            if !check(listener ? nil : s.srtHost, listener ? .inbound : .outbound) { return }
        }
        if s.rtspEnabled && !check(nil, .inbound) { return }
        if s.rtpEnabled && !check(s.rtpHost, .outbound) { return }
        var seen = Set<String>()
        warnings = notes.filter { seen.insert($0).inserted }

        let p = Pipeline(settings: s) { [weak self] sink, state, msg in
            DispatchQueue.main.async { self?.updateOutput(sink, state, msg) }
        }
        do {
            // La fuente se prepara antes de abrir puertos, para fallar pronto si la cámara no admite el formato.
            if s.source == .testPattern {
                camera.stop()
                previewRunning = false
                let tp = TestPatternSource(width: s.orientation == .landscape ? s.resolution.width : s.resolution.height,
                                           height: s.orientation == .landscape ? s.resolution.height : s.resolution.width,
                                           fps: s.fps, audio: s.audioEnabled)
                tp.onVideo = { [weak p] pb, pts in p?.video(pb, ptsUs: pts) }
                tp.onAudio = { [weak p] buf, pts in p?.audio(buf, ptsUs: pts) }
                pattern = tp
            } else if configuredSettings != s || !camera.session.isRunning {
                try camera.configure(s)
                configuredSettings = s
            }
            outputs = []
            try p.startOutputs()
            outputs = p.hub.outputs.map { OutputStatus(name: $0.name, state: $0.state, message: nil, endpoint: endpoint(for: $0)) }
        } catch {
            p.stop()
            pattern = nil
            errorMessage = error.localizedDescription
            AppLog.e("No se pudo iniciar: \(error.localizedDescription)")
            return
        }
        pipeline = p
        if let tp = pattern {
            tp.start()
        } else {
            camera.onVideo = { [weak p] pb, pts in p?.video(pb, ptsUs: pts) }
            camera.onAudio = { [weak p] sb in p?.audio(sb) }
            camera.start()
            previewRunning = true
        }
        phase = .live
        startDate = Date()
        UIApplication.shared.isIdleTimerDisabled = true
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        AppLog.i("Transmisión iniciada")
    }

    func stop() {
        guard phase == .live else { return }
        timer?.invalidate(); timer = nil
        camera.onVideo = nil
        camera.onAudio = nil
        pattern?.stop(); pattern = nil
        let p = pipeline
        pipeline = nil
        DispatchQueue.global(qos: .userInitiated).async { p?.stop() }
        phase = .idle
        fps = 0
        elapsed = 0
        warnings = []
        UIApplication.shared.isIdleTimerDisabled = false
        for i in outputs.indices { outputs[i].state = .stopped; outputs[i].message = nil }
        AppLog.i("Transmisión detenida")
        preparePreview()
    }

    private func endpoint(for sink: OutputSink) -> String {
        let ip = NetworkInfo.primaryIP
        switch sink {
        case let r as RtspServer: return "rtsp://\(ip):\(r.port)/\(r.path)"
        case let srt as SrtOutput where srt.mode == .listener: return "srt://\(ip):\(srt.port) (vMix en Caller)"
        default: return sink.describeEndpoint()
        }
    }

    private func updateOutput(_ sink: OutputSink, _ state: SinkState, _ msg: String?) {
        if let i = outputs.firstIndex(where: { $0.name == sink.name }) {
            outputs[i].state = state
            if let msg { outputs[i].message = msg }
        }
    }

    private func tick() {
        guard let p = pipeline else { return }
        fps = Double(p.takeFrameCount())
        if let d = startDate { elapsed = Date().timeIntervalSince(d) }
        if let v = p.currentVideoConfig {
            videoInfo = "\(v.width)x\(v.height) · \(settings.fps) fps · H.264 \(settings.profile.label) · \(settings.videoBitrateKbps / 1000) Mb/s"
        }
        let sinks = p.hub.outputs
        for i in outputs.indices {
            if let s = sinks.first(where: { $0.name == outputs[i].name }) {
                outputs[i].snapshot = s.stats.snapshot()
                outputs[i].state = s.state
            }
        }
    }

    /// SDP para la salida RTP (vMix lo necesita para abrir el flujo).
    func rtpSdp() -> String? {
        pipeline?.rtp?.buildSdp(sourceAddress: NetworkInfo.primaryIP)
    }

    func appDidBecomeActive() {
        links = NetworkInfo.links()
        pipeline?.requestKeyFrame()
        if phase == .idle { preparePreview() }
    }

    /// Arranque automático para las pruebas en el simulador (`-BPAutostart YES`).
    func autostartIfRequested() {
        guard UserDefaults.standard.bool(forKey: "BPAutostart") else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.start() }
    }
}

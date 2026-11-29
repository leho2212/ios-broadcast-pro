import Foundation

/// Fuente de vídeo.
enum VideoSourceKind: String, Codable, CaseIterable, Identifiable {
    case backWide, backUltraWide, backTelephoto, front, external, testPattern
    var id: String { rawValue }
    var label: String {
        switch self {
        case .backWide: return "Trasera gran angular"
        case .backUltraWide: return "Trasera ultra gran angular"
        case .backTelephoto: return "Trasera teleobjetivo"
        case .front: return "Frontal"
        case .external: return "Cámara USB externa (solo iPad)"
        case .testPattern: return "Señal de prueba (barras + tono)"
        }
    }
}

enum VideoResolution: String, Codable, CaseIterable, Identifiable {
    case hd720 = "1280x720", hd1080 = "1920x1080", uhd4k = "3840x2160"
    var id: String { rawValue }
    var width: Int { switch self { case .hd720: return 1280; case .hd1080: return 1920; case .uhd4k: return 3840 } }
    var height: Int { switch self { case .hd720: return 720; case .hd1080: return 1080; case .uhd4k: return 2160 } }
    var label: String { switch self { case .hd720: return "720p"; case .hd1080: return "1080p"; case .uhd4k: return "4K (2160p)" } }
}

enum H264Profile: String, Codable, CaseIterable, Identifiable {
    case baseline, main, high
    var id: String { rawValue }
    var label: String { switch self { case .baseline: return "Baseline"; case .main: return "Main"; case .high: return "High" } }
}

enum CaptureOrientation: String, Codable, CaseIterable, Identifiable {
    case landscape, portrait
    var id: String { rawValue }
    var label: String { self == .landscape ? "Horizontal" : "Vertical" }
}

/// Configuración persistente (UserDefaults, JSON). Los valores por defecto están pensados para
/// vMix en una red local: 1080p30, 8 Mb/s, fotograma clave cada segundo, SRT Caller con 120 ms.
struct StreamSettings: Codable, Equatable {
    // Vídeo
    var source: VideoSourceKind = .backWide
    var resolution: VideoResolution = .hd1080
    var fps: Int = 30
    var videoBitrateKbps: Int = 8000
    var keyFrameIntervalSec: Double = 1.0
    var profile: H264Profile = .high
    var orientation: CaptureOrientation = .landscape
    var stabilization: Bool = false

    // Audio
    var audioEnabled: Bool = true
    var audioBitrateKbps: Int = 128
    var audioSampleRate: Int = 48000
    var audioStereo: Bool = false

    // SRT
    var srtEnabled: Bool = true
    var srtMode: String = "caller"
    var srtHost: String = "192.168.1.100"
    var srtPort: Int = 9000
    var srtLatencyMs: Int = 120
    var srtPassphrase: String = ""
    var srtKeyLength: Int = 16
    var srtStreamId: String = ""

    // RTSP
    var rtspEnabled: Bool = false
    var rtspPort: Int = 8554
    var rtspPath: String = "live"

    // RTP
    var rtpEnabled: Bool = false
    var rtpHost: String = "192.168.1.100"
    var rtpPort: Int = 5004

    static let fpsOptions = [24, 25, 30, 50, 60]

    init() {}

    // Decodificación tolerante: un campo nuevo o que falte toma su valor por defecto.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = StreamSettings()
        func v<T: Decodable>(_ k: CodingKeys, _ def: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? def }
        source = v(.source, d.source); resolution = v(.resolution, d.resolution); fps = v(.fps, d.fps)
        videoBitrateKbps = v(.videoBitrateKbps, d.videoBitrateKbps); keyFrameIntervalSec = v(.keyFrameIntervalSec, d.keyFrameIntervalSec)
        profile = v(.profile, d.profile); orientation = v(.orientation, d.orientation); stabilization = v(.stabilization, d.stabilization)
        audioEnabled = v(.audioEnabled, d.audioEnabled); audioBitrateKbps = v(.audioBitrateKbps, d.audioBitrateKbps)
        audioSampleRate = v(.audioSampleRate, d.audioSampleRate); audioStereo = v(.audioStereo, d.audioStereo)
        srtEnabled = v(.srtEnabled, d.srtEnabled); srtMode = v(.srtMode, d.srtMode); srtHost = v(.srtHost, d.srtHost)
        srtPort = v(.srtPort, d.srtPort); srtLatencyMs = v(.srtLatencyMs, d.srtLatencyMs); srtPassphrase = v(.srtPassphrase, d.srtPassphrase)
        srtKeyLength = v(.srtKeyLength, d.srtKeyLength); srtStreamId = v(.srtStreamId, d.srtStreamId)
        rtspEnabled = v(.rtspEnabled, d.rtspEnabled); rtspPort = v(.rtspPort, d.rtspPort); rtspPath = v(.rtspPath, d.rtspPath)
        rtpEnabled = v(.rtpEnabled, d.rtpEnabled); rtpHost = v(.rtpHost, d.rtpHost); rtpPort = v(.rtpPort, d.rtpPort)
    }

    /// Errores de configuración que impedirían transmitir (se muestran antes de empezar).
    func validate() -> [String] {
        var e: [String] = []
        if !srtEnabled && !rtspEnabled && !rtpEnabled { e.append("Activa al menos una salida (SRT, RTSP o RTP).") }
        if srtEnabled {
            if srtMode != "listener" && srtHost.trimmingCharacters(in: .whitespaces).isEmpty { e.append("SRT: falta la IP del receptor.") }
            if !(1...65535).contains(srtPort) { e.append("SRT: puerto no válido.") }
            if !srtPassphrase.isEmpty && !(10...79).contains(srtPassphrase.count) { e.append("SRT: la contraseña debe tener entre 10 y 79 caracteres.") }
        }
        if rtspEnabled && !(1024...65535).contains(rtspPort) { e.append("RTSP: usa un puerto entre 1024 y 65535.") }
        if rtpEnabled {
            if rtpHost.trimmingCharacters(in: .whitespaces).isEmpty { e.append("RTP: falta la IP de destino.") }
            if !(1024...65532).contains(rtpPort) || rtpPort % 2 != 0 { e.append("RTP: el puerto debe ser par, entre 1024 y 65532.") }
        }
        if srtEnabled && rtspEnabled && srtMode == "listener" && srtPort == rtspPort { e.append("SRT y RTSP no pueden usar el mismo puerto.") }
        return e
    }

    private static let key = "streamSettings.v1"

    static func load() -> StreamSettings {
        var s = StreamSettings()
        if let d = UserDefaults.standard.data(forKey: key), let v = try? JSONDecoder().decode(StreamSettings.self, from: d) { s = v }
        // Parámetros de arranque para pruebas automáticas (simulador en CI):
        //   -BPTestPattern YES  -BPOutputs rtsp,srt  -BPSrtHost 127.0.0.1 -BPSrtPort 9000 -BPSrtMode listener
        let ud = UserDefaults.standard
        if ud.bool(forKey: "BPTestPattern") { s.source = .testPattern }
        if let outs = ud.string(forKey: "BPOutputs") {
            let set = Set(outs.lowercased().split(separator: ",").map(String.init))
            s.srtEnabled = set.contains("srt"); s.rtspEnabled = set.contains("rtsp"); s.rtpEnabled = set.contains("rtp")
        }
        if let h = ud.string(forKey: "BPSrtHost") { s.srtHost = h }
        if ud.integer(forKey: "BPSrtPort") > 0 { s.srtPort = ud.integer(forKey: "BPSrtPort") }
        if let m = ud.string(forKey: "BPSrtMode") { s.srtMode = m }
        if let h = ud.string(forKey: "BPRtpHost") { s.rtpHost = h }
        if ud.integer(forKey: "BPRtpPort") > 0 { s.rtpPort = ud.integer(forKey: "BPRtpPort") }
        if let r = ud.string(forKey: "BPResolution"), let res = VideoResolution(rawValue: r) { s.resolution = res }
        return s
    }

    func save() {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.key) }
    }
}

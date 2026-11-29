import Foundation
import XCTest
@testable import BroadcastCore

/// Material de prueba real: FFmpeg genera un H.264 (libx264, sin B-frames, GOP 30, como el
/// codificador por hardware del iPhone en modo tiempo real) y un AAC-LC. Las pruebas alimentan el
/// núcleo con esas tramas y usan FFmpeg/FFprobe como receptor (vMix usa FFmpeg internamente).
enum TestMedia {
    static let fps = 30
    static let seconds = 8
    static let dir: URL = {
        let base = ProcessInfo.processInfo.environment["TEST_OUTPUT_DIR"] ?? FileManager.default.currentDirectoryPath + "/test-output"
        let u = URL(fileURLWithPath: base)
        try? FileManager.default.createDirectory(at: u.appendingPathComponent("received"), withIntermediateDirectories: true)
        return u
    }()
    static var received: URL { dir.appendingPathComponent("received") }

    static func which(_ tool: String) -> String? {
        for p in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"] {
            let f = "\(p)/\(tool)"
            if FileManager.default.isExecutableFile(atPath: f) { return f }
        }
        return nil
    }

    static var ffmpegAvailable: Bool { which("ffmpeg") != nil && which("ffprobe") != nil }

    static func requireFfmpeg() throws {
        try XCTSkipUnless(ffmpegAvailable, "ffmpeg no instalado: prueba omitida")
    }

    @discardableResult
    static func run(_ args: [String], timeout: TimeInterval = 60) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: which(args[0]) ?? args[0])
        p.arguments = Array(args.dropFirst())
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if p.isRunning { p.terminate(); throw NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Tiempo agotado: \(args)"]) }
        let out = String(decoding: data, as: UTF8.self)
        guard p.terminationStatus == 0 else {
            throw NSError(domain: "test", code: Int(p.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "Falló \(args): \(out)"])
        }
        return out
    }

    /// Lanza un proceso en segundo plano con la salida a un archivo de registro.
    static func start(_ args: [String], log: URL) throws -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: which(args[0]) ?? args[0])
        p.arguments = Array(args.dropFirst())
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let h = try FileHandle(forWritingTo: log)
        p.standardOutput = h
        p.standardError = h
        p.standardInput = FileHandle.nullDevice
        try p.run()
        return p
    }

    static func waitExit(_ p: Process, timeout: TimeInterval) {
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if p.isRunning { p.interrupt(); Thread.sleep(forTimeInterval: 1) }
        if p.isRunning { p.terminate() }
        p.waitUntilExit()
    }

    static let h264File: URL = {
        let f = dir.appendingPathComponent("video.h264")
        if !FileManager.default.fileExists(atPath: f.path) {
            _ = try? run(["ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=1280x720:rate=\(fps)",
                          "-t", "\(seconds)", "-c:v", "libx264", "-preset", "veryfast", "-profile:v", "high", "-bf", "0",
                          "-g", "\(fps)", "-pix_fmt", "yuv420p", "-x264-params", "aud=1:repeat-headers=1", "-f", "h264", f.path])
        }
        return f
    }()

    static let aacFile: URL = {
        let f = dir.appendingPathComponent("audio.aac")
        if !FileManager.default.fileExists(atPath: f.path) {
            _ = try? run(["ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=1000:sample_rate=48000",
                          "-ac", "2", "-t", "\(seconds)", "-c:a", "aac", "-b:a", "128k", "-f", "adts", f.path])
        }
        return f
    }()

    static func bytes(_ u: URL) -> [UInt8] { (try? [UInt8](Data(contentsOf: u))) ?? [] }

    /// Unidades de acceso H.264 (Annex B), separadas por AUD, con indicador de IDR.
    static func videoAccessUnits() -> [([UInt8], Bool)] {
        var aus: [[[UInt8]]] = []
        for n in H264.splitAnnexB(bytes(h264File)) {
            if H264.nalType(n) == H264.nalAud || aus.isEmpty { aus.append([]) }
            if H264.nalType(n) != H264.nalAud { aus[aus.count - 1].append(n) }
        }
        return aus.filter { !$0.isEmpty }.map { (H264.toAnnexB($0), H264.containsIdr($0)) }
    }

    static func videoConfig() -> VideoConfig {
        let nals = H264.splitAnnexB(bytes(h264File))
        let sps = nals.first { H264.nalType($0) == H264.nalSps }!
        let pps = nals.first { H264.nalType($0) == H264.nalPps }!
        let r = H264.parseSpsResolution(sps)
        return VideoConfig(width: r.width, height: r.height, fps: fps, sps: sps, pps: pps)
    }

    /// Tramas AAC crudas (sin ADTS).
    static func audioFrames() -> [[UInt8]] {
        let d = bytes(aacFile)
        var out: [[UInt8]] = []
        var i = 0
        while i + 7 <= d.count {
            let len = (Int(d[i + 3] & 3) << 11) | (Int(d[i + 4]) << 3) | (Int(d[i + 5] & 0xE0) >> 5)
            let hdr = (d[i + 1] & 1) == 0 ? 9 : 7
            if len <= hdr || i + len > d.count { break }
            out.append(Array(d[(i + hdr)..<(i + len)]))
            i += len
        }
        return out
    }

    static func audioConfig() -> AudioConfig {
        AudioConfig(sampleRate: 48000, channels: 2, audioSpecificConfig: Aac.audioSpecificConfig(sampleRate: 48000, channels: 2))
    }

    /// Entrega todas las tramas al hub en tiempo real (como haría el codificador), con marcas de
    /// tiempo en el reloj monotónico común.
    static func feedRealtime(_ hub: StreamHub, withAudio: Bool = true) {
        let video = videoAccessUnits()
        let audio = withAudio ? audioFrames() : []
        hub.onVideoConfig(videoConfig())
        if withAudio { hub.onAudioConfig(audioConfig()) }
        let t0 = MonoClock.nowUs() + 50_000
        var events: [EncodedFrame] = []
        for (i, (d, k)) in video.enumerated() {
            events.append(EncodedFrame(kind: .video, data: d, ptsUs: t0 + Int64(i) * 1_000_000 / Int64(fps), isKeyFrame: k))
        }
        for (i, d) in audio.enumerated() {
            events.append(EncodedFrame(kind: .audio, data: d, ptsUs: t0 + Int64(i) * 1024 * 1_000_000 / 48000, isKeyFrame: true))
        }
        events.sort { $0.ptsUs < $1.ptsUs }
        for e in events {
            let wait = e.ptsUs - MonoClock.nowUs()
            if wait > 0 { usleep(UInt32(wait)) }
            hub.onFrame(e)
        }
    }

    struct Probe {
        let streams: [[String: String]]
        let videoFrames: Int
        let audioFrames: Int
    }

    static func probe(_ f: URL) throws -> Probe {
        let s = try run(["ffprobe", "-v", "error", "-show_entries",
                         "stream=index,codec_type,codec_name,width,height,sample_rate,channels,start_time,profile", "-of", "compact", f.path])
        // ffprobe repite las pistas de un programa MPEG-TS en la sección «program»: se cuentan una vez por índice.
        var seen = Set<String>()
        let streams: [[String: String]] = s.split(separator: "\n").filter { $0.hasPrefix("stream|") }.map { l in
            var d: [String: String] = [:]
            for kv in l.dropFirst("stream|".count).split(separator: "|") {
                let parts = kv.split(separator: "=", maxSplits: 1).map(String.init)
                d[parts[0]] = parts.count > 1 ? parts[1] : ""
            }
            return d
        }.filter { seen.insert($0["index"] ?? UUID().uuidString).inserted }
        func count(_ sel: String) throws -> Int {
            let o = try run(["ffprobe", "-v", "error", "-select_streams", sel, "-count_packets", "-show_entries",
                             "stream=nb_read_packets", "-of", "csv=p=0", f.path])
            return Int(o.split(separator: "\n").first?.trimmingCharacters(in: .whitespaces) ?? "") ?? 0
        }
        let v = streams.contains { $0["codec_type"] == "video" } ? try count("v:0") : 0
        let a = streams.contains { $0["codec_type"] == "audio" } ? try count("a:0") : 0
        return Probe(streams: streams, videoFrames: v, audioFrames: a)
    }

    /// Decodifica el archivo completo y devuelve los errores del decodificador (vacío = sin errores).
    static func decodeErrors(_ f: URL) -> String {
        (try? run(["ffmpeg", "-v", "error", "-i", f.path, "-f", "null", "-"]))?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? "ffmpeg falló al decodificar"
    }

    static func freeTcpPort() -> Int {
        let l = try! TcpListener(bindHost: "127.0.0.1", port: 0)
        defer { l.close() }
        return l.localPort
    }

    /// Puerto par con los tres siguientes libres (RTP/RTCP de vídeo y audio).
    static func freeEvenUdpPort() -> Int {
        while true {
            let p = 20000 + Int.random(in: 0..<10000) * 2
            var socks: [UdpSocket] = []
            for k in 0..<4 { if let s = try? UdpSocket(bindHost: "127.0.0.1", port: p + k) { socks.append(s) } }
            socks.forEach { $0.close() }
            if socks.count == 4 { return p }
        }
    }

    static func freeUdpPort() -> Int {
        let s = try! UdpSocket(bindHost: "127.0.0.1", port: 0)
        defer { s.close() }
        return s.localPort
    }
}

#if canImport(Glibc)
import Glibc
let SOCK_STREAM_VALUE = Int32(SOCK_STREAM.rawValue)
#else
import Darwin
let SOCK_STREAM_VALUE = SOCK_STREAM
#endif

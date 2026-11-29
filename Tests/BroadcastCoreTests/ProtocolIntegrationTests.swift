import XCTest
@testable import BroadcastCore

/// Pruebas de extremo a extremo: el núcleo transmite y FFmpeg recibe por la red local (127.0.0.1).
/// Se verifica: códecs, resolución, número de tramas recibidas, decodificación sin errores y
/// desfase de inicio entre audio y vídeo.
final class ProtocolIntegrationTests: XCTestCase {
    private var totalVideo: Int { TestMedia.fps * TestMedia.seconds }

    private func report(_ name: String, _ p: TestMedia.Probe, _ errors: String) {
        print("[\(name)] streams=\(p.streams)")
        print("[\(name)] vídeo=\(p.videoFrames) paquetes, audio=\(p.audioFrames) paquetes, errores de decodificación='\(errors.prefix(300))'")
    }

    private func startDiff(_ p: TestMedia.Probe) -> Double {
        let v = Double(p.streams.first { $0["codec_type"] == "video" }?["start_time"] ?? "") ?? 99
        let a = Double(p.streams.first { $0["codec_type"] == "audio" }?["start_time"] ?? "") ?? -99
        return abs(v - a)
    }

    private func assertGoodAV(_ p: TestMedia.Probe, minVideo: Int, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(p.streams.contains { $0["codec_name"] == "h264" && $0["width"] == "1280" && $0["height"] == "720" }, file: file, line: line)
        XCTAssertTrue(p.streams.contains { $0["codec_name"] == "aac" && $0["sample_rate"] == "48000" && $0["channels"] == "2" }, file: file, line: line)
        XCTAssertGreaterThanOrEqual(p.videoFrames, minVideo, file: file, line: line)
    }

    final class NullListener: SinkListener {
        var states: [SinkState] = []
        let lock = NSLock()
        func sinkStateChanged(_ sink: OutputSink, state: SinkState, message: String?) {
            lock.lock(); states.append(state); lock.unlock()
            print("[\(sink.name)] estado=\(state.rawValue) \(message ?? "")")
        }
        func requestKeyFrame() {}
    }

    // MARK: - MPEG-TS

    func testMpegTsMuxerProducesValidStream() throws {
        try TestMedia.requireFfmpeg()
        let f = TestMedia.received.appendingPathComponent("muxer.ts")
        var out: [UInt8] = []
        let mux = TsMuxer { out += $0 }
        mux.setVideoConfig(TestMedia.videoConfig()); mux.setAudioConfig(TestMedia.audioConfig())
        let v = TestMedia.videoAccessUnits(), a = TestMedia.audioFrames()
        var ev: [(Int64, Int, [UInt8], Bool)] = []
        for (i, (d, k)) in v.enumerated() { ev.append((Int64(i) * 1_000_000 / Int64(TestMedia.fps), 0, d, k)) }
        for (i, d) in a.enumerated() { ev.append((Int64(i) * 1024 * 1_000_000 / 48000, 1, d, true)) }
        for (pts, kind, d, k) in ev.sorted(by: { $0.0 < $1.0 }) {
            if kind == 0 { mux.writeVideo(d, ptsUs: pts + 10_000_000, keyFrame: k) } else { mux.writeAudio(d, ptsUs: pts + 10_000_000) }
        }
        mux.flush()
        try Data(out).write(to: f)
        XCTAssertEqual(out.count % 188, 0, "el TS debe tener paquetes de 188 bytes")
        let p = try TestMedia.probe(f)
        let errors = TestMedia.decodeErrors(f)
        report("MPEG-TS", p, errors)
        assertGoodAV(p, minVideo: totalVideo)
        XCTAssertEqual(p.videoFrames, totalVideo)
        XCTAssertEqual(p.audioFrames, a.count)
        XCTAssertEqual(p.streams.count, 2)
        XCTAssertEqual(errors, "")
        XCTAssertLessThan(startDiff(p), 0.05, "desfase inicial A/V")
    }

    func testMpegTsChunksAre1316Bytes() throws {
        try TestMedia.requireFfmpeg()
        var sizes: [Int] = []
        let mux = TsMuxer { sizes.append($0.count) }
        mux.setVideoConfig(TestMedia.videoConfig())
        let (au, key) = TestMedia.videoAccessUnits()[0]
        mux.writeVideo(au, ptsUs: 0, keyFrame: key)
        XCTAssertFalse(sizes.isEmpty)
        XCTAssertTrue(sizes.dropLast().allSatisfy { $0 == 1316 }, "bloques: \(sizes)")
        XCTAssertTrue(sizes.allSatisfy { $0 % 188 == 0 })
    }

    // MARK: - RTP + SDP

    func testRtpUdpWithSdpReceivedByFfmpeg() throws {
        try TestMedia.requireFfmpeg()
        let port = TestMedia.freeEvenUdpPort()
        let sink = try RtpUdpOutput(destination: "127.0.0.1", videoPort: port)
        let hub = StreamHub {}
        hub.onVideoConfig(TestMedia.videoConfig()); hub.onAudioConfig(TestMedia.audioConfig())
        try hub.add(sink)
        let sdp = TestMedia.received.appendingPathComponent("rtp.sdp")
        try sink.buildSdp(sourceAddress: "127.0.0.1")!.write(to: sdp, atomically: true, encoding: .utf8)
        print(try String(contentsOf: sdp))
        let rec = TestMedia.received.appendingPathComponent("rtp.mkv")
        try? FileManager.default.removeItem(at: rec)
        let log = TestMedia.received.appendingPathComponent("rtp-ffmpeg.log")
        let ff = try TestMedia.start(["ffmpeg", "-y", "-v", "warning", "-protocol_whitelist", "file,udp,rtp",
                                      "-reorder_queue_size", "0", "-i", sdp.path, "-c", "copy", "-t", "6", rec.path], log: log)
        Thread.sleep(forTimeInterval: 1.5)
        TestMedia.feedRealtime(hub)
        TestMedia.waitExit(ff, timeout: 15)
        hub.removeAll()
        print((try? String(contentsOf: log))?.prefix(2000) ?? "")
        let p = try TestMedia.probe(rec)
        let errors = TestMedia.decodeErrors(rec)
        report("RTP", p, errors)
        assertGoodAV(p, minVideo: 150)
        XCTAssertEqual(errors, "")
        print("[RTP] desfase inicio A/V = \(startDiff(p)) s; estadísticas emisor = \(sink.stats.snapshot())")
    }

    // MARK: - RTSP

    private func rtspTest(_ transport: String) throws {
        try TestMedia.requireFfmpeg()
        let port = TestMedia.freeTcpPort()
        let server = RtspServer(port: port, path: "live", log: { print("[RTSP] \($0)") })
        let hub = StreamHub {}
        try hub.add(server)
        let rec = TestMedia.received.appendingPathComponent("rtsp-\(transport).mkv")
        try? FileManager.default.removeItem(at: rec)
        let done = DispatchSemaphore(value: 0)
        Thread { TestMedia.feedRealtime(hub); done.signal() }.start()
        Thread.sleep(forTimeInterval: 0.5)
        let log = TestMedia.received.appendingPathComponent("rtsp-\(transport)-ffmpeg.log")
        let ff = try TestMedia.start(["ffmpeg", "-y", "-v", "warning", "-rtsp_transport", transport,
                                      "-i", "rtsp://127.0.0.1:\(port)/live", "-c", "copy", "-t", "5", rec.path], log: log)
        TestMedia.waitExit(ff, timeout: 20)
        done.wait()
        let snap = server.stats.snapshot()
        hub.removeAll()
        print((try? String(contentsOf: log))?.prefix(2000) ?? "")
        let p = try TestMedia.probe(rec)
        let errors = TestMedia.decodeErrors(rec)
        report("RTSP/\(transport)", p, errors)
        assertGoodAV(p, minVideo: 120)
        XCTAssertEqual(errors, "")
        print("[RTSP/\(transport)] desfase inicio A/V = \(startDiff(p)) s; estadísticas = \(snap)")
        XCTAssertLessThan(startDiff(p), 0.2, "desfase inicial A/V")
    }

    func testRtspServerOverTcpInterleaved() throws { try rtspTest("tcp") }
    func testRtspServerOverUdp() throws { try rtspTest("udp") }

    func testRtspRejectsWrongPath() throws {
        let port = TestMedia.freeTcpPort()
        let server = RtspServer(port: port, path: "live")
        let hub = StreamHub {}
        try hub.add(server)
        defer { hub.removeAll() }
        let fd = socket(AF_INET, Int32(SOCK_STREAM_VALUE), 0)
        let c = TcpConnection(fd: fd, remote: try IPv4Endpoint(host: "127.0.0.1", port: port))
        let rc = c.remote.withSockaddr { connect(fd, $0, $1) }
        XCTAssertEqual(rc, 0)
        try c.writeAll(Array("DESCRIBE rtsp://127.0.0.1:\(port)/otra RTSP/1.0\r\nCSeq: 2\r\n\r\n".utf8))
        var line: [UInt8] = []
        while let b = c.readByte(isRunning: { true }), b != 0x0A { line.append(b) }
        XCTAssertEqual(String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines), "RTSP/1.0 404 Not Found")
        c.close()
    }

    // MARK: - SRT (libsrt real contra FFmpeg con libsrt)

    private var ffmpegHasSrt: Bool {
        (try? TestMedia.run(["ffmpeg", "-hide_banner", "-protocols"]))?.contains("srt") ?? false
    }

    private func srtTest(name: String, mode: SrtMode, passphrase: String = "", ffmpegUrl: (Int) -> String,
                         ffmpegFirst: Bool) throws {
        try TestMedia.requireFfmpeg()
        try XCTSkipUnless(ffmpegHasSrt, "FFmpeg sin soporte SRT")
        let port = TestMedia.freeUdpPort()
        let rec = TestMedia.received.appendingPathComponent("srt-\(name).ts")
        try? FileManager.default.removeItem(at: rec)
        let log = TestMedia.received.appendingPathComponent("srt-\(name)-ffmpeg.log")
        let ffArgs = ["ffmpeg", "-y", "-v", "warning", "-i", ffmpegUrl(port), "-c", "copy", "-t", "5", rec.path]
        var ff: Process?
        if ffmpegFirst { ff = try TestMedia.start(ffArgs, log: log); Thread.sleep(forTimeInterval: 1.0) }
        let sink = try SrtOutput(mode: mode, host: "127.0.0.1", port: port, latencyMs: 120, passphrase: passphrase,
                                 log: { print("[SRT] \($0)") })
        let hub = StreamHub {}
        let l = NullListener()
        hub.stateListener = { s, st, m in l.sinkStateChanged(s, state: st, message: m) }
        try hub.add(sink)
        if !ffmpegFirst { Thread.sleep(forTimeInterval: 0.5); ff = try TestMedia.start(ffArgs, log: log) }
        // Espera a la conexión antes de alimentar (como haría vMix al aceptar la llamada).
        let deadline = Date().addingTimeInterval(8)
        while sink.state != .live && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        XCTAssertEqual(sink.state, .live, "SRT no llegó a conectar")
        TestMedia.feedRealtime(hub)
        TestMedia.waitExit(ff!, timeout: 15)
        let snap = sink.stats.snapshot()
        hub.removeAll()
        print((try? String(contentsOf: log))?.prefix(2000) ?? "")
        let p = try TestMedia.probe(rec)
        let errors = TestMedia.decodeErrors(rec)
        report("SRT/\(name)", p, errors)
        assertGoodAV(p, minVideo: 120)
        XCTAssertEqual(errors, "")
        XCTAssertEqual(p.streams.count, 2, "el TS recibido debe tener exactamente una pista de vídeo y una de audio")
        print("[SRT/\(name)] desfase inicio A/V = \(startDiff(p)) s; estadísticas = \(snap)")
        XCTAssertLessThan(startDiff(p), 0.2, "desfase inicial A/V")
        XCTAssertGreaterThanOrEqual(snap.rttMs, 0, "libsrt debe informar el RTT")
    }

    /// El iPhone llama (Caller) a un receptor en modo Listener (como vMix en Listener).
    func testSrtCallerToFfmpegListener() throws {
        try srtTest(name: "caller", mode: .caller, ffmpegUrl: { "srt://127.0.0.1:\($0)?mode=listener&latency=120000" }, ffmpegFirst: true)
    }

    /// El iPhone escucha (Listener) y el receptor llama (como vMix en Caller).
    func testSrtListenerWithFfmpegCaller() throws {
        try srtTest(name: "listener", mode: .listener, ffmpegUrl: { "srt://127.0.0.1:\($0)?mode=caller&latency=120000" }, ffmpegFirst: false)
    }

    /// Cifrado AES-128 con contraseña compartida.
    func testSrtCallerWithPassphrase() throws {
        let pass = "claveDePrueba123"
        try srtTest(name: "cifrado", mode: .caller, passphrase: pass,
                    ffmpegUrl: { "srt://127.0.0.1:\($0)?mode=listener&latency=120000&passphrase=\(pass)&pbkeylen=16" }, ffmpegFirst: true)
    }

    /// Reconexión: el receptor aún no existe; la salida reintenta y conecta cuando aparece.
    func testSrtCallerReconnectsWhenReceiverAppearsLater() throws {
        try TestMedia.requireFfmpeg()
        try XCTSkipUnless(ffmpegHasSrt, "FFmpeg sin soporte SRT")
        let port = TestMedia.freeUdpPort()
        let sink = try SrtOutput(mode: .caller, host: "127.0.0.1", port: port, log: { print("[SRT] \($0)") })
        let hub = StreamHub {}
        try hub.add(sink)
        Thread.sleep(forTimeInterval: 4)
        XCTAssertNotEqual(sink.state, .live)
        let rec = TestMedia.received.appendingPathComponent("srt-reconexion.ts")
        try? FileManager.default.removeItem(at: rec)
        let ff = try TestMedia.start(["ffmpeg", "-y", "-v", "warning", "-i", "srt://127.0.0.1:\(port)?mode=listener",
                                      "-c", "copy", "-t", "2", rec.path],
                                     log: TestMedia.received.appendingPathComponent("srt-reconexion-ffmpeg.log"))
        let deadline = Date().addingTimeInterval(10)
        while sink.state != .live && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        XCTAssertEqual(sink.state, .live)
        TestMedia.feedRealtime(hub)
        TestMedia.waitExit(ff, timeout: 10)
        hub.removeAll()
        let p = try TestMedia.probe(rec)
        XCTAssertGreaterThan(p.videoFrames, 30)
    }
}

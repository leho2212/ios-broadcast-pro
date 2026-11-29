import Foundation

/// Servidor RTSP 1.0 (RFC 2326) integrado. El iPhone actúa como servidor y vMix (o FFmpeg/VLC)
/// se conecta a rtsp://IP:puerto/ruta.
///
/// Métodos: OPTIONS, DESCRIBE, SETUP, PLAY, PAUSE, TEARDOWN, GET_PARAMETER, SET_PARAMETER.
/// Transportes: RTP/AVP sobre UDP unicast y RTP/AVP/TCP intercalado.
/// Pistas: trackID=0 (H.264) y trackID=1 (AAC, si hay audio).
///
/// Un único empaquetado RTP alimenta a todos los clientes; a cada cliente se le reescribe el
/// número de secuencia para que empiece en el valor anunciado en RTP-Info, y su vídeo empieza
/// siempre en un fotograma clave.
public final class RtspServer: BaseSink, @unchecked Sendable {
    public let port: Int
    public let path: String
    private let maxClients: Int
    private let sessionTimeoutSec: Int
    private let bindAddress: String?
    private let includeAudio: Bool
    private let log: (String) -> Void

    private var listener_: TcpListener?
    private let lock = NSLock()
    private var sessions: [String: Session] = [:]
    private var connections: [ObjectIdentifier: TcpConnection] = [:]
    private var serverRunning = false

    private let ssrcVideo = UInt32.random(in: 0...UInt32.max)
    private let ssrcAudio = UInt32.random(in: 0...UInt32.max)
    private let video: H264RtpPacketizer
    private var audio: AacRtpPacketizer?
    private let packLock = NSLock()

    private var udpVideo: (rtp: UdpSocket, rtcp: UdpSocket)?
    private var udpAudio: (rtp: UdpSocket, rtcp: UdpSocket)?
    private var lastRtcpNs: UInt64 = 0
    private var lastReapNs: UInt64 = 0

    public init(port: Int = 8554, path: String = "live", maxClients: Int = 4, sessionTimeoutSec: Int = 60,
                bindAddress: String? = nil, includeAudio: Bool = true, log: @escaping (String) -> Void = { _ in }) {
        self.port = port
        self.path = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.maxClients = maxClients
        self.sessionTimeoutSec = sessionTimeoutSec
        self.bindAddress = bindAddress
        self.includeAudio = includeAudio
        self.log = log
        video = H264RtpPacketizer(payloadType: 96, maxPayload: 1200, ssrc: ssrcVideo)
        super.init(name: "RTSP")
    }

    private var running: Bool { lock.lock(); defer { lock.unlock() }; return serverRunning }

    public var playingClients: Int {
        lock.lock(); defer { lock.unlock() }
        return sessions.values.filter { $0.playing }.count
    }

    public override func onStart() throws {
        let l = try TcpListener(bindHost: bindAddress, port: port)
        listener_ = l
        udpVideo = Self.openUdpPair(bindAddress)
        udpAudio = Self.openUdpPair(bindAddress)
        lock.lock(); serverRunning = true; lock.unlock()
        for s in [udpVideo!.rtcp, udpAudio!.rtcp] { startRtcpReceiver(s) }
        let t = Thread { [weak self] in self?.acceptLoop(l) }
        t.name = "rtsp-accept"
        t.start()
        stats.clients = 0
        setState(.waitingForReceiver, "Servidor RTSP en el puerto \(port), ruta /\(path)")
    }

    /// Abre un par de sockets UDP contiguos (RTP par, RTCP impar) cuando es posible.
    private static func openUdpPair(_ bind: String?) -> (rtp: UdpSocket, rtcp: UdpSocket)? {
        for _ in 0..<50 {
            let base = 20000 + Int.random(in: 0..<20000) * 2
            guard let a = try? UdpSocket(bindHost: bind, port: base) else { continue }
            if let b = try? UdpSocket(bindHost: bind, port: base + 1) { return (a, b) }
            a.close()
        }
        if let a = try? UdpSocket(bindHost: bind, port: 0), let b = try? UdpSocket(bindHost: bind, port: 0) { return (a, b) }
        return nil
    }

    public override func onStop() {
        lock.lock()
        serverRunning = false
        let all = Array(sessions.values)
        sessions.removeAll()
        let conns = Array(connections.values)
        connections.removeAll()
        lock.unlock()
        listener_?.close()
        for s in all { s.close() }
        for c in conns { c.close() }
        for p in [udpVideo, udpAudio] { p?.rtp.close(); p?.rtcp.close() }
    }

    public override func onConfigChanged() {
        packLock.lock(); defer { packLock.unlock() }
        if let v = videoConfig { video.setParameterSets(sps: v.sps, pps: v.pps) }
        if let a = audioConfig, audio?.sampleRate != a.sampleRate {
            audio = AacRtpPacketizer(payloadType: 97, sampleRate: a.sampleRate, maxPayload: 1200, ssrc: ssrcAudio)
        }
    }

    public override func describeEndpoint() -> String { "rtsp://<IP>:\(port)/\(path)" }

    // MARK: - Envío

    public override func send(_ frame: EncodedFrame) throws -> Bool {
        lock.lock(); let targets = sessions.values.filter { $0.playing }; lock.unlock()
        packLock.lock()
        switch frame.kind {
        case .video:
            video.packetize(frame.data, ptsUs: frame.ptsUs) { p in for s in targets { s.deliver(track: 0, p) } }
        case .audio:
            if includeAudio, let audio {
                audio.packetize(frame.data, ptsUs: frame.ptsUs) { p in for s in targets { s.deliver(track: 1, p) } }
            }
        }
        packLock.unlock()
        housekeeping()
        return !targets.isEmpty
    }

    public override func onIdle() { housekeeping() }

    private func housekeeping() {
        let now = MonoClock.nowNs()
        if now - lastRtcpNs >= 1_000_000_000 {
            lastRtcpNs = now
            let wall = MonoClock.wallMs(), us = MonoClock.nowUs()
            lock.lock(); let all = sessions.values.filter { $0.playing }; lock.unlock()
            for s in all { s.sendSenderReports(wallMs: wall, nowUs: us) }
        }
        if now - lastReapNs >= 2_000_000_000 {
            lastReapNs = now
            let limit = MonoClock.wallMs() - Int64(sessionTimeoutSec) * 1000
            lock.lock(); let expired = sessions.values.filter { !$0.tcp && $0.lastActivityMs < limit }; lock.unlock()
            for s in expired {
                log("Sesión \(s.id) caducada (sin actividad en \(sessionTimeoutSec) s)")
                removeSession(s)
            }
        }
    }

    private func updateState() {
        let n = playingClients
        stats.clients = n
        if n > 0 { setState(.live, "\(n) cliente(s) RTSP") } else { setState(.waitingForReceiver, "Esperando clientes RTSP") }
    }

    private func removeSession(_ s: Session) {
        lock.lock(); sessions.removeValue(forKey: s.id); lock.unlock()
        s.close()
        updateState()
    }

    // MARK: - RTCP entrante

    private func startRtcpReceiver(_ sock: UdpSocket) {
        let t = Thread { [weak self] in
            while let self, self.running {
                guard let (_, from) = sock.receive(timeoutMs: 250) else { continue }
                // Un informe de receptor (RR) mantiene viva la sesión UDP.
                self.lock.lock()
                for s in self.sessions.values where s.clientHost == from.host { s.lastActivityMs = MonoClock.wallMs() }
                self.lock.unlock()
            }
        }
        t.name = "rtsp-rtcp-rx"
        t.start()
    }

    // MARK: - Conexiones TCP

    private func acceptLoop(_ l: TcpListener) {
        while running {
            guard let c = l.accept(timeoutMs: 250) else { continue }
            lock.lock()
            let tooMany = connections.count >= maxClients * 2
            if !tooMany { connections[ObjectIdentifier(c)] = c }
            lock.unlock()
            if tooMany { c.close(); continue }
            let t = Thread { [weak self] in self?.handleConnection(c) }
            t.name = "rtsp-client-\(c.remote.host)"
            t.start()
        }
    }

    struct Request {
        let method: String
        let uri: String
        let headers: [String: String]
        func header(_ n: String) -> String? { headers[n.lowercased()] }
        var cseq: String { header("cseq") ?? "0" }
    }

    struct Response {
        var code: Int
        var reason: String
        var headers: [(String, String)] = []
        var body: String?
        var after: (() -> Void)?
    }

    private func handleConnection(_ c: TcpConnection) {
        var owned = Set<String>()
        log("Conexión RTSP desde \(c.remote.host)")
        while running {
            guard let req = readRequest(c) else { break }
            lock.lock(); for id in owned { sessions[id]?.lastActivityMs = MonoClock.wallMs() }; lock.unlock()
            let resp = handle(req, c, &owned)
            do { try writeResponse(c, cseq: req.cseq, resp) } catch { break }
            resp.after?()
        }
        lock.lock()
        let mine = owned.compactMap { sessions[$0] }
        connections.removeValue(forKey: ObjectIdentifier(c))
        lock.unlock()
        for s in mine where s.tcp || s.connection === c { removeSession(s) }
        c.close()
        log("Conexión RTSP cerrada: \(c.remote.host)")
    }

    /// Lee una petición RTSP, descartando los datos intercalados ($) que envíe el cliente (RTCP RR).
    private func readRequest(_ c: TcpConnection) -> Request? {
        let isRunning = { [weak self] in self?.running ?? false }
        var lines: [String] = []
        var line: [UInt8] = []
        while true {
            guard let b = c.readByte(isRunning: isRunning) else { return nil }
            if line.isEmpty && lines.isEmpty && b == 0x24 { // '$'
                guard let hdr = c.readBytes(3, isRunning: isRunning) else { return nil }
                let len = (Int(hdr[1]) << 8) | Int(hdr[2])
                guard c.readBytes(len, isRunning: isRunning) != nil else { return nil }
                continue
            }
            if b == 0x0A {
                if line.last == 0x0D { line.removeLast() }
                let s = String(decoding: line, as: UTF8.self)
                line.removeAll()
                if s.isEmpty { if lines.isEmpty { continue } else { break } }
                lines.append(s)
                if lines.count > 100 { return nil }
            } else {
                line.append(b)
                if line.count > 8192 { return nil }
            }
        }
        let parts = lines[0].split(separator: " ").map(String.init)
        guard parts.count >= 3 else { return nil }
        var headers: [String: String] = [:]
        for l in lines.dropFirst() {
            guard let i = l.firstIndex(of: ":") else { continue }
            headers[l[..<i].trimmingCharacters(in: .whitespaces).lowercased()] =
                l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
        }
        if let len = Int(headers["content-length"] ?? ""), len > 0 {
            guard c.readBytes(min(len, 65536), isRunning: isRunning) != nil else { return nil }
        }
        return Request(method: parts[0].uppercased(), uri: parts[1], headers: headers)
    }

    private func writeResponse(_ c: TcpConnection, cseq: String, _ r: Response) throws {
        var s = "RTSP/1.0 \(r.code) \(r.reason)\r\nCSeq: \(cseq)\r\nServer: iOSBroadcastPro/1.0\r\n"
        for (k, v) in r.headers { s += "\(k): \(v)\r\n" }
        let body = r.body.map { Array($0.utf8) }
        if let body { s += "Content-Length: \(body.count)\r\n" }
        s += "\r\n"
        try c.writeAll(Array(s.utf8) + (body ?? []))
    }

    /// Extrae la ruta de un URI rtsp://host:puerto/ruta.
    static func uriPath(_ uri: String) -> String {
        if uri == "*" { return "" }
        var p: Substring
        if let r = uri.range(of: "://") {
            let rest = uri[r.upperBound...]
            p = rest.firstIndex(of: "/").map { rest[rest.index(after: $0)...] } ?? ""
        } else {
            p = Substring(uri)
        }
        if let q = p.firstIndex(of: "?") { p = p[..<q] }
        return p.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private func pathMatches(_ p: String) -> Bool { p == path || p.hasPrefix(path + "/") }

    private func sessionOf(_ req: Request) -> Session? {
        guard let h = req.header("session") else { return nil }
        let id = h.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        lock.lock(); defer { lock.unlock() }
        return sessions[id]
    }

    private func handle(_ req: Request, _ c: TcpConnection, _ owned: inout Set<String>) -> Response {
        let p = Self.uriPath(req.uri)
        if !["OPTIONS", "GET_PARAMETER", "SET_PARAMETER"].contains(req.method) && !pathMatches(p) {
            return Response(code: 404, reason: "Not Found")
        }
        switch req.method {
        case "OPTIONS":
            return Response(code: 200, reason: "OK", headers: [("Public", "OPTIONS, DESCRIBE, SETUP, PLAY, PAUSE, TEARDOWN, GET_PARAMETER, SET_PARAMETER")])
        case "DESCRIBE":
            return describe(c)
        case "SETUP":
            return setup(req, c, &owned, p)
        case "PLAY":
            return play(req)
        case "PAUSE":
            guard let s = sessionOf(req) else { return Response(code: 454, reason: "Session Not Found") }
            s.playing = false
            updateState()
            return Response(code: 200, reason: "OK", headers: [("Session", s.id)])
        case "TEARDOWN":
            if let s = sessionOf(req) { owned.remove(s.id); removeSession(s) }
            return Response(code: 200, reason: "OK")
        case "GET_PARAMETER", "SET_PARAMETER":
            let s = sessionOf(req)
            s?.lastActivityMs = MonoClock.wallMs()
            return Response(code: 200, reason: "OK", headers: s.map { [("Session", $0.id)] } ?? [])
        default:
            return Response(code: 501, reason: "Not Implemented")
        }
    }

    private func describe(_ c: TcpConnection) -> Response {
        // Si el codificador aún arranca, se espera brevemente a tener SPS/PPS.
        let deadline = MonoClock.nowNs() + 5_000_000_000
        while videoConfig == nil && MonoClock.nowNs() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        guard let v = videoConfig else { return Response(code: 503, reason: "Service Unavailable") }
        let a = includeAudio ? audioConfig : nil
        let host = c.local?.host ?? "0.0.0.0"
        let sdp = SdpBuilder.build(sessionName: "iOS Broadcast Pro", originAddress: host, connectionAddress: "0.0.0.0",
                                   video: v, videoMedia: .init(port: 0, payloadType: 96, control: "trackID=0"),
                                   audio: a, audioMedia: a.map { _ in .init(port: 0, payloadType: 97, control: "trackID=1") },
                                   sessionControl: "*")
        return Response(code: 200, reason: "OK",
                        headers: [("Content-Base", "rtsp://\(host):\(port)/\(path)/"), ("Content-Type", "application/sdp")],
                        body: sdp)
    }

    private static func firstMatch(_ pattern: String, in s: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            Range(m.range(at: i), in: s).map { String(s[$0]) } ?? ""
        }
    }

    private func setup(_ req: Request, _ c: TcpConnection, _ owned: inout Set<String>, _ p: String) -> Response {
        let track = Self.firstMatch("trackID=(\\d+)", in: p).flatMap { Int($0[1]) } ?? 0
        if !(0...1).contains(track) || (track == 1 && (audioConfig == nil || !includeAudio)) {
            return Response(code: 404, reason: "Not Found")
        }
        guard let transport = req.header("transport") else { return Response(code: 461, reason: "Unsupported Transport") }
        var session = sessionOf(req)
        if session == nil {
            lock.lock(); let n = sessions.count; lock.unlock()
            if n >= maxClients { return Response(code: 453, reason: "Not Enough Bandwidth") }
            if req.header("session") != nil { return Response(code: 454, reason: "Session Not Found") }
        }
        let tcp = transport.range(of: "RTP/AVP/TCP", options: .caseInsensitive) != nil
        if session == nil {
            let s = Session(server: self, id: newSessionId(), connection: c, tcp: tcp)
            lock.lock(); sessions[s.id] = s; lock.unlock()
            owned.insert(s.id)
            session = s
        }
        let s = session!
        let t = s.tracks[track]
        let ssrc = String(format: "%08X", track == 0 ? ssrcVideo : ssrcAudio)
        let reply: String
        if tcp {
            let ch = Self.firstMatch("interleaved=(\\d+)", in: transport).flatMap { Int($0[1]) } ?? track * 2
            t.rtpChannel = ch; t.rtcpChannel = ch + 1
            reply = "RTP/AVP/TCP;unicast;interleaved=\(ch)-\(ch + 1);ssrc=\(ssrc)"
        } else {
            guard let m = Self.firstMatch("client_port=(\\d+)(?:-(\\d+))?", in: transport), let rtpPort = Int(m[1]),
                  let socks = track == 0 ? udpVideo : udpAudio else {
                return Response(code: 461, reason: "Unsupported Transport")
            }
            t.clientRtpPort = rtpPort
            t.clientRtcpPort = Int(m[2]) ?? rtpPort + 1
            reply = "RTP/AVP;unicast;client_port=\(t.clientRtpPort)-\(t.clientRtcpPort);server_port=\(socks.rtp.localPort)-\(socks.rtcp.localPort);ssrc=\(ssrc)"
        }
        t.configured = true
        return Response(code: 200, reason: "OK", headers: [("Transport", reply), ("Session", "\(s.id);timeout=\(sessionTimeoutSec)")])
    }

    private func play(_ req: Request) -> Response {
        guard let s = sessionOf(req) else { return Response(code: 454, reason: "Session Not Found") }
        let host = s.connection.local?.host ?? "0.0.0.0"
        let info = s.tracks.enumerated().filter { $0.element.configured }.map { i, t in
            "url=rtsp://\(host):\(port)/\(path)/trackID=\(i);seq=\(t.initialSeq)"
        }.joined(separator: ",")
        return Response(code: 200, reason: "OK", headers: [("Session", s.id), ("Range", "npt=0.000-"), ("RTP-Info", info)],
                        after: { [weak self] in
                            s.playing = true
                            self?.updateState()
                            self?.listener?.requestKeyFrame()
                            self?.log("Cliente \(s.clientHost) reproduciendo (\(s.tcp ? "TCP" : "UDP"))")
                        })
    }

    private func newSessionId() -> String {
        lock.lock(); defer { lock.unlock() }
        while true {
            let id = String(format: "%08X", UInt32.random(in: 1...UInt32.max))
            if sessions[id] == nil { return id }
        }
    }

    // MARK: - Sesión

    final class TrackState {
        var configured = false
        var clientRtpPort = 0
        var clientRtcpPort = 0
        var rtpChannel = 0
        var rtcpChannel = 1
        let initialSeq = Int.random(in: 0..<65536)
        var firstSourceSeq = -1
        var started = false
        var packets: Int64 = 0
        var octets: Int64 = 0
    }

    final class Session: @unchecked Sendable {
        unowned let server: RtspServer
        let id: String
        let connection: TcpConnection
        let tcp: Bool
        let clientHost: String
        let tracks = [TrackState(), TrackState()]
        private let lock = NSLock()
        private var _playing = false
        private var _lastActivityMs = MonoClock.wallMs()
        private var closed = false
        // Cola de envío TCP: un cliente lento no bloquea el hilo de la salida.
        private let tcpCond = NSCondition()
        private var tcpQueue: [[UInt8]] = []
        private var tcpWriterStarted = false

        init(server: RtspServer, id: String, connection: TcpConnection, tcp: Bool) {
            self.server = server; self.id = id; self.connection = connection; self.tcp = tcp
            clientHost = connection.remote.host
        }

        var playing: Bool {
            get { lock.lock(); defer { lock.unlock() }; return _playing }
            set { lock.lock(); _playing = newValue; lock.unlock() }
        }
        var lastActivityMs: Int64 {
            get { lock.lock(); defer { lock.unlock() }; return _lastActivityMs }
            set { lock.lock(); _lastActivityMs = newValue; lock.unlock() }
        }

        private func startTcpWriterIfNeeded() {
            tcpCond.lock()
            if tcpWriterStarted { tcpCond.unlock(); return }
            tcpWriterStarted = true
            tcpCond.unlock()
            let t = Thread { [self] in
                while true {
                    tcpCond.lock()
                    while tcpQueue.isEmpty && !closed { tcpCond.wait() }
                    if closed { tcpCond.unlock(); return }
                    let batch = tcpQueue
                    tcpQueue.removeAll()
                    tcpCond.unlock()
                    do { try connection.writeAll(batch.flatMap { $0 }) } catch {
                        close(); connection.close(); return
                    }
                }
            }
            t.name = "rtsp-tcp-\(id)"
            t.start()
        }

        private func enqueueTcp(_ framed: [UInt8]) -> Bool {
            startTcpWriterIfNeeded()
            tcpCond.lock(); defer { tcpCond.unlock() }
            if closed || tcpQueue.count >= 4096 { return false }
            tcpQueue.append(framed)
            tcpCond.signal()
            return true
        }

        private static func interleave(_ ch: Int, _ d: [UInt8]) -> [UInt8] {
            [0x24, UInt8(ch & 0xFF), UInt8((d.count >> 8) & 0xFF), UInt8(d.count & 0xFF)] + d
        }

        /// Entrega un paquete RTP compartido a este cliente (pista 0 = vídeo, 1 = audio).
        func deliver(track: Int, _ p: RtpPacket) {
            let t = tracks[track]
            if !t.configured || closed { return }
            if !t.started {
                if track == 0 && !p.isVideoKeyStart { return }
                if track == 1 && !tracks[0].started && tracks[0].configured { return }
                t.started = true
                t.firstSourceSeq = p.sequence
            }
            var data = p.data
            let seq = (p.sequence - t.firstSourceSeq + t.initialSeq) & 0xFFFF
            data[2] = UInt8(seq >> 8); data[3] = UInt8(seq & 0xFF)
            t.packets += 1; t.octets += Int64(data.count - 12)
            if tcp {
                if !enqueueTcp(Self.interleave(t.rtpChannel, data)) {
                    // Cliente lento: se descarta y se reanuda en el siguiente IDR.
                    server.stats.framesDropped()
                    tracks[0].started = false
                    tracks[1].started = false
                    return
                }
            } else {
                guard let socks = track == 0 ? server.udpVideo : server.udpAudio,
                      let ep = try? IPv4Endpoint(host: clientHost, port: t.clientRtpPort) else { return }
                do { try socks.rtp.send(data, to: ep) } catch { server.stats.sendError(); return }
            }
            server.stats.onPacket(data.count)
        }

        func sendSenderReports(wallMs: Int64, nowUs: Int64) {
            for (i, t) in tracks.enumerated() where t.configured && t.started {
                let clock = i == 0 ? 90_000 : (server.audio?.clockRate ?? 48_000)
                let sr = Rtcp.senderReport(ssrc: i == 0 ? server.ssrcVideo : server.ssrcAudio, wallClockMs: wallMs,
                                           rtpTimestamp: usToRtp(nowUs, clockRate: clock), packets: t.packets, octets: t.octets)
                if tcp {
                    _ = enqueueTcp(Self.interleave(t.rtcpChannel, sr))
                } else if let socks = i == 0 ? server.udpVideo : server.udpAudio,
                          let ep = try? IPv4Endpoint(host: clientHost, port: t.clientRtcpPort) {
                    try? socks.rtcp.send(sr, to: ep)
                }
            }
        }

        func close() {
            tcpCond.lock()
            closed = true
            tcpCond.broadcast()
            tcpCond.unlock()
            playing = false
            if tcp { connection.close() }
        }
    }
}

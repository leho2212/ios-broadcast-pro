import Foundation
import CSRT
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Modo de conexión SRT.
public enum SrtMode: String, CaseIterable, Codable, Sendable {
    /// El iPhone llama al receptor (vMix en modo Listener).
    case caller
    /// El iPhone escucha y el receptor llama (vMix en modo Caller).
    case listener
    /// Ambos extremos se llaman a la vez (útil con NAT/cortafuegos).
    case rendezvous

    public var label: String {
        switch self {
        case .caller: return "Caller"
        case .listener: return "Listener"
        case .rendezvous: return "Rendezvous"
        }
    }
}

/// Salida SRT real (libsrt) con MPEG-TS (H.264 + AAC), el formato que reciben las entradas
/// SRT de vMix y FFmpeg.
///
/// Reconexión automática con espera progresiva; tras reconectar se reinicia el TS y se pide un
/// fotograma clave para que el receptor muestre imagen de inmediato. Recuperación de paquetes:
/// ARQ de SRT con la latencia configurada.
public final class SrtOutput: BaseSink, @unchecked Sendable {
    public let mode: SrtMode
    public let host: String
    public let port: Int
    public let latencyMs: Int
    public let passphrase: String
    public let keyLength: Int
    public let streamId: String
    private let log: (String) -> Void

    private let lock = NSLock()            // protege `sock` y el acceso nativo de envío
    private var sock: SRTSOCKET = SRT_INVALID_SOCK
    private var listenSock: SRTSOCKET = SRT_INVALID_SOCK
    private var connectorRunning = false
    private var connectorDone = DispatchSemaphore(value: 0)
    private var muxer: TsMuxer!

    private static let startup: Void = { _ = srt_startup() }()

    public init(mode: SrtMode, host: String, port: Int, latencyMs: Int = 120, passphrase: String = "",
                keyLength: Int = 16, streamId: String = "", log: @escaping (String) -> Void = { _ in }) throws {
        if !passphrase.isEmpty && !(10...79).contains(passphrase.count) {
            throw SocketError(message: "La contraseña SRT debe tener entre 10 y 79 caracteres")
        }
        guard [16, 24, 32].contains(keyLength) else { throw SocketError(message: "Longitud de clave SRT no válida") }
        self.mode = mode
        self.host = host
        self.port = port
        self.latencyMs = latencyMs
        self.passphrase = passphrase
        self.keyLength = keyLength
        self.streamId = streamId
        self.log = log
        super.init(name: "SRT")
        muxer = TsMuxer { [weak self] chunk in self?.writeChunk(chunk) }
    }

    private var connected: Bool { lock.lock(); defer { lock.unlock() }; return sock != SRT_INVALID_SOCK }
    private var keepRunning: Bool { lock.lock(); defer { lock.unlock() }; return connectorRunning }

    public override func onStart() throws {
        _ = Self.startup
        lock.lock(); connectorRunning = true; lock.unlock()
        connectorDone = DispatchSemaphore(value: 0)
        let t = Thread { [weak self] in self?.connectLoop() }
        t.name = "srt-connect"
        t.start()
    }

    public override func onStop() {
        lock.lock()
        connectorRunning = false
        let s = sock, l = listenSock
        sock = SRT_INVALID_SOCK
        listenSock = SRT_INVALID_SOCK
        lock.unlock()
        if s != SRT_INVALID_SOCK { srt_close(s) }
        if l != SRT_INVALID_SOCK { srt_close(l) }
        _ = connectorDone.wait(timeout: .now() + 3)
    }

    public override func onConfigChanged() {
        lock.lock(); defer { lock.unlock() }
        muxer.setVideoConfig(videoConfig)
        muxer.setAudioConfig(audioConfig)
    }

    // MARK: - Opciones

    private static func lastError() -> String { String(cString: srt_getlasterror_str()) }

    private func setInt(_ s: SRTSOCKET, _ opt: SRT_SOCKOPT, _ value: Int32) {
        var v = value
        _ = srt_setsockflag(s, opt, &v, Int32(MemoryLayout<Int32>.size))
    }

    private func setBool(_ s: SRTSOCKET, _ opt: SRT_SOCKOPT, _ value: Bool) {
        var v: Int32 = value ? 1 : 0   // libsrt acepta int para opciones booleanas
        _ = srt_setsockflag(s, opt, &v, Int32(MemoryLayout<Int32>.size))
    }

    private func setString(_ s: SRTSOCKET, _ opt: SRT_SOCKOPT, _ value: String) -> Bool {
        let bytes = Array(value.utf8)
        return bytes.withUnsafeBytes { srt_setsockflag(s, opt, $0.baseAddress, Int32(bytes.count)) } != SRT_ERROR
    }

    private func configure(_ s: SRTSOCKET) throws {
        setInt(s, SRTO_TRANSTYPE, Int32(truncatingIfNeeded: SRTT_LIVE.rawValue))
        setInt(s, SRTO_LATENCY, Int32(latencyMs))
        setInt(s, SRTO_PAYLOADSIZE, Int32(TsMuxer.packetSize * TsMuxer.packetsPerChunk))
        setInt(s, SRTO_CONNTIMEO, 3000)
        setBool(s, SRTO_SNDSYN, true)
        if !passphrase.isEmpty {
            guard setString(s, SRTO_PASSPHRASE, passphrase) else {
                throw SocketError(message: "libsrt rechazó la contraseña: \(Self.lastError())")
            }
            setInt(s, SRTO_PBKEYLEN, Int32(keyLength))
        }
        if !streamId.isEmpty { _ = setString(s, SRTO_STREAMID, streamId) }
    }

    private func endpoint(_ host: String, _ port: Int) throws -> IPv4Endpoint {
        try IPv4Endpoint(host: host, port: port)
    }

    private func check(_ rc: Int32, _ what: String) throws {
        if rc == SRT_ERROR { throw SocketError(message: "\(what): \(Self.lastError())") }
    }

    // MARK: - Conexión

    /// Espera una llamada entrante en modo Listener, sin bloquear indefinidamente.
    private func acceptOne() throws -> SRTSOCKET? {
        lock.lock(); var ls = listenSock; lock.unlock()
        if ls == SRT_INVALID_SOCK {
            ls = srt_create_socket()
            try configure(ls)
            setBool(ls, SRTO_REUSEADDR, true)
            let ep = try endpoint("0.0.0.0", port)
            try check(ep.withSockaddr { srt_bind(ls, $0, Int32($1)) }, "No se pudo abrir el puerto SRT \(port)")
            try check(srt_listen(ls, 1), "srt_listen")
            lock.lock(); listenSock = ls; lock.unlock()
        }
        let eid = srt_epoll_create()
        defer { srt_epoll_release(eid) }
        var events = Int32(truncatingIfNeeded: SRT_EPOLL_IN.rawValue) | Int32(truncatingIfNeeded: SRT_EPOLL_ERR.rawValue)
        _ = srt_epoll_add_usock(eid, ls, &events)
        var ev = SRT_EPOLL_EVENT()
        while keepRunning {
            let n = srt_epoll_uwait(eid, &ev, 1, 250)
            if n <= 0 { continue }
            var addr = sockaddr_in()
            var len = Int32(MemoryLayout<sockaddr_in>.size)
            let accepted = withUnsafeMutablePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { srt_accept(ls, $0, &len) }
            }
            if accepted == SRT_INVALID_SOCK {
                if !keepRunning { return nil }
                throw SocketError(message: "srt_accept: \(Self.lastError())")
            }
            log("SRT: receptor conectado desde \(IPv4Endpoint(addr))")
            return accepted
        }
        return nil
    }

    private func connectCaller(rendezvous: Bool) throws -> SRTSOCKET {
        let s = srt_create_socket()
        do {
            try configure(s)
            let remote = try endpoint(host, port)
            if rendezvous {
                setBool(s, SRTO_RENDEZVOUS, true)
                let local = try endpoint("0.0.0.0", port)
                try check(local.withSockaddr { srt_bind(s, $0, Int32($1)) }, "srt_bind")
            }
            try check(remote.withSockaddr { srt_connect(s, $0, Int32($1)) }, "No hay respuesta en srt://\(host):\(port)")
            return s
        } catch {
            srt_close(s)
            throw error
        }
    }

    private func connectLoop() {
        defer { connectorDone.signal() }
        var backoffMs = 500
        var lastStatsNs: UInt64 = 0
        while keepRunning {
            lock.lock(); let current = sock; lock.unlock()
            if current != SRT_INVALID_SOCK {
                let now = MonoClock.nowNs()
                if now - lastStatsNs > 1_000_000_000 {
                    lastStatsNs = now
                    var st = SRT_TRACEBSTATS()
                    lock.lock()
                    let ok = sock == current && srt_bstats(current, &st, 0) == 0
                    lock.unlock()
                    if ok {
                        stats.setSrtStats(lost: Int64(st.pktSndLossTotal), retransmitted: Int64(st.pktRetransTotal),
                                          rttMs: st.msRTT, bandwidthMbps: st.mbpsBandwidth)
                    }
                }
                Thread.sleep(forTimeInterval: 0.2)
                continue
            }
            switch mode {
            case .listener: setState(.waitingForReceiver, "Escuchando en srt://0.0.0.0:\(port)")
            case .caller: setState(stats.reconnects == 0 ? .connecting : .reconnecting, "Llamando a srt://\(host):\(port)")
            case .rendezvous: setState(stats.reconnects == 0 ? .connecting : .reconnecting, "Rendezvous con \(host):\(port)")
            }
            do {
                let s: SRTSOCKET?
                switch mode {
                case .caller: s = try connectCaller(rendezvous: false)
                case .rendezvous: s = try connectCaller(rendezvous: true)
                case .listener: s = try acceptOne()
                }
                guard let s else { break }
                lock.lock()
                if !connectorRunning { lock.unlock(); srt_close(s); break }
                muxer.reset()
                sock = s
                lock.unlock()
                backoffMs = 500
                log("SRT conectado (\(mode.label)) \(host):\(port), latencia \(latencyMs) ms" +
                    (passphrase.isEmpty ? "" : ", cifrado AES-\(keyLength * 8)"))
                resyncOnKeyFrame()
                setState(.live, "SRT \(mode.label) conectado")
            } catch {
                if !keepRunning { break }
                log("SRT: no se pudo conectar (\(error)); reintento en \(backoffMs) ms")
                setState(.reconnecting, "SRT: \(error). Reintentando…")
                Thread.sleep(forTimeInterval: Double(backoffMs) / 1000)
                backoffMs = min(backoffMs * 2, 5000)
            }
        }
    }

    /// Se llama con `lock` tomado (desde `send`, a través del multiplexor).
    private func writeChunk(_ chunk: [UInt8]) {
        let s = sock
        if s == SRT_INVALID_SOCK { return }
        let n = chunk.withUnsafeBytes { srt_send(s, $0.baseAddress!.assumingMemoryBound(to: CChar.self), Int32(chunk.count)) }
        if n == SRT_ERROR {
            guard connectorRunning else { return }
            log("SRT: conexión perdida (\(Self.lastError()))")
            sock = SRT_INVALID_SOCK
            srt_close(s)
            stats.reconnected()
            DispatchQueue.global().async { [weak self] in
                self?.setState(.reconnecting, "Conexión SRT perdida. Reconectando…")
            }
        } else {
            stats.onPacket(chunk.count)
        }
    }

    public override func send(_ frame: EncodedFrame) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        if sock == SRT_INVALID_SOCK { stats.framesDropped(); return false }
        switch frame.kind {
        case .video: muxer.writeVideo(frame.data, ptsUs: frame.ptsUs, keyFrame: frame.isKeyFrame)
        case .audio: muxer.writeAudio(frame.data, ptsUs: frame.ptsUs)
        }
        return sock != SRT_INVALID_SOCK
    }

    public override func describeEndpoint() -> String {
        let base: String
        switch mode {
        case .caller: base = "srt://\(host):\(port) (Caller → vMix en Listener)"
        case .listener: base = "srt://<IP del iPhone>:\(port) (Listener ← vMix en Caller)"
        case .rendezvous: base = "srt://\(host):\(port) (Rendezvous)"
        }
        return base + ", latencia \(latencyMs) ms"
    }
}

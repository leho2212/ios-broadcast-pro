import Foundation
#if canImport(Darwin)
import Darwin
private let sockStream = SOCK_STREAM
private let sockDgram = SOCK_DGRAM
#elseif canImport(Glibc)
import Glibc
private let sockStream = Int32(SOCK_STREAM.rawValue)
private let sockDgram = Int32(SOCK_DGRAM.rawValue)
#endif

/// Error de socket con el texto del sistema.
public struct SocketError: Error, CustomStringConvertible {
    public let message: String
    public init(_ what: String, errno code: Int32 = errno) {
        message = "\(what): \(String(cString: strerror(code)))"
    }
    public init(message: String) { self.message = message }
    public var description: String { message }
}

/// Dirección IPv4 + puerto.
public struct IPv4Endpoint: Equatable, Sendable, CustomStringConvertible {
    public var addr: sockaddr_in

    public init(_ a: sockaddr_in) { addr = a }

    /// Resuelve un nombre o una IP a IPv4.
    public init(host: String, port: Int) throws {
        var a = sockaddr_in()
        #if canImport(Darwin)
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = in_port_t(UInt16(port).bigEndian)
        if host.isEmpty || host == "0.0.0.0" {
            a.sin_addr.s_addr = 0 // INADDR_ANY
        } else if inet_pton(AF_INET, host, &a.sin_addr) != 1 {
            var hints = addrinfo()
            hints.ai_family = AF_INET
            hints.ai_socktype = sockDgram
            var res: UnsafeMutablePointer<addrinfo>?
            let rc = getaddrinfo(host, nil, &hints, &res)
            guard rc == 0, let r = res, let sa = r.pointee.ai_addr else {
                throw SocketError(message: "No se pudo resolver \(host)")
            }
            defer { freeaddrinfo(res) }
            sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { a.sin_addr = $0.pointee.sin_addr }
        }
        addr = a
    }

    public var port: Int { Int(UInt16(bigEndian: addr.sin_port)) }

    public var host: String {
        var a = addr.sin_addr
        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        inet_ntop(AF_INET, &a, &buf, socklen_t(buf.count))
        return String(cString: buf)
    }

    public var isMulticast: Bool { (UInt32(bigEndian: addr.sin_addr.s_addr) >> 28) == 0xE }

    public func withPort(_ p: Int) -> IPv4Endpoint {
        var a = addr
        a.sin_port = in_port_t(UInt16(p).bigEndian)
        return IPv4Endpoint(a)
    }

    public var description: String { "\(host):\(port)" }

    public static func == (l: IPv4Endpoint, r: IPv4Endpoint) -> Bool {
        l.addr.sin_addr.s_addr == r.addr.sin_addr.s_addr && l.addr.sin_port == r.addr.sin_port
    }

    func withSockaddr<T>(_ f: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
        var a = addr
        return withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { f($0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
    }
}

private func setOpt(_ fd: Int32, _ level: Int32, _ name: Int32, _ value: Int32) {
    var v = value
    _ = setsockopt(fd, level, name, &v, socklen_t(MemoryLayout<Int32>.size))
}

private func noSigPipe(_ fd: Int32) {
    #if canImport(Darwin)
    setOpt(fd, SOL_SOCKET, SO_NOSIGPIPE, 1)
    #endif
}

@discardableResult func posixClose(_ fd: Int32) -> Int32 {
    #if canImport(Darwin)
    return Darwin.close(fd)
    #else
    return Glibc.close(fd)
    #endif
}

#if canImport(Darwin)
private let sendFlags: Int32 = 0
#else
private let sendFlags: Int32 = Int32(MSG_NOSIGNAL)
#endif

/// Espera a que el descriptor sea legible. Devuelve false si vence el plazo.
func waitReadable(_ fd: Int32, timeoutMs: Int32) -> Bool {
    var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
    return poll(&p, 1, timeoutMs) > 0
}

private func localEndpoint(_ fd: Int32) -> IPv4Endpoint? {
    var a = sockaddr_in()
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    let rc = withUnsafeMutablePointer(to: &a) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
    }
    return rc == 0 ? IPv4Endpoint(a) : nil
}

/// Socket UDP IPv4.
public final class UdpSocket: @unchecked Sendable {
    public let fd: Int32
    private let closeLock = NSLock()
    private var closed = false

    public init(bindHost: String? = nil, port: Int = 0) throws {
        fd = socket(AF_INET, sockDgram, 0)
        if fd < 0 { throw SocketError("socket UDP") }
        noSigPipe(fd)
        setOpt(fd, SOL_SOCKET, SO_SNDBUF, 1 << 20)
        if bindHost != nil || port != 0 {
            let ep = try IPv4Endpoint(host: bindHost ?? "0.0.0.0", port: port)
            let rc = ep.withSockaddr { bind(fd, $0, $1) }
            if rc != 0 { let e = SocketError("bind UDP \(ep)"); posixClose(fd); throw e }
        }
    }

    public var localPort: Int { localEndpoint(fd)?.port ?? 0 }

    public func setMulticastTtl(_ ttl: Int) {
        var v = UInt8(clamping: ttl)
        _ = setsockopt(fd, Int32(IPPROTO_IP), IP_MULTICAST_TTL, &v, socklen_t(1))
    }

    public func send(_ data: [UInt8], to ep: IPv4Endpoint) throws {
        let n = data.withUnsafeBytes { buf in
            ep.withSockaddr { sendto(fd, buf.baseAddress, buf.count, sendFlags, $0, $1) }
        }
        if n < 0 { throw SocketError("sendto \(ep)") }
    }

    /// Recibe un datagrama; nil si vence el plazo.
    public func receive(maxSize: Int = 2048, timeoutMs: Int32) -> (data: [UInt8], from: IPv4Endpoint)? {
        guard waitReadable(fd, timeoutMs: timeoutMs) else { return nil }
        var buf = [UInt8](repeating: 0, count: maxSize)
        var a = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let n = buf.withUnsafeMutableBytes { b in
            withUnsafeMutablePointer(to: &a) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, b.baseAddress, b.count, 0, $0, &len) }
            }
        }
        if n < 0 { return nil }
        return (Array(buf[0..<n]), IPv4Endpoint(a))
    }

    public func close() {
        closeLock.lock(); defer { closeLock.unlock() }
        if closed { return }
        closed = true
        posixClose(fd)
    }

    deinit { close() }
}

/// Conexión TCP.
public final class TcpConnection: @unchecked Sendable {
    public let fd: Int32
    public let remote: IPv4Endpoint
    private let writeLock = NSLock()
    private let closeLock = NSLock()
    private var closed = false
    private var buffer: [UInt8] = []
    private var bufferPos = 0

    init(fd: Int32, remote: IPv4Endpoint) {
        self.fd = fd
        self.remote = remote
        noSigPipe(fd)
        setOpt(fd, Int32(IPPROTO_TCP), TCP_NODELAY, 1)
    }

    public var local: IPv4Endpoint? { localEndpoint(fd) }
    public var isClosed: Bool { closeLock.lock(); defer { closeLock.unlock() }; return closed }

    /// Escribe todo el búfer (bloqueante). Seguro entre hilos.
    public func writeAll(_ data: [UInt8]) throws {
        writeLock.lock(); defer { writeLock.unlock() }
        var off = 0
        while off < data.count {
            let n = data.withUnsafeBytes { send(fd, $0.baseAddress! + off, data.count - off, sendFlags) }
            if n < 0 {
                if errno == EINTR { continue }
                throw SocketError("send TCP")
            }
            if n == 0 { throw SocketError(message: "conexión cerrada") }
            off += n
        }
    }

    /// Lee un byte; nil si la conexión se cerró. `isRunning` permite abortar la espera.
    public func readByte(isRunning: () -> Bool) -> UInt8? {
        if bufferPos < buffer.count { defer { bufferPos += 1 }; return buffer[bufferPos] }
        while isRunning() && !isClosed {
            if !waitReadable(fd, timeoutMs: 250) { continue }
            var tmp = [UInt8](repeating: 0, count: 4096)
            let n = tmp.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
            if n <= 0 {
                if n < 0 && errno == EINTR { continue }
                return nil
            }
            buffer = Array(tmp[0..<n]); bufferPos = 1
            return buffer[0]
        }
        return nil
    }

    public func readBytes(_ count: Int, isRunning: () -> Bool) -> [UInt8]? {
        var out: [UInt8] = []
        out.reserveCapacity(count)
        while out.count < count {
            guard let b = readByte(isRunning: isRunning) else { return nil }
            out.append(b)
        }
        return out
    }

    public func close() {
        closeLock.lock(); defer { closeLock.unlock() }
        if closed { return }
        closed = true
        _ = shutdown(fd, Int32(SHUT_RDWR))
        posixClose(fd)
    }

    deinit { close() }
}

/// Socket TCP en escucha.
public final class TcpListener: @unchecked Sendable {
    public let fd: Int32
    private var closed = false
    private let lock = NSLock()

    public init(bindHost: String? = nil, port: Int, backlog: Int32 = 8) throws {
        fd = socket(AF_INET, sockStream, 0)
        if fd < 0 { throw SocketError("socket TCP") }
        setOpt(fd, SOL_SOCKET, SO_REUSEADDR, 1)
        let ep = try IPv4Endpoint(host: bindHost ?? "0.0.0.0", port: port)
        if ep.withSockaddr({ bind(fd, $0, $1) }) != 0 {
            let e = SocketError("No se pudo abrir el puerto TCP \(port)")
            _ = closeFd(); throw e
        }
        if listen(fd, backlog) != 0 { let e = SocketError("listen"); _ = closeFd(); throw e }
    }

    public var localPort: Int { localEndpoint(fd)?.port ?? 0 }

    /// Acepta una conexión; nil si vence el plazo o el socket se cerró.
    public func accept(timeoutMs: Int32) -> TcpConnection? {
        guard waitReadable(fd, timeoutMs: timeoutMs) else { return nil }
        var a = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let c = withUnsafeMutablePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                #if canImport(Darwin)
                Darwin.accept(fd, $0, &len)
                #else
                Glibc.accept(fd, $0, &len)
                #endif
            }
        }
        if c < 0 { return nil }
        return TcpConnection(fd: c, remote: IPv4Endpoint(a))
    }

    private func closeFd() -> Int32 { posixClose(fd) }

    public func close() {
        lock.lock(); defer { lock.unlock() }
        if closed { return }
        closed = true
        _ = closeFd()
    }

    deinit { close() }
}

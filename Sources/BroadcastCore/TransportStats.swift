import Foundation

/// Contadores de transporte reales de una salida. Seguro entre hilos.
public final class TransportStats: @unchecked Sendable {
    private let lock = NSLock()
    private var _bytesSent: Int64 = 0
    private var _packetsSent: Int64 = 0
    private var _framesSent: Int64 = 0
    private var _framesDropped: Int64 = 0
    private var _sendErrors: Int64 = 0
    private var _reconnects: Int64 = 0
    // Datos que solo algunos protocolos conocen (SRT: pérdidas, retransmisiones, RTT).
    private var _packetsLost: Int64 = -1
    private var _packetsRetransmitted: Int64 = -1
    private var _rttMs: Double = -1
    private var _linkBandwidthMbps: Double = -1
    private var _clients: Int = -1

    private var lastBytes: Int64 = 0
    private var lastTimeNs = MonoClock.nowNs()
    private var lastBitrate: Int64 = 0

    public init() {}

    private func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }

    public func onPacket(_ bytes: Int) { locked { _bytesSent += Int64(bytes); _packetsSent += 1 } }
    public func frameSent() { locked { _framesSent += 1 } }
    public func framesDropped(_ n: Int = 1) { locked { _framesDropped += Int64(n) } }
    public func sendError() { locked { _sendErrors += 1 } }
    public func reconnected() { locked { _reconnects += 1 } }

    public var reconnects: Int64 { locked { _reconnects } }
    public var bytesSent: Int64 { locked { _bytesSent } }
    public var framesDroppedCount: Int64 { locked { _framesDropped } }

    public var clients: Int {
        get { locked { _clients } }
        set { locked { _clients = newValue } }
    }

    public func setSrtStats(lost: Int64, retransmitted: Int64, rttMs: Double, bandwidthMbps: Double) {
        locked {
            _packetsLost = lost; _packetsRetransmitted = retransmitted
            _rttMs = rttMs; _linkBandwidthMbps = bandwidthMbps
        }
    }

    public struct Snapshot: Sendable, CustomStringConvertible {
        public let bitrateBps: Int64
        public let bytesSent: Int64
        public let packetsSent: Int64
        public let framesSent: Int64
        public let framesDropped: Int64
        public let sendErrors: Int64
        public let reconnects: Int64
        public let packetsLost: Int64
        public let packetsRetransmitted: Int64
        public let rttMs: Double
        public let linkBandwidthMbps: Double
        public let clients: Int

        public var description: String {
            "Snapshot(bitrate=\(bitrateBps) bps, bytes=\(bytesSent), paquetes=\(packetsSent), tramas=\(framesSent), " +
            "descartadas=\(framesDropped), errores=\(sendErrors), reconexiones=\(reconnects), perdidos=\(packetsLost), " +
            "retransmitidos=\(packetsRetransmitted), rtt=\(rttMs) ms, clientes=\(clients))"
        }
    }

    /// Instantánea; la tasa de bits se mide entre dos instantáneas separadas al menos 0,5 s.
    public func snapshot() -> Snapshot {
        locked {
            let now = MonoClock.nowNs()
            let dt = Double(now - lastTimeNs) / 1e9
            if dt >= 0.5 {
                lastBitrate = Int64(Double(_bytesSent - lastBytes) * 8 / dt)
                lastBytes = _bytesSent
                lastTimeNs = now
            }
            return Snapshot(bitrateBps: lastBitrate, bytesSent: _bytesSent, packetsSent: _packetsSent,
                            framesSent: _framesSent, framesDropped: _framesDropped, sendErrors: _sendErrors,
                            reconnects: _reconnects, packetsLost: _packetsLost,
                            packetsRetransmitted: _packetsRetransmitted, rttMs: _rttMs,
                            linkBandwidthMbps: _linkBandwidthMbps, clients: _clients)
        }
    }
}

import Foundation

/// Salida RTP/UDP directa (RFC 3550 + RFC 6184 + RFC 3640). No es RTSP ni MPEG-TS: se envían
/// flujos RTP elementales y el receptor necesita el archivo SDP generado.
///
/// Puertos (convención RFC 3550): vídeo RTP = `videoPort`, RTCP = videoPort+1;
/// audio RTP = videoPort+2, RTCP = videoPort+3.
public final class RtpUdpOutput: BaseSink, @unchecked Sendable {
    public let destination: String
    public let videoPort: Int
    public let videoPayloadType: Int
    public let audioPayloadType: Int
    public let includeAudio: Bool
    private let mtuPayload: Int
    private let ttl: Int
    public var audioPort: Int { videoPort + 2 }

    private var socket: UdpSocket?
    private var dest: IPv4Endpoint?
    private let video: H264RtpPacketizer
    private var audio: AacRtpPacketizer?
    private let packLock = NSLock()
    private var lastRtcpNs: UInt64 = 0

    public init(destination: String, videoPort: Int, videoPayloadType: Int = 96, audioPayloadType: Int = 97,
                mtuPayload: Int = 1200, ttl: Int = 16, includeAudio: Bool = true) throws {
        guard (1024...65532).contains(videoPort), videoPort % 2 == 0 else {
            throw SocketError(message: "El puerto RTP de vídeo debe ser par y estar entre 1024 y 65532")
        }
        self.destination = destination
        self.videoPort = videoPort
        self.videoPayloadType = videoPayloadType
        self.audioPayloadType = audioPayloadType
        self.mtuPayload = mtuPayload
        self.ttl = ttl
        self.includeAudio = includeAudio
        video = H264RtpPacketizer(payloadType: videoPayloadType, maxPayload: mtuPayload)
        super.init(name: "RTP")
    }

    public override func onStart() throws {
        let d = try IPv4Endpoint(host: destination, port: videoPort)
        let s = try UdpSocket()
        if d.isMulticast { s.setMulticastTtl(ttl) }
        dest = d
        socket = s
        setState(.live, "RTP → \(destination):\(videoPort)")
    }

    public override func onStop() { socket?.close(); socket = nil }

    public override func onConfigChanged() {
        packLock.lock(); defer { packLock.unlock() }
        if let v = videoConfig { video.setParameterSets(sps: v.sps, pps: v.pps) }
        if let a = audioConfig, audio?.sampleRate != a.sampleRate {
            audio = AacRtpPacketizer(payloadType: audioPayloadType, sampleRate: a.sampleRate, maxPayload: mtuPayload)
        }
    }

    /// SDP que el receptor (vMix, FFmpeg, VLC) debe abrir.
    public func buildSdp(sourceAddress: String) -> String? {
        guard let v = videoConfig else { return nil }
        let a = includeAudio ? audioConfig : nil
        return SdpBuilder.build(sessionName: "iOS Broadcast Pro RTP", originAddress: sourceAddress,
                                connectionAddress: destination, video: v,
                                videoMedia: .init(port: videoPort, payloadType: videoPayloadType),
                                audio: a, audioMedia: a.map { _ in .init(port: audioPort, payloadType: audioPayloadType) })
    }

    public override func send(_ frame: EncodedFrame) throws -> Bool {
        guard let socket, let dest else { return false }
        var firstError: Error?
        packLock.lock()
        switch frame.kind {
        case .video:
            video.packetize(frame.data, ptsUs: frame.ptsUs) { p in
                do { try socket.send(p.data, to: dest); stats.onPacket(p.data.count) } catch { firstError = firstError ?? error }
            }
        case .audio:
            if includeAudio, let audio {
                let ap = dest.withPort(audioPort)
                audio.packetize(frame.data, ptsUs: frame.ptsUs) { p in
                    do { try socket.send(p.data, to: ap); stats.onPacket(p.data.count) } catch { firstError = firstError ?? error }
                }
            }
        }
        packLock.unlock()
        maybeSendRtcp()
        if let firstError { throw firstError }
        if state != .live { setState(.live, nil) }
        return true
    }

    public override func onIdle() { maybeSendRtcp() }

    private func maybeSendRtcp() {
        let now = MonoClock.nowNs()
        guard now - lastRtcpNs >= 1_000_000_000, let socket, let dest else { return }
        lastRtcpNs = now
        let wall = MonoClock.wallMs()
        let nowUs = MonoClock.nowUs()
        packLock.lock(); defer { packLock.unlock() }
        let vh = video.header
        if vh.packetCount > 0 {
            let sr = Rtcp.senderReport(ssrc: vh.ssrc, wallClockMs: wall, rtpTimestamp: usToRtp(nowUs, clockRate: 90_000),
                                       packets: vh.packetCount, octets: vh.octetCount)
            try? socket.send(sr, to: dest.withPort(videoPort + 1))
        }
        if let a = audio, a.header.packetCount > 0 {
            let sr = Rtcp.senderReport(ssrc: a.header.ssrc, wallClockMs: wall, rtpTimestamp: usToRtp(nowUs, clockRate: a.clockRate),
                                       packets: a.header.packetCount, octets: a.header.octetCount)
            try? socket.send(sr, to: dest.withPort(audioPort + 1))
        }
    }

    public override func onSendError(_ error: Error) {
        // UDP no tiene conexión: un error puntual (p. ej. red cambiando) no detiene la salida.
        setState(.reconnecting, "RTP: \(error)")
    }

    public override func describeEndpoint() -> String {
        "rtp://\(destination):\(videoPort) (vídeo PT \(videoPayloadType))" +
            (includeAudio ? " + audio :\(audioPort) (PT \(audioPayloadType))" : "")
    }
}

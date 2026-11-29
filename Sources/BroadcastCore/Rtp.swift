import Foundation

/// Paquete RTP ya serializado (cabecera de 12 bytes + carga útil).
public struct RtpPacket: Sendable {
    public let data: [UInt8]
    public let timestamp: UInt32
    public let isVideoKeyStart: Bool
    public var sequence: Int { (Int(data[2]) << 8) | Int(data[3]) }
}

/// Escritor de cabeceras RTP (RFC 3550) con número de secuencia propio.
public final class RtpHeaderWriter {
    public static let headerSize = 12
    public let payloadType: Int
    public let ssrc: UInt32
    public private(set) var sequence: Int
    public private(set) var packetCount: Int64 = 0
    public private(set) var octetCount: Int64 = 0

    public init(payloadType: Int, ssrc: UInt32 = UInt32.random(in: 0...UInt32.max),
                initialSeq: Int = Int.random(in: 0..<65536)) {
        self.payloadType = payloadType
        self.ssrc = ssrc
        self.sequence = initialSeq & 0xFFFF
    }

    public func write(_ buf: inout [UInt8], marker: Bool, timestamp: UInt32, payloadLength: Int) {
        buf[0] = 0x80
        buf[1] = UInt8((marker ? 0x80 : 0) | (payloadType & 0x7F))
        buf[2] = UInt8((sequence >> 8) & 0xFF)
        buf[3] = UInt8(sequence & 0xFF)
        putBE32(&buf, 4, timestamp)
        putBE32(&buf, 8, ssrc)
        sequence = (sequence + 1) & 0xFFFF
        packetCount += 1
        octetCount += Int64(payloadLength)
    }
}

@inline(__always) func putBE32(_ b: inout [UInt8], _ o: Int, _ v: UInt32) {
    b[o] = UInt8(v >> 24); b[o + 1] = UInt8((v >> 16) & 0xFF)
    b[o + 2] = UInt8((v >> 8) & 0xFF); b[o + 3] = UInt8(v & 0xFF)
}

/// Convierte microsegundos a unidades de reloj RTP (módulo 2^32).
public func usToRtp(_ us: Int64, clockRate: Int) -> UInt32 {
    let v = (us.multipliedReportingOverflow(by: Int64(clockRate)).overflow
             ? (us / 1_000_000) * Int64(clockRate) + (us % 1_000_000) * Int64(clockRate) / 1_000_000
             : us * Int64(clockRate) / 1_000_000)
    return UInt32(truncatingIfNeeded: v)
}

/// Informe de emisor RTCP (SR, RFC 3550 §6.4.1) + SDES CNAME. Permite al receptor sincronizar
/// audio y vídeo, que viajan en flujos RTP separados.
public enum Rtcp {
    private static let ntpEpochOffset: Int64 = 2_208_988_800

    public static func senderReport(ssrc: UInt32, wallClockMs: Int64, rtpTimestamp: UInt32,
                                    packets: Int64, octets: Int64, cname: String = "iosbroadcastpro") -> [UInt8] {
        let cnameBytes = Array(cname.utf8)
        let sdesItems = 4 + 2 + cnameBytes.count + 1
        let sdesLen = 4 + ((sdesItems + 3) / 4) * 4
        var out = [UInt8](repeating: 0, count: 28 + sdesLen)
        out[0] = 0x80; out[1] = 200; out[2] = 0; out[3] = 6
        putBE32(&out, 4, ssrc)
        let seconds = wallClockMs / 1000 + ntpEpochOffset
        let fraction = ((wallClockMs % 1000) * 0x1_0000_0000) / 1000
        putBE32(&out, 8, UInt32(truncatingIfNeeded: seconds))
        putBE32(&out, 12, UInt32(truncatingIfNeeded: fraction))
        putBE32(&out, 16, rtpTimestamp)
        putBE32(&out, 20, UInt32(truncatingIfNeeded: packets))
        putBE32(&out, 24, UInt32(truncatingIfNeeded: octets))
        let o = 28
        out[o] = 0x81; out[o + 1] = 202
        let words = sdesLen / 4 - 1
        out[o + 2] = UInt8((words >> 8) & 0xFF); out[o + 3] = UInt8(words & 0xFF)
        putBE32(&out, o + 4, ssrc)
        out[o + 8] = 1
        out[o + 9] = UInt8(cnameBytes.count)
        out.replaceSubrange((o + 10)..<(o + 10 + cnameBytes.count), with: cnameBytes)
        return out
    }
}

/// Empaquetador RTP de H.264 según RFC 6184, packetization-mode=1 (NAL única o FU-A).
/// El bit marcador va en el último paquete de cada unidad de acceso. Antes de cada IDR se
/// reenvían SPS y PPS dentro de banda para que un receptor que se une tarde pueda decodificar.
public final class H264RtpPacketizer {
    public let header: RtpHeaderWriter
    public let clockRate = 90_000
    private let maxPayload: Int
    private var sps: [UInt8]?
    private var pps: [UInt8]?

    public init(payloadType: Int = 96, maxPayload: Int = 1200, ssrc: UInt32? = nil) {
        header = ssrc.map { RtpHeaderWriter(payloadType: payloadType, ssrc: $0) } ?? RtpHeaderWriter(payloadType: payloadType)
        self.maxPayload = maxPayload
    }

    public func setParameterSets(sps: [UInt8], pps: [UInt8]) { self.sps = sps; self.pps = pps }

    public func packetize(_ accessUnit: [UInt8], ptsUs: Int64, sink: (RtpPacket) -> Void) {
        var nals = H264.splitAnnexB(accessUnit).filter { H264.nalType($0) != H264.nalAud }
        if nals.isEmpty { return }
        let isIdr = H264.containsIdr(nals)
        if isIdr && !nals.contains(where: { H264.nalType($0) == H264.nalSps }), let s = sps, let p = pps {
            nals.insert(p, at: 0); nals.insert(s, at: 0)
        }
        let ts = usToRtp(ptsUs, clockRate: clockRate)
        var first = true
        let hs = RtpHeaderWriter.headerSize
        for (i, nal) in nals.enumerated() {
            let lastNal = i == nals.count - 1
            if nal.count <= maxPayload {
                var buf = [UInt8](repeating: 0, count: hs + nal.count)
                header.write(&buf, marker: lastNal, timestamp: ts, payloadLength: nal.count)
                buf.replaceSubrange(hs..<buf.count, with: nal)
                sink(RtpPacket(data: buf, timestamp: ts, isVideoKeyStart: isIdr && first)); first = false
            } else {
                let nalHeader = Int(nal[0])
                let fuIndicator = UInt8((nalHeader & 0xE0) | 28)
                let type = nalHeader & 0x1F
                var offset = 1
                let chunk = maxPayload - 2
                while offset < nal.count {
                    let len = min(chunk, nal.count - offset)
                    let start = offset == 1
                    let end = offset + len >= nal.count
                    var buf = [UInt8](repeating: 0, count: hs + 2 + len)
                    header.write(&buf, marker: lastNal && end, timestamp: ts, payloadLength: len + 2)
                    buf[hs] = fuIndicator
                    buf[hs + 1] = UInt8((start ? 0x80 : 0) | (end ? 0x40 : 0) | type)
                    buf.replaceSubrange((hs + 2)..<buf.count, with: nal[offset..<(offset + len)])
                    sink(RtpPacket(data: buf, timestamp: ts, isVideoKeyStart: isIdr && first)); first = false
                    offset += len
                }
            }
        }
    }
}

/// Empaquetador RTP de AAC según RFC 3640 (mpeg4-generic, AAC-hbr, sizelength=13,
/// indexlength=3, indexdeltalength=3). Una trama AAC por paquete.
public final class AacRtpPacketizer {
    public let header: RtpHeaderWriter
    public let sampleRate: Int
    public var clockRate: Int { sampleRate }
    private let maxPayload: Int

    public init(payloadType: Int = 97, sampleRate: Int, maxPayload: Int = 1200, ssrc: UInt32? = nil) {
        header = ssrc.map { RtpHeaderWriter(payloadType: payloadType, ssrc: $0) } ?? RtpHeaderWriter(payloadType: payloadType)
        self.sampleRate = sampleRate
        self.maxPayload = maxPayload
    }

    public func packetize(_ rawAac: [UInt8], ptsUs: Int64, sink: (RtpPacket) -> Void) {
        let ts = usToRtp(ptsUs, clockRate: clockRate)
        let auSize = rawAac.count
        let chunk = maxPayload - 4
        var offset = 0
        let hs = RtpHeaderWriter.headerSize
        repeat {
            let len = min(chunk, auSize - offset)
            let last = offset + len >= auSize
            var buf = [UInt8](repeating: 0, count: hs + 4 + len)
            header.write(&buf, marker: last, timestamp: ts, payloadLength: len + 4)
            buf[hs] = 0; buf[hs + 1] = 16
            let auHeader = auSize << 3
            buf[hs + 2] = UInt8((auHeader >> 8) & 0xFF); buf[hs + 3] = UInt8(auHeader & 0xFF)
            buf.replaceSubrange((hs + 4)..<buf.count, with: rawAac[offset..<(offset + len)])
            sink(RtpPacket(data: buf, timestamp: ts, isVideoKeyStart: false))
            offset += len
        } while offset < auSize
    }
}

/// Generador de descripciones SDP (RFC 4566) para RTP directo y para el DESCRIBE de RTSP.
public enum SdpBuilder {
    public struct Media {
        public let port: Int
        public let payloadType: Int
        public let control: String?
        public init(port: Int, payloadType: Int, control: String? = nil) {
            self.port = port; self.payloadType = payloadType; self.control = control
        }
    }

    public static func build(sessionName: String, originAddress: String, connectionAddress: String,
                             video: VideoConfig?, videoMedia: Media?, audio: AudioConfig?, audioMedia: Media?,
                             sessionControl: String? = nil) -> String {
        var s = ""
        let sessId = Int64(Date().timeIntervalSince1970)
        s += "v=0\r\n"
        s += "o=- \(sessId) 1 IN IP4 \(originAddress)\r\n"
        s += "s=\(sessionName)\r\n"
        s += "c=IN IP4 \(connectionAddress)\r\n"
        s += "t=0 0\r\n"
        s += "a=tool:iOSBroadcastPro\r\n"
        if let sessionControl { s += "a=control:\(sessionControl)\r\n" }
        if let v = video, let m = videoMedia {
            let pt = m.payloadType
            s += "m=video \(m.port) RTP/AVP \(pt)\r\n"
            s += "a=rtpmap:\(pt) H264/90000\r\n"
            s += "a=fmtp:\(pt) packetization-mode=1;profile-level-id=\(H264.profileLevelId(v.sps));sprop-parameter-sets=\(H264.spropParameterSets(sps: v.sps, pps: v.pps))\r\n"
            s += "a=framerate:\(v.fps)\r\n"
            s += "a=framesize:\(pt) \(v.width)-\(v.height)\r\n"
            if let c = m.control { s += "a=control:\(c)\r\n" }
        }
        if let a = audio, let m = audioMedia {
            let pt = m.payloadType
            s += "m=audio \(m.port) RTP/AVP \(pt)\r\n"
            s += "a=rtpmap:\(pt) mpeg4-generic/\(a.sampleRate)/\(a.channels)\r\n"
            s += "a=fmtp:\(pt) streamtype=5;profile-level-id=1;mode=AAC-hbr;sizelength=13;indexlength=3;indexdeltalength=3;config=\(Aac.toHex(a.audioSpecificConfig))\r\n"
            if let c = m.control { s += "a=control:\(c)\r\n" }
        }
        return s
    }
}

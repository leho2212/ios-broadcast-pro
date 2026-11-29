import Foundation

/// Multiplexor MPEG-2 Transport Stream (ISO/IEC 13818-1) para H.264 + AAC (ADTS).
/// Se usa para SRT (MPEG-TS sobre SRT, el formato que esperan vMix y FFmpeg).
///
/// - PAT/PMT en cada fotograma clave y, como mínimo, cada `psiIntervalMs`.
/// - PCR en el PID de vídeo, con indicador de acceso aleatorio en los IDR.
/// - AUD al inicio de cada unidad de acceso y SPS/PPS antes de cada IDR.
/// - Entrega en bloques de hasta 7 × 188 = 1316 bytes (carga estándar de SRT); al final
///   de cada trama se vacía el bloque para no añadir latencia.
public final class TsMuxer {
    public static let packetSize = 188
    public static let packetsPerChunk = 7
    public static let pidPmt = 0x1000
    public static let pidVideo = 0x100
    public static let pidAudio = 0x101
    static let streamTypeH264: UInt8 = 0x1B
    static let streamTypeAacAdts: UInt8 = 0x0F
    private static let ptsOffset90k: Int64 = 90_000   // 1,0 s
    private static let pcrDelay90k: Int64 = 63_000    // 0,7 s (como el muxer de FFmpeg)
    private static let aud: [UInt8] = [0, 0, 0, 1, 0x09, 0xF0]

    private let output: ([UInt8]) -> Void
    private let psiIntervalNs: UInt64
    private var video: VideoConfig?
    private var audio: AudioConfig?
    private var cc = [Int: Int]()
    private var baseUs: Int64?
    private var lastPsiNs: UInt64 = 0
    /// El flujo empieza siempre por PAT/PMT + IDR: hasta entonces se descarta todo, para que el
    /// receptor no vea PIDs sin anunciar (FFmpeg crearía pistas duplicadas).
    private var started = false
    private var chunk: [UInt8] = []
    private var pkt = [UInt8](repeating: 0xFF, count: 188)

    public init(psiIntervalMs: Int = 250, output: @escaping ([UInt8]) -> Void) {
        self.output = output
        self.psiIntervalNs = UInt64(psiIntervalMs) * 1_000_000
        chunk.reserveCapacity(TsMuxer.packetSize * TsMuxer.packetsPerChunk)
    }

    public func setVideoConfig(_ c: VideoConfig?) { video = c; lastPsiNs = 0 }
    public func setAudioConfig(_ c: AudioConfig?) { audio = c; lastPsiNs = 0 }

    /// Reinicia contadores y base de tiempos (p. ej. tras reconectar).
    public func reset() { cc.removeAll(); baseUs = nil; lastPsiNs = 0; started = false; chunk.removeAll(keepingCapacity: true) }

    private func to90k(_ ptsUs: Int64) -> Int64 {
        if baseUs == nil { baseUs = ptsUs }
        let v = (ptsUs - baseUs!) * 9 / 100 + TsMuxer.ptsOffset90k
        return (v < 0 ? 0 : v) & 0x1_FFFF_FFFF
    }

    public func writeVideo(_ accessUnit: [UInt8], ptsUs: Int64, keyFrame: Bool) {
        guard let v = video else { return }
        if !started {
            guard keyFrame else { return }
            started = true
        }
        let now = MonoClock.nowNs()
        if keyFrame || lastPsiNs == 0 || now - lastPsiNs > psiIntervalNs { writePsi(); lastPsiNs = now }
        let nals = H264.splitAnnexB(accessUnit)
        var es: [UInt8] = []
        es.reserveCapacity(accessUnit.count + 64)
        es += TsMuxer.aud
        if keyFrame && !nals.contains(where: { H264.nalType($0) == H264.nalSps }) {
            es += H264.startCode; es += v.sps
            es += H264.startCode; es += v.pps
        }
        for n in nals where H264.nalType(n) != H264.nalAud {
            es += H264.startCode; es += n
        }
        let pts = to90k(ptsUs)
        let pcr = max(pts - TsMuxer.pcrDelay90k, 0)
        writePes(pid: TsMuxer.pidVideo, streamId: 0xE0, es: es, pts: pts, pcr: pcr, randomAccess: keyFrame, unbounded: true)
        flush()
    }

    public func writeAudio(_ rawAac: [UInt8], ptsUs: Int64) {
        guard let a = audio, video != nil, started else { return }
        let es = Aac.adtsHeader(payloadLength: rawAac.count, sampleRate: a.sampleRate, channels: a.channels) + rawAac
        writePes(pid: TsMuxer.pidAudio, streamId: 0xC0, es: es, pts: to90k(ptsUs), pcr: nil, randomAccess: false, unbounded: false)
        flush()
    }

    private func writePsi() {
        writeSection(pid: 0, section: buildPat())
        writeSection(pid: TsMuxer.pidPmt, section: buildPmt())
    }

    private func buildPat() -> [UInt8] {
        let body: [UInt8] = [0x00, 0x01, 0xC1, 0x00, 0x00,
                             0x00, 0x01, UInt8(0xE0 | (TsMuxer.pidPmt >> 8)), UInt8(TsMuxer.pidPmt & 0xFF)]
        let len = body.count + 4
        return withCrc([0x00, UInt8(0xB0 | (len >> 8)), UInt8(len & 0xFF)] + body)
    }

    private func buildPmt() -> [UInt8] {
        var streams: [UInt8] = []
        func es(_ type: UInt8, _ pid: Int) {
            streams += [type, UInt8(0xE0 | (pid >> 8)), UInt8(pid & 0xFF), 0xF0, 0x00]
        }
        es(TsMuxer.streamTypeH264, TsMuxer.pidVideo)
        if audio != nil { es(TsMuxer.streamTypeAacAdts, TsMuxer.pidAudio) }
        let body: [UInt8] = [0x00, 0x01, 0xC1, 0x00, 0x00,
                             UInt8(0xE0 | (TsMuxer.pidVideo >> 8)), UInt8(TsMuxer.pidVideo & 0xFF),
                             0xF0, 0x00] + streams
        let len = body.count + 4
        return withCrc([0x02, UInt8(0xB0 | (len >> 8)), UInt8(len & 0xFF)] + body)
    }

    private func withCrc(_ section: [UInt8]) -> [UInt8] {
        let crc = Crc32Mpeg.compute(section)
        return section + [UInt8(crc >> 24), UInt8((crc >> 16) & 0xFF), UInt8((crc >> 8) & 0xFF), UInt8(crc & 0xFF)]
    }

    private func writeSection(pid: Int, section: [UInt8]) {
        for i in 0..<188 { pkt[i] = 0xFF }
        pkt[0] = 0x47
        pkt[1] = UInt8(0x40 | (pid >> 8))
        pkt[2] = UInt8(pid & 0xFF)
        pkt[3] = UInt8(0x10 | nextCc(pid))
        pkt[4] = 0
        pkt.replaceSubrange(5..<(5 + section.count), with: section)
        emit()
    }

    private func writePes(pid: Int, streamId: UInt8, es: [UInt8], pts: Int64, pcr: Int64?, randomAccess: Bool, unbounded: Bool) {
        var header = [UInt8](repeating: 0, count: 14)
        header[2] = 1; header[3] = streamId
        let pesLen = es.count + 8
        if !(unbounded || pesLen > 0xFFFF) {
            header[4] = UInt8(pesLen >> 8); header[5] = UInt8(pesLen & 0xFF)
        }
        header[6] = 0x80
        header[7] = 0x80
        header[8] = 5
        header[9] = UInt8(0x21 | (Int((pts >> 29) & 0x0E)))
        header[10] = UInt8((pts >> 22) & 0xFF)
        header[11] = UInt8((Int((pts >> 14) & 0xFE)) | 1)
        header[12] = UInt8((pts >> 7) & 0xFF)
        header[13] = UInt8((Int((pts << 1) & 0xFE)) | 1)
        let payload = header + es
        var offset = 0
        var first = true
        while offset < payload.count {
            offset += writeTsPacket(pid: pid, pusi: first, data: payload, offset: offset,
                                    pcr: first ? pcr : nil, randomAccess: first && randomAccess)
            first = false
        }
    }

    /// Escribe un paquete TS y devuelve cuántos bytes de carga consumió.
    private func writeTsPacket(pid: Int, pusi: Bool, data: [UInt8], offset: Int, pcr: Int64?, randomAccess: Bool) -> Int {
        let remaining = data.count - offset
        var afLen = 0
        if pcr != nil || randomAccess { afLen = 2 + (pcr != nil ? 6 : 0) }
        let payloadLen = min(remaining, 184 - afLen)
        let stuffing = 184 - afLen - payloadLen
        if stuffing > 0 { afLen += stuffing }
        pkt[0] = 0x47
        pkt[1] = UInt8((pusi ? 0x40 : 0) | (pid >> 8))
        pkt[2] = UInt8(pid & 0xFF)
        pkt[3] = UInt8((afLen > 0 ? 0x30 : 0x10) | nextCc(pid))
        var p = 4
        if afLen > 0 {
            pkt[p] = UInt8(afLen - 1); p += 1
            if afLen >= 2 {
                var flags = 0
                if randomAccess { flags |= 0x40 }
                if pcr != nil { flags |= 0x10 }
                pkt[p] = UInt8(flags); p += 1
                if let pcr {
                    pkt[p] = UInt8((pcr >> 25) & 0xFF); p += 1
                    pkt[p] = UInt8((pcr >> 17) & 0xFF); p += 1
                    pkt[p] = UInt8((pcr >> 9) & 0xFF); p += 1
                    pkt[p] = UInt8((pcr >> 1) & 0xFF); p += 1
                    pkt[p] = UInt8(((Int(pcr & 1)) << 7) | 0x7E); p += 1
                    pkt[p] = 0; p += 1
                }
                while p < 4 + afLen { pkt[p] = 0xFF; p += 1 }
            }
        }
        pkt.replaceSubrange(p..<(p + payloadLen), with: data[offset..<(offset + payloadLen)])
        emit()
        return payloadLen
    }

    private func nextCc(_ pid: Int) -> Int {
        let v = cc[pid] ?? 0
        cc[pid] = (v + 1) & 0x0F
        return v
    }

    private func emit() {
        chunk += pkt
        if chunk.count == TsMuxer.packetSize * TsMuxer.packetsPerChunk { flush() }
    }

    /// Entrega los paquetes pendientes.
    public func flush() {
        if chunk.isEmpty { return }
        output(chunk)
        chunk.removeAll(keepingCapacity: true)
    }
}

/// CRC-32/MPEG-2 (polinomio 0x04C11DB7, sin reflexión, valor inicial 0xFFFFFFFF).
public enum Crc32Mpeg {
    private static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i) << 24
        for _ in 0..<8 { c = (c & 0x8000_0000) != 0 ? (c << 1) ^ 0x04C1_1DB7 : c << 1 }
        return c
    }

    public static func compute(_ data: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for b in data { crc = (crc << 8) ^ table[Int(((crc >> 24) ^ UInt32(b)) & 0xFF)] }
        return crc
    }
}

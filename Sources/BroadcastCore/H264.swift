import Foundation

/// Utilidades de flujo elemental H.264 (ISO 14496-10).
public enum H264 {
    public static let nalSlice = 1
    public static let nalIdr = 5
    public static let nalSei = 6
    public static let nalSps = 7
    public static let nalPps = 8
    public static let nalAud = 9

    public static let startCode: [UInt8] = [0, 0, 0, 1]

    public static func nalType(_ nal: [UInt8]) -> Int { nal.isEmpty ? -1 : Int(nal[0] & 0x1F) }

    /// Divide un búfer Annex B en unidades NAL (sin código de inicio). Acepta códigos de 3 y 4 bytes.
    public static func splitAnnexB(_ data: [UInt8]) -> [[UInt8]] {
        let end = data.count
        var result: [[UInt8]] = []
        var i = findStartCode(data, from: 0, end: end)
        if i < 0 {
            if end > 0 { result.append(data) }
            return result
        }
        while i >= 0 {
            let scLen = data[i + 2] == 1 ? 3 : 4
            let nalStart = i + scLen
            let next = findStartCode(data, from: nalStart, end: end)
            var nalEnd = next < 0 ? end : next
            while nalEnd > nalStart && data[nalEnd - 1] == 0 && next >= 0 { nalEnd -= 1 }
            if nalEnd > nalStart { result.append(Array(data[nalStart..<nalEnd])) }
            i = next
        }
        return result
    }

    /// Posición del siguiente código de inicio (00 00 01 o 00 00 00 01) o -1.
    public static func findStartCode(_ data: [UInt8], from: Int, end: Int) -> Int {
        var i = from
        while i + 2 < end {
            if data[i] == 0 && data[i + 1] == 0 {
                if data[i + 2] == 1 { return i }
                if i + 3 < end && data[i + 2] == 0 && data[i + 3] == 1 { return i }
            }
            i += 1
        }
        return -1
    }

    public static func toAnnexB(_ nals: [[UInt8]]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(nals.reduce(0) { $0 + $1.count + 4 })
        for n in nals { out += startCode; out += n }
        return out
    }

    /// Convierte NALs con prefijo de longitud (formato AVCC de VideoToolbox) a Annex B.
    public static func avccToAnnexB(_ data: UnsafeRawBufferPointer, lengthSize: Int = 4) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(data.count + 16)
        var i = 0
        while i + lengthSize <= data.count {
            var len = 0
            for k in 0..<lengthSize { len = (len << 8) | Int(data[i + k]) }
            i += lengthSize
            if len <= 0 || i + len > data.count { break }
            out += startCode
            out += data[i..<(i + len)]
            i += len
        }
        return out
    }

    public static func findSpsPps(_ annexB: [UInt8]) -> (sps: [UInt8]?, pps: [UInt8]?) {
        var sps: [UInt8]?
        var pps: [UInt8]?
        for nal in splitAnnexB(annexB) {
            switch nalType(nal) {
            case nalSps: if sps == nil { sps = nal }
            case nalPps: if pps == nil { pps = nal }
            default: break
            }
        }
        return (sps, pps)
    }

    public static func containsIdr(_ nals: [[UInt8]]) -> Bool { nals.contains { nalType($0) == nalIdr } }

    /// profile-level-id para SDP (RFC 6184).
    public static func profileLevelId(_ sps: [UInt8]) -> String {
        precondition(sps.count >= 4, "SPS demasiado corto")
        return String(format: "%02X%02X%02X", sps[1], sps[2], sps[3])
    }

    /// sprop-parameter-sets para SDP (RFC 6184).
    public static func spropParameterSets(sps: [UInt8], pps: [UInt8]) -> String {
        Data(sps).base64EncodedString() + "," + Data(pps).base64EncodedString()
    }

    /// Resolución codificada en el SPS (tiene en cuenta el recorte).
    public static func parseSpsResolution(_ sps: [UInt8]) -> (width: Int, height: Int) {
        let r = BitReader(removeEmulationPrevention(sps), startByte: 1)
        let profileIdc = r.bits(8)
        _ = r.bits(16)
        _ = r.ue()
        var chromaFormatIdc = 1
        if [100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135].contains(profileIdc) {
            chromaFormatIdc = r.ue()
            if chromaFormatIdc == 3 { _ = r.bits(1) }
            _ = r.ue(); _ = r.ue(); _ = r.bits(1)
            if r.bits(1) == 1 {
                let count = chromaFormatIdc != 3 ? 8 : 12
                for i in 0..<count where r.bits(1) == 1 { skipScalingList(r, size: i < 6 ? 16 : 64) }
            }
        }
        _ = r.ue()
        let pocType = r.ue()
        if pocType == 0 {
            _ = r.ue()
        } else if pocType == 1 {
            _ = r.bits(1); _ = r.se(); _ = r.se()
            let n = r.ue()
            for _ in 0..<n { _ = r.se() }
        }
        _ = r.ue()
        _ = r.bits(1)
        let widthMbs = r.ue() + 1
        let heightMapUnits = r.ue() + 1
        let frameMbsOnly = r.bits(1)
        if frameMbsOnly == 0 { _ = r.bits(1) }
        _ = r.bits(1)
        var cropL = 0, cropR = 0, cropT = 0, cropB = 0
        if r.bits(1) == 1 { cropL = r.ue(); cropR = r.ue(); cropT = r.ue(); cropB = r.ue() }
        let subW = (chromaFormatIdc == 1 || chromaFormatIdc == 2) ? 2 : 1
        let subH = chromaFormatIdc == 1 ? 2 : 1
        let cropUnitX = chromaFormatIdc == 0 ? 1 : subW
        let cropUnitY = (chromaFormatIdc == 0 ? 1 : subH) * (2 - frameMbsOnly)
        let width = widthMbs * 16 - cropUnitX * (cropL + cropR)
        let height = heightMapUnits * 16 * (2 - frameMbsOnly) - cropUnitY * (cropT + cropB)
        return (width, height)
    }

    private static func skipScalingList(_ r: BitReader, size: Int) {
        var last = 8, next = 8
        for _ in 0..<size {
            if next != 0 { next = (last + r.se() + 256) % 256 }
            last = next == 0 ? last : next
        }
    }

    public static func removeEmulationPrevention(_ nal: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(nal.count)
        var zeros = 0
        for v in nal {
            if zeros >= 2 && v == 3 { zeros = 0; continue }
            out.append(v)
            zeros = v == 0 ? zeros + 1 : 0
        }
        return out
    }

    private final class BitReader {
        private let d: [UInt8]
        private var pos: Int
        init(_ d: [UInt8], startByte: Int) { self.d = d; self.pos = startByte * 8 }
        func bits(_ n: Int) -> Int {
            var v = 0
            for _ in 0..<n {
                let byteIndex = pos >> 3
                let byte = byteIndex < d.count ? Int(d[byteIndex]) : 0
                v = (v << 1) | ((byte >> (7 - (pos & 7))) & 1)
                pos += 1
            }
            return v
        }
        func ue() -> Int {
            var zeros = 0
            while bits(1) == 0 && zeros < 32 { zeros += 1 }
            return zeros == 0 ? 0 : (1 << zeros) - 1 + bits(zeros)
        }
        func se() -> Int { let k = ue(); return k & 1 == 1 ? (k + 1) / 2 : -(k / 2) }
    }
}

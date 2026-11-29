import Foundation

/// Utilidades AAC (ISO 14496-3). Solo AAC-LC (audioObjectType = 2).
public enum Aac {
    private static let sampleRates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]

    public static func sampleRateIndex(_ sampleRate: Int) -> Int {
        guard let idx = sampleRates.firstIndex(of: sampleRate) else {
            preconditionFailure("Frecuencia de muestreo no soportada por AAC: \(sampleRate)")
        }
        return idx
    }

    public static func sampleRateFromIndex(_ idx: Int) -> Int { sampleRates[idx] }

    /// AudioSpecificConfig de 2 bytes para AAC-LC.
    public static func audioSpecificConfig(sampleRate: Int, channels: Int) -> [UInt8] {
        let v = (2 << 11) | (sampleRateIndex(sampleRate) << 7) | (channels << 3)
        return [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }

    public static func parseAudioSpecificConfig(_ asc: [UInt8]) -> (sampleRate: Int, channels: Int) {
        precondition(asc.count >= 2)
        let v = (Int(asc[0]) << 8) | Int(asc[1])
        return (sampleRateFromIndex((v >> 7) & 0x0F), (v >> 3) & 0x0F)
    }

    /// Cabecera ADTS de 7 bytes (sin CRC) para una trama AAC cruda de `payloadLength` bytes.
    public static func adtsHeader(payloadLength: Int, sampleRate: Int, channels: Int) -> [UInt8] {
        let frameLength = payloadLength + 7
        precondition(frameLength < 8192, "Trama AAC demasiado grande para ADTS")
        let profile = 1
        let sri = sampleRateIndex(sampleRate)
        return [
            0xFF,
            0xF1,
            UInt8((profile << 6) | (sri << 2) | ((channels >> 2) & 1)),
            UInt8((((channels & 3) << 6) | ((frameLength >> 11) & 3)) & 0xFF),
            UInt8((frameLength >> 3) & 0xFF),
            UInt8((((frameLength & 7) << 5) | 0x1F) & 0xFF),
            0xFC,
        ]
    }

    public static func toHex(_ b: [UInt8]) -> String { b.map { String(format: "%02X", $0) }.joined() }
}

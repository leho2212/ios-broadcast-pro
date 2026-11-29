import Foundation

/// Tipo de flujo elemental.
public enum MediaKind: Sendable {
    case video
    case audio
}

/// Unidad de acceso codificada, independiente del protocolo de salida.
///
/// - Vídeo: unidad de acceso H.264 en formato Annex B (con códigos de inicio 00 00 00 01).
/// - Audio: trama AAC cruda (sin cabecera ADTS).
///
/// `ptsUs` está siempre en el reloj monotónico común (microsegundos), de modo que
/// audio y vídeo comparten la misma base de tiempo.
public struct EncodedFrame: Sendable {
    public let kind: MediaKind
    public let data: [UInt8]
    public let ptsUs: Int64
    public let isKeyFrame: Bool

    public init(kind: MediaKind, data: [UInt8], ptsUs: Int64, isKeyFrame: Bool) {
        self.kind = kind
        self.data = data
        self.ptsUs = ptsUs
        self.isKeyFrame = isKeyFrame
    }
}

/// Parámetros del flujo H.264 necesarios para SDP, RTSP y MPEG-TS.
public struct VideoConfig: Equatable, Sendable, CustomStringConvertible {
    public let width: Int
    public let height: Int
    public let fps: Int
    /// SPS sin código de inicio.
    public let sps: [UInt8]
    /// PPS sin código de inicio.
    public let pps: [UInt8]
    public let bitrate: Int

    public init(width: Int, height: Int, fps: Int, sps: [UInt8], pps: [UInt8], bitrate: Int = 0) {
        self.width = width; self.height = height; self.fps = fps
        self.sps = sps; self.pps = pps; self.bitrate = bitrate
    }

    public var description: String { "VideoConfig(\(width)x\(height)@\(fps), sps=\(sps.count)B, pps=\(pps.count)B)" }
}

/// Parámetros del flujo AAC-LC.
public struct AudioConfig: Equatable, Sendable, CustomStringConvertible {
    public let sampleRate: Int
    public let channels: Int
    /// AudioSpecificConfig (ISO 14496-3), normalmente 2 bytes.
    public let audioSpecificConfig: [UInt8]
    public let bitrate: Int

    public init(sampleRate: Int, channels: Int, audioSpecificConfig: [UInt8], bitrate: Int = 0) {
        self.sampleRate = sampleRate; self.channels = channels
        self.audioSpecificConfig = audioSpecificConfig; self.bitrate = bitrate
    }

    public var description: String { "AudioConfig(\(sampleRate)Hz, \(channels)ch)" }
}

/// Reloj monotónico común. En Apple coincide con el reloj de host de AVFoundation
/// (`CMClockGetHostTimeClock`), así que las marcas de tiempo de la cámara y del
/// micrófono son directamente comparables.
public enum MonoClock {
    public static func nowUs() -> Int64 { Int64(DispatchTime.now().uptimeNanoseconds / 1000) }
    public static func nowNs() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    public static func wallMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
}

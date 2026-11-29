import Foundation
import AVFoundation
import CoreGraphics
import CoreText
import QuartzCore

/// Señal de prueba real (no simulada en la red): barras de color, un cuadro en movimiento, el
/// número de fotograma y un tono de 1 kHz. Pasa por el mismo codificador y las mismas salidas
/// que la cámara; sirve para comprobar la conexión con vMix sin depender de la cámara y para
/// las pruebas automáticas en el simulador.
final class TestPatternSource: @unchecked Sendable {
    var onVideo: ((CVPixelBuffer, Int64) -> Void)?
    var onAudio: ((AVAudioPCMBuffer, Int64) -> Void)?

    private let width: Int
    private let height: Int
    private let fps: Int
    private let audio: Bool
    private var pool: CVPixelBufferPool?
    private var videoTimer: DispatchSourceTimer?
    private var audioTimer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "test-pattern", qos: .userInteractive)
    private var frame: Int64 = 0
    private var startUs: Int64 = 0
    private var audioSamples: Int64 = 0
    private var phase: Double = 0
    private let audioFormat = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!

    init(width: Int, height: Int, fps: Int, audio: Bool) {
        self.width = width; self.height = height; self.fps = fps; self.audio = audio
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ]
        CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool)
    }

    func start() {
        startUs = MonoClock.nowUs()
        frame = 0
        audioSamples = 0
        let vt = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        vt.schedule(deadline: .now(), repeating: .nanoseconds(1_000_000_000 / fps), leeway: .milliseconds(1))
        vt.setEventHandler { [weak self] in self?.tickVideo() }
        vt.resume()
        videoTimer = vt
        if audio {
            let at = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
            at.schedule(deadline: .now(), repeating: .milliseconds(10), leeway: .milliseconds(1))
            at.setEventHandler { [weak self] in self?.tickAudio() }
            at.resume()
            audioTimer = at
        }
        AppLog.i("Señal de prueba \(width)x\(height)@\(fps)\(audio ? " con tono de 1 kHz" : "")")
    }

    func stop() {
        videoTimer?.cancel(); videoTimer = nil
        audioTimer?.cancel(); audioTimer = nil
    }

    private func tickVideo() {
        guard let pool else { return }
        var pbOut: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pbOut) == kCVReturnSuccess, let pb = pbOut else { return }
        CVPixelBufferLockBaseAddress(pb, [])
        if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: width, height: height, bitsPerComponent: 8,
                               bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
            draw(ctx)
        }
        CVPixelBufferUnlockBaseAddress(pb, [])
        let pts = startUs + frame * 1_000_000 / Int64(fps)
        frame += 1
        onVideo?(pb, pts)
    }

    private func draw(_ ctx: CGContext) {
        let w = CGFloat(width), h = CGFloat(height)
        let colors: [(CGFloat, CGFloat, CGFloat)] = [(0.75, 0.75, 0.75), (0.75, 0.75, 0), (0, 0.75, 0.75), (0, 0.75, 0),
                                                       (0.75, 0, 0.75), (0.75, 0, 0), (0, 0, 0.75)]
        let bw = w / CGFloat(colors.count)
        for (i, c) in colors.enumerated() {
            ctx.setFillColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
            ctx.fill(CGRect(x: CGFloat(i) * bw, y: h * 0.25, width: bw + 1, height: h * 0.75))
        }
        ctx.setFillColor(red: 0.08, green: 0.08, blue: 0.1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h * 0.25))
        // Cuadro en movimiento: revela saltos o tirones en la recepción.
        let box = h * 0.12
        let x = (w - box) * CGFloat(frame % Int64(fps * 4)) / CGFloat(fps * 4)
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: x, y: h * 0.06, width: box, height: box))
        let secs = Double(frame) / Double(fps)
        let text = String(format: "iOS Broadcast Pro  %dx%d@%d  %02d:%02d:%02d.%02d  #%lld", width, height, fps,
                          Int(secs) / 3600, (Int(secs) / 60) % 60, Int(secs) % 60, Int(frame % Int64(fps)), frame)
        let font = CTFontCreateWithName("Menlo-Bold" as CFString, h * 0.045, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 1, green: 1, blue: 1, alpha: 1),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
        ctx.textPosition = CGPoint(x: w * 0.03, y: h * 0.19)
        CTLineDraw(line, ctx)
    }

    private func tickAudio() {
        // Genera tono en bloques de 1024 muestras hasta alcanzar el tiempo real.
        let rate = 48000.0
        let target = (MonoClock.nowUs() - startUs) * 48 / 1000
        while audioSamples + 1024 <= target {
            guard let buf = AVAudioPCMBuffer(pcmFormat: audioFormat, frameCapacity: 1024),
                  let ch = buf.floatChannelData?[0] else { return }
            buf.frameLength = 1024
            for i in 0..<1024 {
                ch[i] = Float(0.25 * sin(phase))
                phase += 2 * .pi * 1000 / rate
                if phase > 2 * .pi { phase -= 2 * .pi }
            }
            let pts = startUs + audioSamples * 1_000_000 / 48000
            audioSamples += 1024
            onAudio?(buf, pts)
        }
    }
}

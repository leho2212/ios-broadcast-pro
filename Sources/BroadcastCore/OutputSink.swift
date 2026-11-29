import Foundation

/// Estado de una salida, usado por la interfaz para los indicadores EN DIRECTO, CONECTANDO, etc.
public enum SinkState: String, Sendable {
    case idle
    /// Intentando conectar (SRT caller, rendezvous).
    case connecting
    /// Esperando a que un receptor se conecte (RTSP, SRT listener).
    case waitingForReceiver
    /// Enviando datos a al menos un receptor.
    case live
    /// Conexión perdida; se reintenta automáticamente.
    case reconnecting
    case error
    case stopped
}

public protocol SinkListener: AnyObject {
    func sinkStateChanged(_ sink: OutputSink, state: SinkState, message: String?)
    /// La salida necesita un fotograma clave (cliente nuevo, reconexión).
    func requestKeyFrame()
}

/// Contrato común de todas las salidas (RTP, SRT, RTSP).
/// Un único codificador alimenta a una o varias salidas a través de `StreamHub`,
/// sin codificar dos veces. Para añadir un protocolo basta con implementar este protocolo.
public protocol OutputSink: AnyObject {
    var name: String { get }
    var state: SinkState { get }
    var stats: TransportStats { get }
    func start(listener: SinkListener) throws
    func stop()
    func onVideoConfig(_ config: VideoConfig)
    func onAudioConfig(_ config: AudioConfig)
    func onFrame(_ frame: EncodedFrame)
    /// Texto con la información de conexión (URL, puerto...) para mostrar al usuario.
    func describeEndpoint() -> String
}

/// Base de las salidas: cada salida tiene su propia cola y su hilo de envío para que una
/// red lenta no bloquee al codificador ni a otras salidas. Si la cola se llena se vacía y se
/// espera al siguiente fotograma clave (nunca se envía un fotograma P sin su referencia).
open class BaseSink: OutputSink, @unchecked Sendable {
    public let name: String
    public let stats = TransportStats()
    private let maxQueuedFrames: Int

    private let cond = NSCondition()
    private var queue: [EncodedFrame] = []
    private var running = false
    private var waitKeyFrame = true
    private var worker: Thread?
    private var workerDone = DispatchSemaphore(value: 0)

    private let stateLock = NSLock()
    private var _state: SinkState = .idle
    private var _videoConfig: VideoConfig?
    private var _audioConfig: AudioConfig?
    public private(set) weak var listener: SinkListener?

    public init(name: String, maxQueuedFrames: Int = 90) {
        self.name = name
        self.maxQueuedFrames = maxQueuedFrames
    }

    public var state: SinkState { stateLock.lock(); defer { stateLock.unlock() }; return _state }
    public var videoConfig: VideoConfig? { stateLock.lock(); defer { stateLock.unlock() }; return _videoConfig }
    public var audioConfig: AudioConfig? { stateLock.lock(); defer { stateLock.unlock() }; return _audioConfig }
    public var isRunning: Bool { cond.lock(); defer { cond.unlock() }; return running }

    public final func start(listener: SinkListener) throws {
        self.listener = listener
        cond.lock(); running = true; waitKeyFrame = true; cond.unlock()
        do { try onStart() } catch {
            cond.lock(); running = false; cond.unlock()
            setState(.error, "\(error)")
            throw error
        }
        workerDone = DispatchSemaphore(value: 0)
        let t = Thread { [weak self] in self?.loop() }
        t.name = "sink-\(name)"
        t.qualityOfService = .userInteractive
        worker = t
        t.start()
    }

    public final func stop() {
        cond.lock()
        let wasRunning = running
        running = false
        queue.removeAll()
        cond.broadcast()
        cond.unlock()
        if wasRunning, worker != nil { _ = workerDone.wait(timeout: .now() + 2) }
        worker = nil
        onStop()
        setState(.stopped, nil)
    }

    public func onVideoConfig(_ config: VideoConfig) {
        stateLock.lock(); _videoConfig = config; stateLock.unlock()
        onConfigChanged()
    }

    public func onAudioConfig(_ config: AudioConfig) {
        stateLock.lock(); _audioConfig = config; stateLock.unlock()
        onConfigChanged()
    }

    public final func onFrame(_ frame: EncodedFrame) {
        var needKey = false
        cond.lock()
        defer {
            cond.unlock()
            if needKey { listener?.requestKeyFrame() }
        }
        guard running else { return }
        if queue.count >= maxQueuedFrames {
            stats.framesDropped(queue.count)
            queue.removeAll()
            waitKeyFrame = true
            needKey = true
        }
        if frame.kind == .video && waitKeyFrame {
            if !frame.isKeyFrame { stats.framesDropped(); return }
            waitKeyFrame = false
        }
        queue.append(frame)
        cond.signal()
    }

    /// Fuerza que el siguiente vídeo enviado empiece en fotograma clave (p. ej. tras reconectar).
    public func resyncOnKeyFrame() {
        cond.lock(); waitKeyFrame = true; queue.removeAll(); cond.unlock()
        listener?.requestKeyFrame()
    }

    private func loop() {
        defer { workerDone.signal() }
        while true {
            cond.lock()
            if queue.isEmpty && running { _ = cond.wait(until: Date().addingTimeInterval(0.2)) }
            if !running { cond.unlock(); break }
            let f: EncodedFrame? = queue.isEmpty ? nil : queue.removeFirst()
            cond.unlock()
            do {
                if let f {
                    if try send(f) { stats.frameSent() }
                } else {
                    onIdle()
                }
            } catch {
                stats.sendError()
                onSendError(error)
            }
        }
    }

    public func setState(_ s: SinkState, _ message: String?) {
        stateLock.lock()
        if _state == s && message == nil { stateLock.unlock(); return }
        _state = s
        stateLock.unlock()
        listener?.sinkStateChanged(self, state: s, message: message)
    }

    // Puntos de extensión.
    open func onStart() throws {}
    open func onStop() {}
    open func onConfigChanged() {}
    open func onIdle() {}
    open func onSendError(_ error: Error) { setState(.error, "\(error)") }
    /// Se ejecuta en el hilo de envío de la salida. Devuelve `false` si la trama no llegó a
    /// ningún receptor (sin conexión o sin clientes), para que no cuente como enviada.
    open func send(_ frame: EncodedFrame) throws -> Bool { true }
    open func describeEndpoint() -> String { name }
}

/// Reparte la salida de un único codificador entre varias salidas (transmisión simultánea
/// sin codificación duplicada). Guarda la última configuración para las salidas añadidas después.
public final class StreamHub: SinkListener, @unchecked Sendable {
    private let lock = NSLock()
    private var sinks: [OutputSink] = []
    private var videoConfig: VideoConfig?
    private var audioConfig: AudioConfig?
    private let keyFrameRequester: () -> Void
    public var stateListener: ((OutputSink, SinkState, String?) -> Void)?

    public init(keyFrameRequester: @escaping () -> Void) { self.keyFrameRequester = keyFrameRequester }

    public var outputs: [OutputSink] { lock.lock(); defer { lock.unlock() }; return sinks }

    public func add(_ sink: OutputSink) throws {
        lock.lock(); let v = videoConfig; let a = audioConfig; lock.unlock()
        if let v { sink.onVideoConfig(v) }
        if let a { sink.onAudioConfig(a) }
        try sink.start(listener: self)
        lock.lock(); sinks.append(sink); lock.unlock()
        keyFrameRequester()
    }

    public func removeAll() {
        lock.lock(); let all = sinks; sinks.removeAll(); lock.unlock()
        for s in all { s.stop() }
    }

    public func onVideoConfig(_ c: VideoConfig) {
        lock.lock(); videoConfig = c; let all = sinks; lock.unlock()
        all.forEach { $0.onVideoConfig(c) }
    }

    public func onAudioConfig(_ c: AudioConfig) {
        lock.lock(); audioConfig = c; let all = sinks; lock.unlock()
        all.forEach { $0.onAudioConfig(c) }
    }

    public func onFrame(_ f: EncodedFrame) {
        lock.lock(); let all = sinks; lock.unlock()
        for s in all { s.onFrame(f) }
    }

    public func sinkStateChanged(_ sink: OutputSink, state: SinkState, message: String?) {
        stateListener?(sink, state, message)
    }

    public func requestKeyFrame() { keyFrameRequester() }
}

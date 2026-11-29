import Foundation
import os

/// Registro de la app: se muestra en Ajustes › Registro y también va a la consola del sistema.
final class AppLog: @unchecked Sendable {
    static let shared = AppLog()
    private let logger = Logger(subsystem: "com.broadcastpro.ios", category: "app")
    private let lock = NSLock()
    private var lines: [String] = []
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    static func i(_ m: String) { shared.add("I", m) }
    static func w(_ m: String) { shared.add("W", m) }
    static func e(_ m: String) { shared.add("E", m) }

    private func add(_ level: String, _ m: String) {
        let line = "\(formatter.string(from: Date())) \(level) \(m)"
        logger.log("\(line, privacy: .public)")
        lock.lock()
        lines.append(line)
        if lines.count > 500 { lines.removeFirst(lines.count - 500) }
        lock.unlock()
    }

    var text: String { lock.lock(); defer { lock.unlock() }; return lines.joined(separator: "\n") }
}

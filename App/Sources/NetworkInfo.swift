import Foundation
import Darwin

/// Direcciones IPv4 del iPhone por interfaz (Wi-Fi, Ethernet por adaptador USB-C/Lightning,
/// punto de acceso personal, datos móviles).
enum NetworkInfo {
    struct Address: Identifiable, Hashable {
        let interface: String
        let ip: String
        var id: String { interface + ip }
        var label: String {
            if interface == "en0" { return "Wi-Fi" }
            if interface.hasPrefix("en") { return "Ethernet/USB (\(interface))" }
            if interface.hasPrefix("bridge") { return "Punto de acceso (\(interface))" }
            if interface.hasPrefix("pdp_ip") { return "Datos móviles" }
            return interface
        }
    }

    static func addresses() -> [Address] {
        var result: [Address] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            let i = cur.pointee
            p = i.ifa_next
            guard let sa = i.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET),
                  (i.ifa_flags & UInt32(IFF_UP)) != 0, (i.ifa_flags & UInt32(IFF_LOOPBACK)) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let name = String(cString: i.ifa_name)
                let ip = String(cString: host)
                if !ip.hasPrefix("169.254.") { result.append(Address(interface: name, ip: ip)) }
            }
        }
        // Wi-Fi y Ethernet primero.
        return result.sorted { rank($0.interface) < rank($1.interface) }
    }

    private static func rank(_ n: String) -> Int {
        if n == "en0" { return 0 }
        if n.hasPrefix("en") { return 1 }
        if n.hasPrefix("bridge") { return 2 }
        return 3
    }

    /// IP preferida para mostrar en las URL (Wi-Fi o Ethernet).
    static var primaryIP: String { addresses().first?.ip ?? "0.0.0.0" }
}

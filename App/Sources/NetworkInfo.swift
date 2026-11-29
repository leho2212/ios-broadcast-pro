import Foundation
import Darwin

/// Redes IPv4 activas del iPhone (Wi-Fi, Ethernet por adaptador, punto de acceso, datos móviles, VPN).
enum NetworkInfo {
    static func links() -> [LinkInfo] {
        var result: [LinkInfo] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            let i = cur.pointee
            p = i.ifa_next
            guard let sa = i.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET),
                  (i.ifa_flags & UInt32(IFF_UP)) != 0, (i.ifa_flags & UInt32(IFF_LOOPBACK)) == 0 else { continue }
            let ip = numeric(sa)
            guard let ip, !ip.hasPrefix("169.254.") else { continue }
            let mask = i.ifa_netmask.flatMap(numeric) ?? "255.255.255.0"
            let name = String(cString: i.ifa_name)
            result.append(LinkInfo(name: name, kind: LinkInfo.kind(forInterface: name), ipv4: ip,
                                   prefixLength: RoutePlanner.prefixLength(netmask: mask)))
        }
        return result.sorted { rank($0.kind) < rank($1.kind) }
    }

    private static func numeric(_ sa: UnsafeMutablePointer<sockaddr>) -> String? {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
        return String(cString: host)
    }

    private static func rank(_ k: LinkKind) -> Int {
        switch k {
        case .ethernet: return 0
        case .wifi: return 1
        case .hotspot: return 2
        case .vpn: return 3
        case .other: return 4
        case .cellular: return 5
        }
    }

    /// IP que se muestra en las URL (la red local preferida).
    static var primaryIP: String {
        RoutePlanner.plan(links: links(), destination: nil, direction: .inbound).advertisedIp ?? "0.0.0.0"
    }
}

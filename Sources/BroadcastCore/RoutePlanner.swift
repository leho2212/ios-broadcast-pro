import Foundation

/// Tipo de enlace de red del dispositivo.
public enum LinkKind: String, Sendable {
    case ethernet = "Ethernet"
    case wifi = "Wi-Fi"
    case hotspot = "Punto de acceso"
    case cellular = "Datos móviles"
    case vpn = "VPN"
    case other = "Red"

    /// Enlaces por los que otro equipo de la producción puede llegar al iPhone.
    public var reachableFromLan: Bool { self != .cellular }
}

/// Interfaz de red con dirección IPv4.
public struct LinkInfo: Equatable, Sendable, Identifiable {
    public let name: String
    public let kind: LinkKind
    public let ipv4: String
    public let prefixLength: Int
    public var id: String { name + ipv4 }
    public var label: String { "\(kind.rawValue) · \(name) · \(ipv4)/\(prefixLength)" }

    public init(name: String, kind: LinkKind, ipv4: String, prefixLength: Int) {
        self.name = name; self.kind = kind; self.ipv4 = ipv4; self.prefixLength = prefixLength
    }

    /// Clasifica una interfaz de iOS por su nombre.
    public static func kind(forInterface n: String) -> LinkKind {
        if n == "en0" { return .wifi }
        if n.hasPrefix("en") { return .ethernet }      // adaptadores USB-C/Lightning a Ethernet
        if n.hasPrefix("bridge") { return .hotspot }
        if n.hasPrefix("pdp_ip") { return .cellular }
        if n.hasPrefix("utun") || n.hasPrefix("ipsec") || n.hasPrefix("ppp") { return .vpn }
        return .other
    }
}

/// Sentido de la conexión respecto al iPhone.
public enum Direction: Sendable {
    /// El iPhone envía hacia una IP (SRT Caller, SRT Rendezvous, RTP).
    case outbound
    /// El receptor se conecta al iPhone (servidor RTSP, SRT Listener).
    case inbound
}

/// Ruta prevista para una salida. `error` solo se rellena cuando no hay ninguna red.
public struct RoutePlan: Sendable {
    public let via: LinkInfo?
    public let description: String
    public let advertisedIp: String?
    public let warnings: [String]
    public let error: String?
}

/// Decide qué red usará cada transmisión y qué avisos mostrar (lógica pura, probada en Linux).
/// iOS enruta por la tabla del sistema (incluida una VPN activa): aquí no se bloquea nada salvo
/// la ausencia total de red; los datos móviles y la VPN son válidos.
public enum RoutePlanner {
    public static func plan(links: [LinkInfo], destination: String?, direction: Direction) -> RoutePlan {
        if links.isEmpty {
            return RoutePlan(via: nil, description: "sin red", advertisedIp: nil, warnings: [],
                             error: "No hay ninguna red activa (Wi-Fi, Ethernet, datos móviles ni VPN).")
        }
        var warnings: [String] = []
        let hasVpn = links.contains { $0.kind == .vpn }
        switch direction {
        case .outbound:
            let dest = destination?.trimmingCharacters(in: .whitespaces) ?? ""
            let subnetMatch = links.first { sameSubnet($0.ipv4, $0.prefixLength, dest) }
            let lan = links.first { $0.kind.reachableFromLan && $0.kind != .vpn }
            let via = subnetMatch ?? (hasVpn && isPrivate(dest) ? links.first { $0.kind == .vpn } : nil) ?? lan ?? links.first
            if isPrivate(dest) && subnetMatch == nil && !hasVpn && lan == nil {
                warnings.append("El destino \(dest) es una IP privada y el iPhone sale por datos móviles: no será " +
                    "alcanzable salvo que uses una VPN (WireGuard, Tailscale, ZeroTier…) o la IP pública del equipo " +
                    "de vMix con el puerto redirigido en su router.")
            } else if isPrivate(dest) && subnetMatch == nil && !hasVpn, let lan {
                warnings.append("El destino \(dest) no está en la misma red que el iPhone (\(lan.ipv4)/\(lan.prefixLength)). " +
                    "Comprueba que la IP de vMix es correcta.")
            }
            return RoutePlan(via: via, description: subnetMatch.map { $0.label } ?? "Automática (sistema)",
                             advertisedIp: via?.ipv4, warnings: warnings, error: nil)
        case .inbound:
            let chosen = links.first { $0.kind.reachableFromLan && $0.kind != .vpn } ?? links.first { $0.kind == .vpn } ?? links[0]
            if chosen.kind == .cellular {
                warnings.append("Solo hay datos móviles: vMix normalmente no podrá conectarse al iPhone porque el " +
                    "operador usa NAT (CGNAT). Usa Wi-Fi o Ethernet, una VPN, o cambia a SRT Caller.")
            }
            return RoutePlan(via: chosen, description: chosen.label, advertisedIp: chosen.ipv4, warnings: warnings, error: nil)
        }
    }

    /// RFC 1918 (10/8, 172.16/12, 192.168/16) y CGNAT (100.64/10).
    public static func isPrivate(_ ip: String) -> Bool {
        guard let b = octets(ip) else { return false }
        return b[0] == 10 || (b[0] == 172 && (16...31).contains(b[1])) || (b[0] == 192 && b[1] == 168) ||
            (b[0] == 100 && (64...127).contains(b[1]))
    }

    public static func sameSubnet(_ a: String, _ prefix: Int, _ b: String) -> Bool {
        guard let x = toInt(a), let y = toInt(b), (1...32).contains(prefix) else { return false }
        let mask: UInt32 = prefix == 32 ? 0xFFFF_FFFF : ~(0xFFFF_FFFF >> UInt32(prefix))
        return (x & mask) == (y & mask)
    }

    public static func prefixLength(netmask: String) -> Int {
        guard let m = toInt(netmask) else { return 24 }
        return m.nonzeroBitCount
    }

    static func octets(_ ip: String) -> [Int]? {
        let p = ip.trimmingCharacters(in: .whitespaces).split(separator: ".", omittingEmptySubsequences: false)
        guard p.count == 4 else { return nil }
        var v: [Int] = []
        for s in p { guard let n = Int(s), (0...255).contains(n) else { return nil }; v.append(n) }
        return v
    }

    static func toInt(_ ip: String) -> UInt32? {
        octets(ip)?.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }
}

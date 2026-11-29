import XCTest
@testable import BroadcastCore

final class RoutePlannerTests: XCTestCase {
    let wifi = LinkInfo(name: "en0", kind: .wifi, ipv4: "192.168.1.20", prefixLength: 24)
    let cell = LinkInfo(name: "pdp_ip0", kind: .cellular, ipv4: "100.70.3.4", prefixLength: 32)
    let vpn = LinkInfo(name: "utun4", kind: .vpn, ipv4: "100.101.5.6", prefixLength: 32)

    func testNoNetworkIsTheOnlyError() {
        XCTAssertNotNil(RoutePlanner.plan(links: [], destination: "192.168.1.10", direction: .outbound).error)
    }

    func testCellularToPublicIpIsAllowedWithoutWarnings() {
        let p = RoutePlanner.plan(links: [cell], destination: "190.24.5.6", direction: .outbound)
        XCTAssertNil(p.error)
        XCTAssertTrue(p.warnings.isEmpty)
        XCTAssertEqual(p.via, cell)
    }

    func testCellularToPrivateIpWarnsButDoesNotBlock() {
        let p = RoutePlanner.plan(links: [cell], destination: "192.168.1.10", direction: .outbound)
        XCTAssertNil(p.error)
        XCTAssertEqual(p.warnings.count, 1)
        XCTAssertTrue(p.warnings[0].contains("VPN"))
    }

    func testCellularWithVpnToPrivateIpHasNoWarning() {
        let p = RoutePlanner.plan(links: [cell, vpn], destination: "192.168.1.10", direction: .outbound)
        XCTAssertTrue(p.warnings.isEmpty)
        XCTAssertEqual(p.via, vpn)
    }

    func testWifiSameSubnetIsChosen() {
        let p = RoutePlanner.plan(links: [cell, wifi], destination: "192.168.1.10", direction: .outbound)
        XCTAssertEqual(p.via, wifi)
        XCTAssertTrue(p.warnings.isEmpty)
    }

    func testInboundOnCellularWarnsAboutCgnat() {
        let p = RoutePlanner.plan(links: [cell], destination: nil, direction: .inbound)
        XCTAssertNil(p.error)
        XCTAssertTrue(p.warnings[0].contains("CGNAT"))
        let q = RoutePlanner.plan(links: [cell, wifi], destination: nil, direction: .inbound)
        XCTAssertEqual(q.advertisedIp, "192.168.1.20")
        XCTAssertTrue(q.warnings.isEmpty)
    }

    func testHelpers() {
        XCTAssertTrue(RoutePlanner.isPrivate("10.0.0.1"))
        XCTAssertTrue(RoutePlanner.isPrivate("172.20.1.1"))
        XCTAssertFalse(RoutePlanner.isPrivate("172.32.1.1"))
        XCTAssertTrue(RoutePlanner.isPrivate("100.64.0.1"))
        XCTAssertFalse(RoutePlanner.isPrivate("8.8.8.8"))
        XCTAssertTrue(RoutePlanner.sameSubnet("192.168.1.20", 24, "192.168.1.200"))
        XCTAssertFalse(RoutePlanner.sameSubnet("192.168.1.20", 24, "192.168.2.1"))
        XCTAssertEqual(RoutePlanner.prefixLength(netmask: "255.255.255.0"), 24)
        XCTAssertEqual(RoutePlanner.prefixLength(netmask: "255.255.240.0"), 20)
    }
}

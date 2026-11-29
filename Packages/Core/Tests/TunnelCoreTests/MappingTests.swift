import BridgeTestSupport
import NetworkExtension
import XCTest

@testable import Shared
@testable import TunnelCore

/// A typical server: redirect-gateway for both families, one address per family with
/// gateways, two DNS servers, MTU 1500.
func typicalConfiguration() -> TunnelNetworkConfiguration {
    var configuration = TunnelNetworkConfiguration()
    configuration.remoteAddress = "192.0.2.1"
    configuration.addresses = [
        .init(address: "10.8.0.2", prefixLength: 24, gateway: "10.8.0.1", isIPv6: false),
        .init(address: "fd00:8::2", prefixLength: 64, gateway: "fd00:8::1", isIPv6: true),
    ]
    configuration.rerouteGatewayIPv4 = true
    configuration.rerouteGatewayIPv6 = true
    configuration.rerouteGatewayFlags = 0x311
    configuration.dns = .init(servers: [
        .init(priority: 0, addresses: [.init(address: "10.8.0.1")]),
        .init(priority: 1, addresses: [.init(address: "fd00:8::1")]),
    ], fromDHCPOptions: true)
    configuration.mtu = 1500
    return configuration
}

final class MappingTests: XCTestCase {
    private func map(_ configuration: TunnelNetworkConfiguration, file: StaticString = #filePath, line: UInt = #line) throws -> MappedNetworkSettings {
        switch NetworkSettingsMapper.map(configuration) {
        case .success(let mapped): return mapped
        case .failure(let failure):
            XCTFail("mapping failed: \(failure)", file: file, line: line)
            throw failure
        }
    }

    private func failure(_ configuration: TunnelNetworkConfiguration) -> TunnelFailure? {
        if case .failure(let failure) = NetworkSettingsMapper.map(configuration) { return failure }
        return nil
    }

    func testTypicalServer() throws {
        let mapped = try map(typicalConfiguration())
        let settings = mapped.settings
        XCTAssertEqual(settings.tunnelRemoteAddress, "192.0.2.1")

        let ipv4 = try XCTUnwrap(settings.ipv4Settings)
        XCTAssertEqual(ipv4.addresses, ["10.8.0.2"])
        XCTAssertEqual(ipv4.subnetMasks, ["255.255.255.0"])
        XCTAssertEqual(ipv4.includedRoutes?.count, 1)
        XCTAssertEqual(ipv4.includedRoutes?.first?.destinationAddress, "0.0.0.0")
        XCTAssertEqual(ipv4.includedRoutes?.first?.destinationSubnetMask, "0.0.0.0")
        XCTAssertNil(ipv4.excludedRoutes)

        let ipv6 = try XCTUnwrap(settings.ipv6Settings)
        XCTAssertEqual(ipv6.addresses, ["fd00:8::2"])
        XCTAssertEqual(ipv6.networkPrefixLengths, [64])
        XCTAssertEqual(ipv6.includedRoutes?.count, 1)
        XCTAssertEqual(ipv6.includedRoutes?.first?.destinationAddress, "::")
        XCTAssertEqual(ipv6.includedRoutes?.first?.destinationNetworkPrefixLength, 0)
        XCTAssertNil(ipv6.excludedRoutes)

        let dns = try XCTUnwrap(settings.dnsSettings)
        XCTAssertFalse(dns is NEDNSOverTLSSettings)
        XCTAssertEqual(dns.servers, ["10.8.0.1", "fd00:8::1"])
        XCTAssertEqual(dns.matchDomains, [""])
        XCTAssertNil(dns.searchDomains)

        XCTAssertEqual(settings.mtu, 1500)
        XCTAssertNil(settings.proxySettings)
        XCTAssertTrue(mapped.blockedFamilies.isEmpty)
        XCTAssertEqual(mapped.notes, [])
    }

    func testSplitTunnelRoutes() throws {
        var configuration = typicalConfiguration()
        configuration.rerouteGatewayIPv4 = false
        configuration.rerouteGatewayIPv6 = false
        configuration.includedRoutes = [
            .init(address: "198.51.100.0", prefixLength: 24, metric: 5, isIPv6: false),
            .init(address: "10.0.0.0", prefixLength: 8, isIPv6: false),
            .init(address: "2001:db8:1::", prefixLength: 48, isIPv6: true),
            .init(address: "not an address", prefixLength: 8, isIPv6: false),
        ]
        configuration.excludedRoutes = [
            .init(address: "198.51.100.128", prefixLength: 25, isIPv6: false),
            .init(address: "2001:db8:1:2::", prefixLength: 64, isIPv6: true),
        ]
        let mapped = try map(configuration)
        let ipv4 = try XCTUnwrap(mapped.settings.ipv4Settings)
        XCTAssertEqual(ipv4.includedRoutes?.map(\.destinationAddress), ["198.51.100.0", "10.0.0.0"])
        XCTAssertEqual(ipv4.includedRoutes?.map(\.destinationSubnetMask), ["255.255.255.0", "255.0.0.0"])
        XCTAssertEqual(ipv4.excludedRoutes?.map(\.destinationAddress), ["198.51.100.128"])
        XCTAssertEqual(ipv4.excludedRoutes?.map(\.destinationSubnetMask), ["255.255.255.128"])
        let ipv6 = try XCTUnwrap(mapped.settings.ipv6Settings)
        XCTAssertEqual(ipv6.includedRoutes?.map(\.destinationAddress), ["2001:db8:1::"])
        XCTAssertEqual(ipv6.includedRoutes?.map(\.destinationNetworkPrefixLength), [48])
        XCTAssertEqual(ipv6.excludedRoutes?.map(\.destinationNetworkPrefixLength), [64])
        XCTAssertTrue(mapped.notes.contains { $0.contains("not an address") })
        // DNS servers without resolve domains take all queries, also without redirect.
        XCTAssertEqual(mapped.settings.dnsSettings?.matchDomains, [""])
    }

    func testRedirectKeepsExcludedRoutes() throws {
        var configuration = typicalConfiguration()
        configuration.includedRoutes = [.init(address: "198.51.100.0", prefixLength: 24, isIPv6: false)]
        configuration.excludedRoutes = [.init(address: "203.0.113.0", prefixLength: 24, isIPv6: false)]
        let ipv4 = try XCTUnwrap(try map(configuration).settings.ipv4Settings)
        XCTAssertEqual(ipv4.includedRoutes?.map(\.destinationAddress), ["0.0.0.0"])
        XCTAssertEqual(ipv4.excludedRoutes?.map(\.destinationAddress), ["203.0.113.0"])
    }

    func testIPv4OnlyServer() throws {
        var configuration = typicalConfiguration()
        configuration.addresses.removeAll { $0.isIPv6 }
        configuration.rerouteGatewayIPv6 = false
        configuration.includedRoutes = [.init(address: "2001:db8::", prefixLength: 32, isIPv6: true)]
        let mapped = try map(configuration)
        XCTAssertNil(mapped.settings.ipv6Settings, "IPv6 stays outside the tunnel")
        XCTAssertTrue(mapped.blockedFamilies.isEmpty)
        XCTAssertTrue(mapped.notes.contains("IPv6 routes ignored: no IPv6 tunnel address"))
    }

    func testBlockedFamilyWithoutAddress() throws {
        var configuration = typicalConfiguration()
        configuration.addresses.removeAll { $0.isIPv6 }
        configuration.rerouteGatewayIPv6 = false
        configuration.allowIPv6 = false
        let mapped = try map(configuration)
        let ipv6 = try XCTUnwrap(mapped.settings.ipv6Settings)
        XCTAssertEqual(ipv6.addresses, [NetworkSettingsMapper.placeholderIPv6Address])
        XCTAssertEqual(ipv6.includedRoutes?.first?.destinationNetworkPrefixLength, 0)
        XCTAssertEqual(mapped.blockedFamilies, BlockedFamilies(ipv4: false, ipv6: true))

        var ipv4Blocked = typicalConfiguration()
        ipv4Blocked.addresses.removeAll { !$0.isIPv6 }
        ipv4Blocked.allowIPv4 = false
        let mapped4 = try map(ipv4Blocked)
        XCTAssertEqual(mapped4.settings.ipv4Settings?.addresses, [NetworkSettingsMapper.placeholderIPv4Address])
        XCTAssertEqual(mapped4.settings.ipv4Settings?.subnetMasks, ["255.255.255.255"])
        XCTAssertEqual(mapped4.blockedFamilies, BlockedFamilies(ipv4: true, ipv6: false))
    }

    func testRedirectedFamilyWithoutAddressIsBlocked() throws {
        var configuration = typicalConfiguration()
        configuration.addresses.removeAll { $0.isIPv6 }
        let mapped = try map(configuration)
        XCTAssertEqual(mapped.blockedFamilies, BlockedFamilies(ipv4: false, ipv6: true))
        XCTAssertNotNil(mapped.settings.ipv6Settings)
    }

    func testAddressOverridesBlock() throws {
        var configuration = typicalConfiguration()
        configuration.allowIPv4 = false
        configuration.allowIPv6 = false
        let mapped = try map(configuration)
        XCTAssertTrue(mapped.blockedFamilies.isEmpty)
        XCTAssertEqual(mapped.settings.ipv4Settings?.addresses, ["10.8.0.2"])
        XCTAssertEqual(mapped.settings.ipv6Settings?.addresses, ["fd00:8::2"])
    }

    func testRefusals() {
        var layer2 = typicalConfiguration()
        layer2.layer = 2
        XCTAssertEqual(failure(layer2)?.reason, .unsupportedServerConfiguration)

        var noAddress = typicalConfiguration()
        noAddress.addresses = []
        XCTAssertEqual(failure(noAddress)?.reason, .unsupportedServerConfiguration)

        var badAddress = typicalConfiguration()
        badAddress.addresses[0].address = "10.8.0.300"
        XCTAssertEqual(failure(badAddress)?.reason, .unsupportedServerConfiguration)

        var badPrefix = typicalConfiguration()
        badPrefix.addresses[1].prefixLength = 129
        XCTAssertEqual(failure(badPrefix)?.reason, .unsupportedServerConfiguration)
    }

    func testMissingRemoteAddressFallsBack() throws {
        var configuration = typicalConfiguration()
        configuration.remoteAddress = nil
        let mapped = try map(configuration)
        XCTAssertEqual(mapped.settings.tunnelRemoteAddress, NetworkSettingsMapper.fallbackRemoteAddress)
        XCTAssertEqual(mapped.notes.count, 1)
    }

    func testNet30Address() throws {
        var configuration = typicalConfiguration()
        configuration.addresses[0] = .init(address: "10.8.0.6", prefixLength: 30, gateway: "10.8.0.5", isIPv6: false, isNet30: true)
        XCTAssertEqual(try map(configuration).settings.ipv4Settings?.subnetMasks, ["255.255.255.252"])
    }

    func testSplitDNS() throws {
        var configuration = typicalConfiguration()
        configuration.rerouteGatewayIPv4 = false
        configuration.rerouteGatewayIPv6 = false
        configuration.dns = .init(servers: [
            .init(priority: 2, addresses: [.init(address: "10.8.0.53")], resolveDomains: ["example.org"]),
            .init(priority: 1, addresses: [.init(address: "10.8.0.1"), .init(address: "10.8.0.1")],
                  resolveDomains: ["example.net", "example.org"]),
        ], searchDomains: ["corp.example.net"])
        let dns = try XCTUnwrap(try map(configuration).settings.dnsSettings)
        XCTAssertEqual(dns.servers, ["10.8.0.1", "10.8.0.53"], "priority order, no duplicates")
        XCTAssertEqual(dns.matchDomains, ["example.net", "example.org"])
        XCTAssertEqual(dns.searchDomains, ["corp.example.net"])

        // With the gateway redirected, all DNS goes through the tunnel.
        configuration.rerouteGatewayIPv4 = true
        XCTAssertEqual(try map(configuration).settings.dnsSettings?.matchDomains, [""])
    }

    func testDNSProtocolsAndPorts() throws {
        var configuration = typicalConfiguration()
        configuration.dns = .init(servers: [
            .init(priority: 0, addresses: [.init(address: "192.0.2.80", port: 443)], transport: .https),
            .init(priority: 1, addresses: [.init(address: "192.0.2.53", port: 853), .init(address: "192.0.2.54", port: 5353)],
                  transport: .tls, serverName: "dns.example.net"),
            .init(priority: 2, addresses: [.init(address: "192.0.2.55")], transport: .plain),
        ])
        let mapped = try map(configuration)
        let tls = try XCTUnwrap(mapped.settings.dnsSettings as? NEDNSOverTLSSettings)
        XCTAssertEqual(tls.servers, ["192.0.2.53"])
        XCTAssertEqual(tls.serverName, "dns.example.net")
        XCTAssertTrue(mapped.notes.contains("DNS over HTTPS servers ignored"))
        XCTAssertTrue(mapped.notes.contains { $0.contains("5353") })

        configuration.dns = .init(servers: [
            .init(addresses: [.init(address: "192.0.2.55", port: 53), .init(address: "192.0.2.56", port: 54)]),
        ])
        XCTAssertEqual(try map(configuration).settings.dnsSettings?.servers, ["192.0.2.55"])

        configuration.dns = .init(servers: [], searchDomains: ["example.net"])
        let empty = try map(configuration)
        XCTAssertNil(empty.settings.dnsSettings)
        XCTAssertFalse(empty.notes.isEmpty)
    }

    func testOptionalParts() throws {
        var configuration = typicalConfiguration()
        configuration.mtu = 0
        configuration.dns = nil
        configuration.winsServers = ["192.0.2.137"]
        let mapped = try map(configuration)
        XCTAssertNil(mapped.settings.mtu)
        XCTAssertNil(mapped.settings.dnsSettings)
        XCTAssertEqual(mapped.notes, ["WINS servers ignored"])
    }

    func testProxies() throws {
        var configuration = typicalConfiguration()
        configuration.httpProxy = .init(host: "proxy.example.net", port: 8080)
        configuration.httpsProxy = .init(host: "proxy.example.net", port: 8443)
        configuration.proxyAutoConfigURL = "http://proxy.example.net/proxy.pac"
        configuration.proxyBypassHosts = ["intranet.example.net"]
        let proxy = try XCTUnwrap(try map(configuration).settings.proxySettings)
        XCTAssertTrue(proxy.httpEnabled)
        XCTAssertEqual(proxy.httpServer?.address, "proxy.example.net")
        XCTAssertEqual(proxy.httpServer?.port, 8080)
        XCTAssertTrue(proxy.httpsEnabled)
        XCTAssertEqual(proxy.httpsServer?.port, 8443)
        XCTAssertTrue(proxy.autoProxyConfigurationEnabled)
        XCTAssertEqual(proxy.proxyAutoConfigurationURL?.absoluteString, "http://proxy.example.net/proxy.pac")
        XCTAssertEqual(proxy.exceptionList, ["intranet.example.net"])

        configuration.httpProxy = nil
        configuration.httpsProxy = nil
        configuration.proxyAutoConfigURL = nil
        XCTAssertNil(try map(configuration).settings.proxySettings, "bypass hosts alone set no proxy")
    }

    func testSubnetMasks() {
        XCTAssertEqual(NetworkSettingsMapper.subnetMask(prefixLength: 0), "0.0.0.0")
        XCTAssertEqual(NetworkSettingsMapper.subnetMask(prefixLength: 1), "128.0.0.0")
        XCTAssertEqual(NetworkSettingsMapper.subnetMask(prefixLength: 23), "255.255.254.0")
        XCTAssertEqual(NetworkSettingsMapper.subnetMask(prefixLength: 32), "255.255.255.255")
    }
}

final class SettingsConversionTests: XCTestCase {
    func testTypicalBridgeSettings() {
        XCTAssertEqual(TunnelNetworkConfiguration(TestSettings.typical()), typicalConfiguration())
    }

    func testEveryField() {
        let c = TunnelNetworkConfiguration(TestSettings.full())
        XCTAssertEqual(c.remoteAddress, "2001:db8::1")
        XCTAssertTrue(c.remoteAddressIsIPv6)
        XCTAssertEqual(c.layer, 2)
        XCTAssertEqual(c.addresses, [
            .init(address: "10.8.0.6", prefixLength: 30, gateway: "10.8.0.5", isIPv6: false, isNet30: true),
            .init(address: "2001:db8:8::6", prefixLength: 112, gateway: nil, isIPv6: true, isNet30: false),
        ])
        XCTAssertEqual(c.defaultRouteMetric, 7)
        XCTAssertTrue(c.rerouteGatewayIPv4)
        XCTAssertFalse(c.rerouteGatewayIPv6)
        XCTAssertEqual(c.rerouteGatewayFlags, 0x81)
        XCTAssertEqual(c.includedRoutes, [
            .init(address: "198.51.100.0", prefixLength: 24, metric: 5, isIPv6: false),
            .init(address: "2001:db8:1::", prefixLength: 48, metric: -1, isIPv6: true),
        ])
        XCTAssertEqual(c.excludedRoutes, [.init(address: "203.0.113.0", prefixLength: 25, metric: -1, isIPv6: false)])
        XCTAssertEqual(c.dns, .init(servers: [
            .init(priority: 3, addresses: [.init(address: "192.0.2.53", port: 853)], resolveDomains: ["example.net", "example.org"],
                  security: .yes, transport: .tls, serverName: "dns.example.net"),
            .init(priority: 4, addresses: [.init(address: "192.0.2.54", port: 443)], security: .optional, transport: .https),
            .init(priority: 5, addresses: [.init(address: "192.0.2.55")], security: .no, transport: .plain),
        ], searchDomains: ["corp.example.net"], fromDHCPOptions: false))
        XCTAssertEqual(c.mtu, 1400)
        XCTAssertEqual(c.sessionName, "session")
        XCTAssertFalse(c.allowIPv4)
        XCTAssertFalse(c.allowIPv6)
        XCTAssertFalse(c.allowLocalDNS)
        XCTAssertEqual(c.proxyBypassHosts, ["intranet.example.net"])
        XCTAssertEqual(c.proxyAutoConfigURL, "http://proxy.example.net/proxy.pac")
        XCTAssertEqual(c.httpProxy, .init(host: "proxy.example.net", port: 8080))
        XCTAssertEqual(c.httpsProxy, .init(host: "proxy.example.net", port: 8443))
        XCTAssertEqual(c.winsServers, ["192.0.2.137"])
    }

    func testBridgeDefaults() {
        let c = TunnelNetworkConfiguration(TestSettings.typical())
        XCTAssertEqual(c.defaultRouteMetric, -1)
        XCTAssertEqual(c.layer, 3)
        XCTAssertTrue(c.allowIPv4 && c.allowIPv6 && c.allowLocalDNS)
        XCTAssertNil(c.httpProxy)
    }
}

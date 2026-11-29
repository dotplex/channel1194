// The configuration the server pushed for one session, as the core reports it through
// its tun-builder calls. Immutable; handed to the delegate when the core asks to
// establish the tunnel.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// An address assigned to the tunnel interface.
NS_SWIFT_NAME(TunnelAddress)
NS_SWIFT_SENDABLE
@interface BRTunnelAddress : NSObject
@property (nonatomic, readonly, copy) NSString *address;
@property (nonatomic, readonly) NSInteger prefixLength;
/// The gateway for this address, or nil.
@property (nonatomic, readonly, copy, nullable) NSString *gateway;
@property (nonatomic, readonly, getter=isIPv6) BOOL ipv6;
/// The address comes from a net30 topology.
@property (nonatomic, readonly, getter=isNet30) BOOL net30;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

/// A route to include in or exclude from the tunnel.
NS_SWIFT_NAME(TunnelRoute)
NS_SWIFT_SENDABLE
@interface BRTunnelRoute : NSObject
@property (nonatomic, readonly, copy) NSString *address;
@property (nonatomic, readonly) NSInteger prefixLength;
/// The route metric, or -1 if not set.
@property (nonatomic, readonly) NSInteger metric;
@property (nonatomic, readonly, getter=isIPv6) BOOL ipv6;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

/// Redirect-gateway flags as the core reports them.
typedef NS_OPTIONS(uint32_t, BRRedirectGatewayFlags) {
    BRRedirectGatewayFlagEnable = 1u << 0,
    BRRedirectGatewayFlagRerouteGateway = 1u << 1,
    BRRedirectGatewayFlagLocal = 1u << 2,
    BRRedirectGatewayFlagAutoLocal = 1u << 3,
    BRRedirectGatewayFlagDef1 = 1u << 4,
    BRRedirectGatewayFlagBypassDHCP = 1u << 5,
    BRRedirectGatewayFlagBypassDNS = 1u << 6,
    BRRedirectGatewayFlagBlockLocal = 1u << 7,
    BRRedirectGatewayFlagIPv4 = 1u << 8,
    BRRedirectGatewayFlagIPv6 = 1u << 9,
    BRRedirectGatewayFlagEmulateExcludeRoutes = 1u << 16,
} NS_SWIFT_NAME(RedirectGatewayFlags);

/// DNSSEC setting of a DNS server.
typedef NS_ENUM(NSInteger, BRDNSSecurity) {
    BRDNSSecurityUnset = 0,
    BRDNSSecurityNo,
    BRDNSSecurityYes,
    BRDNSSecurityOptional,
} NS_SWIFT_NAME(DNSSecurity);

/// Transport of a DNS server.
typedef NS_ENUM(NSInteger, BRDNSTransport) {
    BRDNSTransportUnset = 0,
    BRDNSTransportPlain,
    BRDNSTransportHTTPS,
    BRDNSTransportTLS,
} NS_SWIFT_NAME(DNSTransport);

/// One address of a DNS server.
NS_SWIFT_NAME(DNSServerAddress)
NS_SWIFT_SENDABLE
@interface BRDNSServerAddress : NSObject
@property (nonatomic, readonly, copy) NSString *address;
/// The port, or 0 for the default.
@property (nonatomic, readonly) NSInteger port;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

/// A DNS server with its settings.
NS_SWIFT_NAME(DNSServer)
NS_SWIFT_SENDABLE
@interface BRDNSServer : NSObject
/// The priority given by the server; lower values come first.
@property (nonatomic, readonly) NSInteger priority;
@property (nonatomic, readonly, copy) NSArray<BRDNSServerAddress *> *addresses;
/// Domains this server resolves; empty means all.
@property (nonatomic, readonly, copy) NSArray<NSString *> *resolveDomains;
@property (nonatomic, readonly) BRDNSSecurity security;
@property (nonatomic, readonly) BRDNSTransport transport;
/// Server name for DNS over TLS or HTTPS; may be empty.
@property (nonatomic, readonly, copy) NSString *serverName;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

/// DNS settings.
NS_SWIFT_NAME(DNSSettings)
NS_SWIFT_SENDABLE
@interface BRDNSSettings : NSObject
/// Servers ordered by priority.
@property (nonatomic, readonly, copy) NSArray<BRDNSServer *> *servers;
@property (nonatomic, readonly, copy) NSArray<NSString *> *searchDomains;
/// The settings come from --dhcp-option rather than --dns.
@property (nonatomic, readonly, getter=isFromDHCPOptions) BOOL fromDHCPOptions;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

/// A proxy server.
NS_SWIFT_NAME(ProxyServer)
NS_SWIFT_SENDABLE
@interface BRProxyServer : NSObject
@property (nonatomic, readonly, copy) NSString *host;
@property (nonatomic, readonly) NSInteger port;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

/// Everything the core reported for one session.
NS_SWIFT_NAME(TunnelSettings)
NS_SWIFT_SENDABLE
@interface BRTunnelSettings : NSObject

/// The server address the transport is connected to, or nil.
@property (nonatomic, readonly, copy, nullable) NSString *remoteAddress;
@property (nonatomic, readonly, getter=isRemoteAddressIPv6) BOOL remoteAddressIPv6;
/// The tunnel layer: 3 (IP) or 2 (Ethernet).
@property (nonatomic, readonly) NSInteger layer;
@property (nonatomic, readonly, copy) NSArray<BRTunnelAddress *> *addresses;
/// The default route metric, or -1 if not set.
@property (nonatomic, readonly) NSInteger defaultRouteMetric;
/// All IPv4 traffic goes through the tunnel.
@property (nonatomic, readonly) BOOL rerouteGatewayIPv4;
/// All IPv6 traffic goes through the tunnel.
@property (nonatomic, readonly) BOOL rerouteGatewayIPv6;
@property (nonatomic, readonly) BRRedirectGatewayFlags rerouteGatewayFlags;
@property (nonatomic, readonly, copy) NSArray<BRTunnelRoute *> *includedRoutes;
@property (nonatomic, readonly, copy) NSArray<BRTunnelRoute *> *excludedRoutes;
/// DNS settings, or nil if the server pushed none.
@property (nonatomic, readonly, nullable) BRDNSSettings *dns;
/// The tunnel MTU, or 0 if not set.
@property (nonatomic, readonly) NSInteger mtu;
@property (nonatomic, readonly, copy) NSString *sessionName;
/// IPv4 traffic is allowed (false when the profile blocks it).
@property (nonatomic, readonly) BOOL allowIPv4;
/// IPv6 traffic is allowed (false when the profile blocks it).
@property (nonatomic, readonly) BOOL allowIPv6;
/// DNS to local resolvers outside the tunnel is allowed.
@property (nonatomic, readonly) BOOL allowLocalDNS;
@property (nonatomic, readonly, copy) NSArray<NSString *> *proxyBypassHosts;
@property (nonatomic, readonly, copy, nullable) NSString *proxyAutoConfigURL;
@property (nonatomic, readonly, nullable) BRProxyServer *httpProxy;
@property (nonatomic, readonly, nullable) BRProxyServer *httpsProxy;
@property (nonatomic, readonly, copy) NSArray<NSString *> *winsServers;

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END

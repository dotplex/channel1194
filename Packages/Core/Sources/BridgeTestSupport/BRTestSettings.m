#import "BRTestSettings.h"

#import "BRInternal.h"

#if !__has_feature(objc_arc)
#error "Compile with ARC"
#endif

@implementation BRTestSettings

+ (BRTunnelSettings *)typicalSettings
{
    BRTunnelSettingsBuilder *b = [[BRTunnelSettingsBuilder alloc] init];
    b.remoteAddress = @"192.0.2.1";
    [b.addresses addObject:[[BRTunnelAddress alloc] initWithAddress:@"10.8.0.2" prefixLength:24 gateway:@"10.8.0.1" ipv6:NO net30:NO]];
    [b.addresses addObject:[[BRTunnelAddress alloc] initWithAddress:@"fd00:8::2" prefixLength:64 gateway:@"fd00:8::1" ipv6:YES net30:NO]];
    b.rerouteGatewayIPv4 = YES;
    b.rerouteGatewayIPv6 = YES;
    b.rerouteGatewayFlags = BRRedirectGatewayFlagEnable | BRRedirectGatewayFlagDef1 | BRRedirectGatewayFlagIPv4 | BRRedirectGatewayFlagIPv6;
    BRDNSServer *first = [[BRDNSServer alloc] initWithPriority:0
                                                     addresses:@[ [[BRDNSServerAddress alloc] initWithAddress:@"10.8.0.1" port:0] ]
                                                resolveDomains:@[]
                                                      security:BRDNSSecurityUnset
                                                     transport:BRDNSTransportUnset
                                                    serverName:@""];
    BRDNSServer *second = [[BRDNSServer alloc] initWithPriority:1
                                                      addresses:@[ [[BRDNSServerAddress alloc] initWithAddress:@"fd00:8::1" port:0] ]
                                                 resolveDomains:@[]
                                                       security:BRDNSSecurityUnset
                                                      transport:BRDNSTransportUnset
                                                     serverName:@""];
    b.dns = [[BRDNSSettings alloc] initWithServers:@[ first, second ] searchDomains:@[] fromDHCPOptions:YES];
    b.mtu = 1500;
    return [b build];
}

+ (BRTunnelSettings *)fullSettings
{
    BRTunnelSettingsBuilder *b = [[BRTunnelSettingsBuilder alloc] init];
    b.remoteAddress = @"2001:db8::1";
    b.remoteAddressIPv6 = YES;
    b.layer = 2;
    [b.addresses addObject:[[BRTunnelAddress alloc] initWithAddress:@"10.8.0.6" prefixLength:30 gateway:@"10.8.0.5" ipv6:NO net30:YES]];
    [b.addresses addObject:[[BRTunnelAddress alloc] initWithAddress:@"2001:db8:8::6" prefixLength:112 gateway:nil ipv6:YES net30:NO]];
    b.defaultRouteMetric = 7;
    b.rerouteGatewayIPv4 = YES;
    b.rerouteGatewayIPv6 = NO;
    b.rerouteGatewayFlags = BRRedirectGatewayFlagEnable | BRRedirectGatewayFlagBlockLocal;
    [b.includedRoutes addObject:[[BRTunnelRoute alloc] initWithAddress:@"198.51.100.0" prefixLength:24 metric:5 ipv6:NO]];
    [b.includedRoutes addObject:[[BRTunnelRoute alloc] initWithAddress:@"2001:db8:1::" prefixLength:48 metric:-1 ipv6:YES]];
    [b.excludedRoutes addObject:[[BRTunnelRoute alloc] initWithAddress:@"203.0.113.0" prefixLength:25 metric:-1 ipv6:NO]];
    BRDNSServer *server = [[BRDNSServer alloc] initWithPriority:3
                                                      addresses:@[ [[BRDNSServerAddress alloc] initWithAddress:@"192.0.2.53" port:853] ]
                                                 resolveDomains:@[ @"example.net", @"example.org" ]
                                                       security:BRDNSSecurityYes
                                                      transport:BRDNSTransportTLS
                                                     serverName:@"dns.example.net"];
    BRDNSServer *secure = [[BRDNSServer alloc] initWithPriority:4
                                                      addresses:@[ [[BRDNSServerAddress alloc] initWithAddress:@"192.0.2.54" port:443] ]
                                                 resolveDomains:@[]
                                                       security:BRDNSSecurityOptional
                                                      transport:BRDNSTransportHTTPS
                                                     serverName:@""];
    BRDNSServer *plain = [[BRDNSServer alloc] initWithPriority:5
                                                     addresses:@[ [[BRDNSServerAddress alloc] initWithAddress:@"192.0.2.55" port:0] ]
                                                resolveDomains:@[]
                                                      security:BRDNSSecurityNo
                                                     transport:BRDNSTransportPlain
                                                    serverName:@""];
    b.dns = [[BRDNSSettings alloc] initWithServers:@[ server, secure, plain ] searchDomains:@[ @"corp.example.net" ] fromDHCPOptions:NO];
    b.mtu = 1400;
    b.sessionName = @"session";
    b.allowIPv4 = NO;
    b.allowIPv6 = NO;
    b.allowLocalDNS = NO;
    [b.proxyBypassHosts addObject:@"intranet.example.net"];
    b.proxyAutoConfigURL = @"http://proxy.example.net/proxy.pac";
    b.httpProxy = [[BRProxyServer alloc] initWithHost:@"proxy.example.net" port:8080];
    b.httpsProxy = [[BRProxyServer alloc] initWithHost:@"proxy.example.net" port:8443];
    [b.winsServers addObject:@"192.0.2.137"];
    return [b build];
}

@end

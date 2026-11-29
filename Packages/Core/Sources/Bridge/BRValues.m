// Value objects of the bridge.

#import "BRInternal.h"

#if !__has_feature(objc_arc)
#error "Compile with ARC"
#endif

@implementation BRTunnelEvent
- (instancetype)initWithName:(NSString *)name info:(NSString *)info error:(BOOL)error fatal:(BOOL)fatal
{
    if ((self = [super init])) {
        _name = [name copy];
        _info = [info copy];
        _error = error;
        _fatal = fatal;
    }
    return self;
}
- (NSString *)description
{
    return [NSString stringWithFormat:@"%@%@%@%@", _name, _info.length ? @" " : @"", _info,
                                      _fatal ? @" (fatal)" : (_error ? @" (error)" : @"")];
}
@end

@implementation BRTunnelSessionStatus
- (instancetype)initWithError:(BOOL)error status:(NSString *)status message:(NSString *)message
{
    if ((self = [super init])) {
        _error = error;
        _status = [status copy];
        _message = [message copy];
    }
    return self;
}
@end

@implementation BRTransportStatistics
- (instancetype)initWithBytesIn:(int64_t)bytesIn
                       bytesOut:(int64_t)bytesOut
                      packetsIn:(int64_t)packetsIn
                     packetsOut:(int64_t)packetsOut
     millisecondsSinceLastPacket:(int32_t)milliseconds
                   droppedToCore:(uint64_t)droppedToCore
                 droppedFromCore:(uint64_t)droppedFromCore
{
    if ((self = [super init])) {
        _bytesIn = bytesIn;
        _bytesOut = bytesOut;
        _packetsIn = packetsIn;
        _packetsOut = packetsOut;
        _millisecondsSinceLastPacketReceived = milliseconds;
        _droppedPacketsToCore = droppedToCore;
        _droppedPacketsFromCore = droppedFromCore;
    }
    return self;
}
@end

@implementation BRConnectionInfo
- (instancetype)initWithUser:(NSString *)user
                  serverHost:(NSString *)serverHost
                  serverPort:(NSString *)serverPort
              serverProtocol:(NSString *)serverProtocol
               serverAddress:(NSString *)serverAddress
           tunnelAddressIPv4:(NSString *)tunnelAddressIPv4
           tunnelAddressIPv6:(NSString *)tunnelAddressIPv6
                 gatewayIPv4:(NSString *)gatewayIPv4
                 gatewayIPv6:(NSString *)gatewayIPv6
                         mtu:(NSString *)mtu
               clientAddress:(NSString *)clientAddress
{
    if ((self = [super init])) {
        _user = [user copy];
        _serverHost = [serverHost copy];
        _serverPort = [serverPort copy];
        _serverProtocol = [serverProtocol copy];
        _serverAddress = [serverAddress copy];
        _tunnelAddressIPv4 = [tunnelAddressIPv4 copy];
        _tunnelAddressIPv6 = [tunnelAddressIPv6 copy];
        _gatewayIPv4 = [gatewayIPv4 copy];
        _gatewayIPv6 = [gatewayIPv6 copy];
        _mtu = [mtu copy];
        _clientAddress = [clientAddress copy];
    }
    return self;
}
@end

@implementation BRTunnelAddress
- (instancetype)initWithAddress:(NSString *)address
                   prefixLength:(NSInteger)prefixLength
                        gateway:(NSString *)gateway
                           ipv6:(BOOL)ipv6
                          net30:(BOOL)net30
{
    if ((self = [super init])) {
        _address = [address copy];
        _prefixLength = prefixLength;
        _gateway = [gateway copy];
        _ipv6 = ipv6;
        _net30 = net30;
    }
    return self;
}
@end

@implementation BRTunnelRoute
- (instancetype)initWithAddress:(NSString *)address prefixLength:(NSInteger)prefixLength metric:(NSInteger)metric ipv6:(BOOL)ipv6
{
    if ((self = [super init])) {
        _address = [address copy];
        _prefixLength = prefixLength;
        _metric = metric;
        _ipv6 = ipv6;
    }
    return self;
}
@end

@implementation BRDNSServerAddress
- (instancetype)initWithAddress:(NSString *)address port:(NSInteger)port
{
    if ((self = [super init])) {
        _address = [address copy];
        _port = port;
    }
    return self;
}
@end

@implementation BRDNSServer
- (instancetype)initWithPriority:(NSInteger)priority
                       addresses:(NSArray<BRDNSServerAddress *> *)addresses
                  resolveDomains:(NSArray<NSString *> *)resolveDomains
                        security:(BRDNSSecurity)security
                       transport:(BRDNSTransport)transport
                      serverName:(NSString *)serverName
{
    if ((self = [super init])) {
        _priority = priority;
        _addresses = [addresses copy];
        _resolveDomains = [resolveDomains copy];
        _security = security;
        _transport = transport;
        _serverName = [serverName copy];
    }
    return self;
}
@end

@implementation BRDNSSettings
- (instancetype)initWithServers:(NSArray<BRDNSServer *> *)servers
                  searchDomains:(NSArray<NSString *> *)searchDomains
                fromDHCPOptions:(BOOL)fromDHCPOptions
{
    if ((self = [super init])) {
        _servers = [servers copy];
        _searchDomains = [searchDomains copy];
        _fromDHCPOptions = fromDHCPOptions;
    }
    return self;
}
@end

@implementation BRProxyServer
- (instancetype)initWithHost:(NSString *)host port:(NSInteger)port
{
    if ((self = [super init])) {
        _host = [host copy];
        _port = port;
    }
    return self;
}
@end

@interface BRTunnelSettings ()
- (instancetype)initWithBuilder:(BRTunnelSettingsBuilder *)builder;
@end

@implementation BRTunnelSettings
- (instancetype)initWithBuilder:(BRTunnelSettingsBuilder *)b
{
    if ((self = [super init])) {
        _remoteAddress = [b.remoteAddress copy];
        _remoteAddressIPv6 = b.remoteAddressIPv6;
        _layer = b.layer;
        _addresses = [b.addresses copy];
        _defaultRouteMetric = b.defaultRouteMetric;
        _rerouteGatewayIPv4 = b.rerouteGatewayIPv4;
        _rerouteGatewayIPv6 = b.rerouteGatewayIPv6;
        _rerouteGatewayFlags = b.rerouteGatewayFlags;
        _includedRoutes = [b.includedRoutes copy];
        _excludedRoutes = [b.excludedRoutes copy];
        _dns = b.dns;
        _mtu = b.mtu;
        _sessionName = [b.sessionName copy];
        _allowIPv4 = b.allowIPv4;
        _allowIPv6 = b.allowIPv6;
        _allowLocalDNS = b.allowLocalDNS;
        _proxyBypassHosts = [b.proxyBypassHosts copy];
        _proxyAutoConfigURL = [b.proxyAutoConfigURL copy];
        _httpProxy = b.httpProxy;
        _httpsProxy = b.httpsProxy;
        _winsServers = [b.winsServers copy];
    }
    return self;
}
@end

@implementation BRTunnelSettingsBuilder
- (instancetype)init
{
    if ((self = [super init])) {
        _layer = 3;
        _addresses = [NSMutableArray array];
        _defaultRouteMetric = -1;
        _includedRoutes = [NSMutableArray array];
        _excludedRoutes = [NSMutableArray array];
        _sessionName = @"";
        _allowIPv4 = YES;
        _allowIPv6 = YES;
        _allowLocalDNS = YES;
        _proxyBypassHosts = [NSMutableArray array];
        _winsServers = [NSMutableArray array];
    }
    return self;
}
- (BRTunnelSettings *)build
{
    return [[BRTunnelSettings alloc] initWithBuilder:self];
}
@end

@implementation BRProfileServerEntry
- (instancetype)initWithServer:(NSString *)server friendlyName:(NSString *)friendlyName
{
    if ((self = [super init])) {
        _server = [server copy];
        _friendlyName = [friendlyName copy];
    }
    return self;
}
@end

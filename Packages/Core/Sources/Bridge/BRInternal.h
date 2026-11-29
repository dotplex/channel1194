// Internal initialisers of the bridge's value objects. Not part of the public interface.

#import <Foundation/Foundation.h>

#import "BRProfileEvaluation.h"
#import "BRTunnelSettings.h"
#import "BRTunnelValues.h"

NS_ASSUME_NONNULL_BEGIN

@interface BRTunnelEvent ()
- (instancetype)initWithName:(NSString *)name info:(NSString *)info error:(BOOL)error fatal:(BOOL)fatal;
@end

@interface BRTunnelSessionStatus ()
- (instancetype)initWithError:(BOOL)error status:(NSString *)status message:(NSString *)message;
@end

@interface BRTransportStatistics ()
- (instancetype)initWithBytesIn:(int64_t)bytesIn
                       bytesOut:(int64_t)bytesOut
                      packetsIn:(int64_t)packetsIn
                     packetsOut:(int64_t)packetsOut
     millisecondsSinceLastPacket:(int32_t)milliseconds
                   droppedToCore:(uint64_t)droppedToCore
                 droppedFromCore:(uint64_t)droppedFromCore;
@end

@interface BRConnectionInfo ()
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
               clientAddress:(NSString *)clientAddress;
@end

@interface BRTunnelAddress ()
- (instancetype)initWithAddress:(NSString *)address
                   prefixLength:(NSInteger)prefixLength
                        gateway:(nullable NSString *)gateway
                           ipv6:(BOOL)ipv6
                          net30:(BOOL)net30;
@end

@interface BRTunnelRoute ()
- (instancetype)initWithAddress:(NSString *)address prefixLength:(NSInteger)prefixLength metric:(NSInteger)metric ipv6:(BOOL)ipv6;
@end

@interface BRDNSServerAddress ()
- (instancetype)initWithAddress:(NSString *)address port:(NSInteger)port;
@end

@interface BRDNSServer ()
- (instancetype)initWithPriority:(NSInteger)priority
                       addresses:(NSArray<BRDNSServerAddress *> *)addresses
                  resolveDomains:(NSArray<NSString *> *)resolveDomains
                        security:(BRDNSSecurity)security
                       transport:(BRDNSTransport)transport
                      serverName:(NSString *)serverName;
@end

@interface BRDNSSettings ()
- (instancetype)initWithServers:(NSArray<BRDNSServer *> *)servers
                  searchDomains:(NSArray<NSString *> *)searchDomains
                fromDHCPOptions:(BOOL)fromDHCPOptions;
@end

@interface BRProxyServer ()
- (instancetype)initWithHost:(NSString *)host port:(NSInteger)port;
@end

/// Mutable builder for BRTunnelSettings, filled by the core's tun-builder calls.
@interface BRTunnelSettingsBuilder : NSObject
@property (nonatomic, copy, nullable) NSString *remoteAddress;
@property (nonatomic) BOOL remoteAddressIPv6;
@property (nonatomic) NSInteger layer;
@property (nonatomic, readonly) NSMutableArray<BRTunnelAddress *> *addresses;
@property (nonatomic) NSInteger defaultRouteMetric;
@property (nonatomic) BOOL rerouteGatewayIPv4;
@property (nonatomic) BOOL rerouteGatewayIPv6;
@property (nonatomic) BRRedirectGatewayFlags rerouteGatewayFlags;
@property (nonatomic, readonly) NSMutableArray<BRTunnelRoute *> *includedRoutes;
@property (nonatomic, readonly) NSMutableArray<BRTunnelRoute *> *excludedRoutes;
@property (nonatomic, nullable) BRDNSSettings *dns;
@property (nonatomic) NSInteger mtu;
@property (nonatomic, copy) NSString *sessionName;
@property (nonatomic) BOOL allowIPv4;
@property (nonatomic) BOOL allowIPv6;
@property (nonatomic) BOOL allowLocalDNS;
@property (nonatomic, readonly) NSMutableArray<NSString *> *proxyBypassHosts;
@property (nonatomic, copy, nullable) NSString *proxyAutoConfigURL;
@property (nonatomic, nullable) BRProxyServer *httpProxy;
@property (nonatomic, nullable) BRProxyServer *httpsProxy;
@property (nonatomic, readonly) NSMutableArray<NSString *> *winsServers;
- (BRTunnelSettings *)build;
@end

@interface BRProfileServerEntry ()
- (instancetype)initWithServer:(NSString *)server friendlyName:(NSString *)friendlyName;
@end

@interface BRProfileEvaluation ()
- (instancetype)initWithError:(BOOL)error
                      message:(NSString *)message
                  profileName:(NSString *)profileName
                 friendlyName:(NSString *)friendlyName
           userLockedUsername:(NSString *)userLockedUsername
                    autologin:(BOOL)autologin
                  externalPKI:(BOOL)externalPKI
   privateKeyPasswordRequired:(BOOL)privateKeyPasswordRequired
            allowPasswordSave:(BOOL)allowPasswordSave
              staticChallenge:(NSString *)staticChallenge
          staticChallengeEcho:(BOOL)staticChallengeEcho
                   remoteHost:(NSString *)remoteHost
                   remotePort:(NSString *)remotePort
               remoteProtocol:(NSString *)remoteProtocol
                      servers:(NSArray<BRProfileServerEntry *> *)servers
         certificateNotBefore:(nullable NSDate *)certificateNotBefore
          certificateNotAfter:(nullable NSDate *)certificateNotAfter
           unusableDirectives:(NSArray<NSString *> *)unusableDirectives;
@end

NS_ASSUME_NONNULL_END

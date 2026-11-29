// Test only: Bridge settings objects built through the bridge's internal builder, which
// Swift cannot reach.

#import <Foundation/Foundation.h>

#import "BRTunnelSettings.h"

NS_ASSUME_NONNULL_BEGIN

NS_SWIFT_NAME(TestSettings)
@interface BRTestSettings : NSObject

/// Redirect-gateway for both families, one IPv4 and one IPv6 address with gateways, two
/// DNS servers, MTU 1500. Defaults everywhere else.
+ (BRTunnelSettings *)typicalSettings NS_SWIFT_NAME(typical());

/// Every field set to a value other than its default.
+ (BRTunnelSettings *)fullSettings NS_SWIFT_NAME(full());

@end

NS_ASSUME_NONNULL_END

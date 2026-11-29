#import "BRTunnelConfiguration.h"

#if !__has_feature(objc_arc)
#error "Compile with ARC"
#endif

@implementation BRTunnelConfiguration

- (instancetype)initWithProfile:(NSString *)profile
{
    if ((self = [super init])) {
        _profile = [profile copy];
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone
{
    BRTunnelConfiguration *copy = [[BRTunnelConfiguration allocWithZone:zone] initWithProfile:_profile];
    copy.username = _username;
    copy.password = _password;
    copy.staticChallengeResponse = _staticChallengeResponse;
    copy.privateKeyPassword = _privateKeyPassword;
    copy.connectionTimeout = _connectionTimeout;
    copy.compressionMode = _compressionMode;
    copy.minimumTLSVersion = _minimumTLSVersion;
    copy.transportIPVersion = _transportIPVersion;
    copy.allowNonPreferredDataCiphers = _allowNonPreferredDataCiphers;
    copy.guiVersion = _guiVersion;
    copy.hardwareAddressOverride = _hardwareAddressOverride;
    return copy;
}

@end

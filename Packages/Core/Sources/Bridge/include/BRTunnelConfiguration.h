// What a tunnel client needs to connect: the profile, credentials and a few overrides.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Compression mode. The default leaves the core's default (no compression, stubs only).
typedef NS_ENUM(NSInteger, BRCompressionMode) {
    BRCompressionModeDefault = 0,
    BRCompressionModeNo,
    BRCompressionModeYes,
    BRCompressionModeAsymmetric,
} NS_SWIFT_NAME(CompressionMode);

/// Override for the minimum TLS version. It only raises the profile's minimum,
/// except for `disabled`, which removes any minimum.
typedef NS_ENUM(NSInteger, BRTLSVersionMinimum) {
    BRTLSVersionMinimumDefault = 0,
    BRTLSVersionMinimumDisabled,
    BRTLSVersionMinimumTLS1_0,
    BRTLSVersionMinimumTLS1_1,
    BRTLSVersionMinimumTLS1_2,
    BRTLSVersionMinimumTLS1_3,
} NS_SWIFT_NAME(TLSVersionMinimum);

/// Address family of the transport connection to the server.
typedef NS_ENUM(NSInteger, BRTransportIPVersion) {
    BRTransportIPVersionDefault = 0,
    BRTransportIPVersionIPv4,
    BRTransportIPVersionIPv6,
} NS_SWIFT_NAME(TransportIPVersion);

/// Settings for one session. A plain mutable value; the client copies it.
NS_SWIFT_NAME(TunnelConfiguration)
@interface BRTunnelConfiguration : NSObject <NSCopying>

/// The profile text (an .ovpn file's content, with inline certificates and keys).
@property (nonatomic, copy) NSString *profile;
/// User name for profiles that need one, or nil.
@property (nonatomic, copy, nullable) NSString *username;
/// Password for profiles that need one, or nil.
@property (nonatomic, copy, nullable) NSString *password;
/// The answer to the profile's static challenge, or nil.
@property (nonatomic, copy, nullable) NSString *staticChallengeResponse;
/// Password of an encrypted private key, or nil.
@property (nonatomic, copy, nullable) NSString *privateKeyPassword;
/// Seconds until the core gives up connecting; 0 makes it retry without limit.
@property (nonatomic) NSInteger connectionTimeout;
@property (nonatomic) BRCompressionMode compressionMode;
@property (nonatomic) BRTLSVersionMinimum minimumTLSVersion;
@property (nonatomic) BRTransportIPVersion transportIPVersion;
/// Also offers the CBC data-channel ciphers with HMAC (AES-128/192/256-CBC); without it
/// only AEAD ciphers are offered. Default NO.
@property (nonatomic) BOOL allowNonPreferredDataCiphers;
/// Sent to every server as IV_GUI_VER, with or without push-peer-info in the profile;
/// nil sends none.
@property (nonatomic, copy, nullable) NSString *guiVersion;
/// Replaces the IV_HWADDR value the core would report (on Apple TV and iPhone the
/// device's vendor identifier, on the Mac a hardware address); nil keeps the core's value.
@property (nonatomic, copy, nullable) NSString *hardwareAddressOverride;

- (instancetype)initWithProfile:(NSString *)profile NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END

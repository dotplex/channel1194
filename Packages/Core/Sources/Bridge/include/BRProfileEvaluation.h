// Reading a profile without connecting, to learn which credentials it needs.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// A user-selectable server listed in the profile.
NS_SWIFT_NAME(ProfileServerEntry)
NS_SWIFT_SENDABLE
@interface BRProfileServerEntry : NSObject
@property (nonatomic, readonly, copy) NSString *server;
@property (nonatomic, readonly, copy) NSString *friendlyName;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

/// The result of reading a profile. Strings are empty when the profile does not set them.
NS_SWIFT_NAME(ProfileEvaluation)
NS_SWIFT_SENDABLE
@interface BRProfileEvaluation : NSObject

/// Reads `profile` and reports what it needs. Safe to call from any thread.
+ (BRProfileEvaluation *)evaluateProfile:(NSString *)profile NS_SWIFT_NAME(evaluate(profile:));

/// The profile could not be read; `message` says why.
@property (nonatomic, readonly, getter=isError) BOOL error;
@property (nonatomic, readonly, copy) NSString *message;
@property (nonatomic, readonly, copy) NSString *profileName;
@property (nonatomic, readonly, copy) NSString *friendlyName;
/// The user name the profile is locked to, if any.
@property (nonatomic, readonly, copy) NSString *userLockedUsername;
/// No user name or password is needed.
@property (nonatomic, readonly, getter=isAutologin) BOOL autologin;
/// The profile has no client certificate or key and expects external PKI.
@property (nonatomic, readonly) BOOL externalPKI;
@property (nonatomic, readonly) BOOL privateKeyPasswordRequired;
@property (nonatomic, readonly) BOOL allowPasswordSave;
/// Text of a static challenge to show the user; empty if none.
@property (nonatomic, readonly, copy) NSString *staticChallenge;
/// The answer to the static challenge may be shown while typed.
@property (nonatomic, readonly) BOOL staticChallengeEcho;
/// The first remote in the profile.
@property (nonatomic, readonly, copy) NSString *remoteHost;
@property (nonatomic, readonly, copy) NSString *remotePort;
@property (nonatomic, readonly, copy) NSString *remoteProtocol;
/// Servers listed for selection by the user (not the profile's remote list,
/// which the core does not report).
@property (nonatomic, readonly, copy) NSArray<BRProfileServerEntry *> *servers;
/// The validity of the profile's inline client certificate, the first certificate in its
/// `cert` block. Both are nil when the profile has no such block or it cannot be read.
@property (nonatomic, readonly, copy, nullable) NSDate *certificateNotBefore;
@property (nonatomic, readonly, copy, nullable) NSDate *certificateNotAfter;
/// The names of the profile's directives that the core does not use and on which it would
/// end a connect, in the order they first appear, each once; never their arguments. Empty
/// when there are none, and when the profile cannot be read or uses external PKI.
@property (nonatomic, readonly, copy) NSArray<NSString *> *unusableDirectives;

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END

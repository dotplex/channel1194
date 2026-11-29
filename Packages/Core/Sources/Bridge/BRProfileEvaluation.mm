#import "BRProfileEvaluation.h"

#import "BRInternal.h"
#import "BRTunnelConfiguration.h"
#include "BridgeClient.hpp"

#include <openssl/asn1.h>
#include <openssl/bio.h>
#include <openssl/err.h>
#include <openssl/pem.h>
#include <openssl/x509.h>

#include <ctime>
#include <memory>

#if !__has_feature(objc_arc)
#error "Compile with ARC"
#endif

namespace {

/// The date of an ASN.1 time (UTC), or nil if it cannot be read.
NSDate *dateOf(const ASN1_TIME *time)
{
    struct tm parts = {};
    if (!time || ASN1_TIME_to_tm(time, &parts) != 1)
        return nil;
    return [NSDate dateWithTimeIntervalSince1970:static_cast<NSTimeInterval>(timegm(&parts))];
}

/// The validity of the first certificate in `pem`. Leaves both dates nil when there is no
/// certificate or it cannot be parsed.
void readValidity(const std::string &pem, NSDate *__strong *notBefore, NSDate *__strong *notAfter)
{
    *notBefore = nil;
    *notAfter = nil;
    if (pem.empty())
        return;
    // A failed parse leaves entries in OpenSSL's per-thread error queue; later OpenSSL calls
    // on this thread must not find them.
    struct ClearErrors
    {
        ~ClearErrors() { ERR_clear_error(); }
    } clearErrors;
    std::unique_ptr<BIO, decltype(&BIO_free)> bio(BIO_new_mem_buf(pem.data(), static_cast<int>(pem.size())), BIO_free);
    if (!bio)
        return;
    std::unique_ptr<X509, decltype(&X509_free)> certificate(PEM_read_bio_X509(bio.get(), nullptr, nullptr, nullptr),
                                                            X509_free);
    if (!certificate)
        return;
    NSDate *start = dateOf(X509_get0_notBefore(certificate.get()));
    NSDate *end = dateOf(X509_get0_notAfter(certificate.get()));
    if (!start || !end)
        return;
    *notBefore = start;
    *notAfter = end;
}

} // namespace

@implementation BRProfileEvaluation

+ (BRProfileEvaluation *)evaluateProfile:(NSString *)profile
{
    openvpn::ClientAPI::EvalConfig eval;
    std::vector<std::string> unusable;
    try {
        openvpn::ClientAPI::OpenVPNClientHelper helper;
        BRTunnelConfiguration *configuration = [[BRTunnelConfiguration alloc] initWithProfile:profile];
        // As the session sets it; it decides nothing here but must not stop the build early.
        configuration.compressionMode = BRCompressionModeAsymmetric;
        const openvpn::ClientAPI::Config config = bridge::makeCoreConfig(configuration);
        eval = helper.eval_config(config);
        if (!eval.error && !eval.externalPki)
            unusable = copenvpn3::unusableDirectives(config);
    } catch (const std::exception &e) {
        eval.error = true;
        eval.message = e.what();
    }
    NSMutableArray<NSString *> *unusableDirectives = [NSMutableArray array];
    if (!eval.error)
        for (const auto &name : unusable)
            [unusableDirectives addObject:bridge::toNS(name)];
    NSMutableArray<BRProfileServerEntry *> *servers = [NSMutableArray array];
    NSDate *notBefore = nil;
    NSDate *notAfter = nil;
    if (!eval.error)
        readValidity(copenvpn3::inlineClientCertificate(bridge::toStd(profile)), &notBefore, &notAfter);
    for (const auto &entry : eval.serverList)
        [servers addObject:[[BRProfileServerEntry alloc] initWithServer:bridge::toNS(entry.server)
                                                           friendlyName:bridge::toNS(entry.friendlyName)]];
    return [[BRProfileEvaluation alloc] initWithError:eval.error
                                              message:bridge::toNS(eval.message)
                                          profileName:bridge::toNS(eval.profileName)
                                         friendlyName:bridge::toNS(eval.friendlyName)
                                   userLockedUsername:bridge::toNS(eval.userlockedUsername)
                                            autologin:eval.autologin
                                          externalPKI:eval.externalPki
                           privateKeyPasswordRequired:eval.privateKeyPasswordRequired
                                    allowPasswordSave:eval.allowPasswordSave
                                      staticChallenge:bridge::toNS(eval.staticChallenge)
                                  staticChallengeEcho:eval.staticChallengeEcho
                                           remoteHost:bridge::toNS(eval.remoteHost)
                                           remotePort:bridge::toNS(eval.remotePort)
                                       remoteProtocol:bridge::toNS(eval.remoteProto)
                                              servers:servers
                                 certificateNotBefore:notBefore
                                  certificateNotAfter:notAfter
                                   unusableDirectives:unusableDirectives];
}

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
         certificateNotBefore:(NSDate *)certificateNotBefore
          certificateNotAfter:(NSDate *)certificateNotAfter
          unusableDirectives:(NSArray<NSString *> *)unusableDirectives
{
    if ((self = [super init])) {
        _error = error;
        _message = [message copy];
        _profileName = [profileName copy];
        _friendlyName = [friendlyName copy];
        _userLockedUsername = [userLockedUsername copy];
        _autologin = autologin;
        _externalPKI = externalPKI;
        _privateKeyPasswordRequired = privateKeyPasswordRequired;
        _allowPasswordSave = allowPasswordSave;
        _staticChallenge = [staticChallenge copy];
        _staticChallengeEcho = staticChallengeEcho;
        _remoteHost = [remoteHost copy];
        _remotePort = [remotePort copy];
        _remoteProtocol = [remoteProtocol copy];
        _servers = [servers copy];
        _certificateNotBefore = [certificateNotBefore copy];
        _certificateNotAfter = [certificateNotAfter copy];
        _unusableDirectives = [unusableDirectives copy];
    }
    return self;
}

@end

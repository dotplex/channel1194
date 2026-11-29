// Tests of Bridge that need no server: profile evaluation through the public interface,
// the packet path's framing, and the collection of pushed configuration through the
// internal C++ client. Addresses are documentation addresses (RFC 5737, RFC 3849).

#import <XCTest/XCTest.h>

#import "Bridge.h"
#import "BRPacketPath.h"
#include "BridgeClient.hpp"

// The core's per-thread log pointer and its table of data-channel algorithms, with the
// log class ovpncli.cpp sets, to see that the check of unused options leaves both alone.
#define OPENVPN_LOG_CLASS openvpn::ClientAPI::LogReceiver
#define OPENVPN_LOG_INFO openvpn::ClientAPI::LogInfo
#include <openvpn/log/logthread.hpp>
#include <openvpn/ssl/sslchoose.hpp>
#include <openvpn/crypto/cryptoalgs.hpp>

#include <mach/mach.h>
#include <openssl/err.h>
#include <sys/socket.h>
#include <unistd.h>

#if !__has_feature(objc_arc)
#error "Compile with ARC"
#endif

namespace {

NSString *const kFingerprint = @"00:11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF:"
                                @"00:11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF";

NSString *profileWithLines(NSArray<NSString *> *extra)
{
    NSMutableArray<NSString *> *lines = [@[ @"client", @"dev tun", @"proto udp", @"remote vpn.example.com 1194", @"nobind",
                                            [@"peer-fingerprint " stringByAppendingString:kFingerprint] ] mutableCopy];
    [lines addObjectsFromArray:extra];
    return [[lines componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"];
}

NSData *bytes(std::initializer_list<uint8_t> list)
{
    std::vector<uint8_t> vector(list);
    return [NSData dataWithBytes:vector.data() length:vector.size()];
}

NSData *prefixed(uint32_t family, NSData *packet)
{
    const uint32_t prefix = htonl(family);
    NSMutableData *data = [NSMutableData dataWithBytes:&prefix length:sizeof(prefix)];
    [data appendData:packet];
    return data;
}

NSData *receive(int fd)
{
    struct timeval timeout = {.tv_sec = 2, .tv_usec = 0};
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
    uint8_t buffer[70000];
    const ssize_t length = recv(fd, buffer, sizeof(buffer), 0);
    return length < 0 ? nil : [NSData dataWithBytes:buffer length:(NSUInteger)length];
}

// THROWAWAY TEST MATERIAL. Self-signed P-256 certificates with chosen dates, made for these
// tests only and trusted by nothing: one key from `openssl ecparam -name prime256v1 -genkey`,
// then per certificate `openssl req -new -subj /CN=throwaway-test-<name>` and
// `openssl ca -selfsign -startdate <date> -enddate <date>`.

/// Valid from 2026-01-01 00:00:00 UTC until 2125-02-22 12:00:00 UTC.
NSString *const kValidCertificate = @"-----BEGIN CERTIFICATE-----\n"
    "MIIBJzCBzgIBATAKBggqhkjOPQQDAjAfMR0wGwYDVQQDDBR0aHJvd2F3YXktdGVz\n"
    "dC12YWxpZDAgFw0yNjAxMDEwMDAwMDBaGA8yMTI1MDIyMjEyMDAwMFowHzEdMBsG\n"
    "A1UEAwwUdGhyb3dhd2F5LXRlc3QtdmFsaWQwWTATBgcqhkjOPQIBBggqhkjOPQMB\n"
    "BwNCAARrOD+zb7oDcPneDeyT/PQmjOyT30P9/k0HJvefnNYpgjDeKLiiZjXdMjJw\n"
    "hkDzCiGbeSZWK2dPJ6cmkv1DAhsPMAoGCCqGSM49BAMCA0gAMEUCIQCNMa288nR0\n"
    "kKgFI5/EYjNpcghB+BrE1kGXL7mRqtK26gIgLrf5HEpJJaUzH1QLC14P9Ku1DEIq\n"
    "33B9JxcjcMT6zgA=\n"
    "-----END CERTIFICATE-----";

/// Valid from 2025-01-01 00:00:00 UTC until 2025-02-22 12:00:00 UTC.
NSString *const kExpiredCertificate = @"-----BEGIN CERTIFICATE-----\n"
    "MIIBKTCB0AIBAjAKBggqhkjOPQQDAjAhMR8wHQYDVQQDDBZ0aHJvd2F3YXktdGVz\n"
    "dC1leHBpcmVkMB4XDTI1MDEwMTAwMDAwMFoXDTI1MDIyMjEyMDAwMFowITEfMB0G\n"
    "A1UEAwwWdGhyb3dhd2F5LXRlc3QtZXhwaXJlZDBZMBMGByqGSM49AgEGCCqGSM49\n"
    "AwEHA0IABGs4P7NvugNw+d4N7JP89CaM7JPfQ/3+TQcm95+c1imCMN4ouKJmNd0y\n"
    "MnCGQPMKIZt5JlYrZ08npyaS/UMCGw8wCgYIKoZIzj0EAwIDSAAwRQIhAKAQOHq8\n"
    "gqZthqMHgqDFncjNoM8SmSkPVoyv57s/wpwwAiAVR9gDC3LdWYwnvQBqiZwC2Q37\n"
    "xTNhxp7/KYkG6zrZlA==\n"
    "-----END CERTIFICATE-----";

/// The time of an ISO 8601 date in UTC, such as "2025-02-22T12:00:00Z".
NSDate *utc(NSString *text)
{
    return [[[NSISO8601DateFormatter alloc] init] dateFromString:text];
}

/// A profile with `certificate` as its cert block and a placeholder key.
NSString *profileWithCertificate(NSString *certificate)
{
    return profileWithLines(@[ @"<cert>", certificate, @"</cert>", @"<key>", @"placeholder", @"</key>" ]);
}

} // namespace

/// A host for the internal client that answers establish requests as told.
@interface TestHost : NSObject <BRBridgeClientHost>
@property (nonatomic) BOOL accept;
@property (nonatomic) BOOL neverAnswer;
@property (atomic, strong) BRTunnelSettings *settings;
@property (atomic) NSInteger teardowns;
@property (nonatomic, strong) NSMutableArray<NSData *> *packets;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *protocols;
@property (nonatomic, strong) XCTestExpectation *packetExpectation;
@end

@implementation TestHost
- (instancetype)init
{
    if ((self = [super init])) {
        _packets = [NSMutableArray array];
        _protocols = [NSMutableArray array];
    }
    return self;
}
- (void)bridgeClientDidReceiveEvent:(BRTunnelEvent *)event {}
- (void)bridgeClientDidLog:(NSString *)message {}
- (void)bridgeClientRequestsEstablishWithSettings:(BRTunnelSettings *)settings answer:(void (^)(BOOL))answer
{
    self.settings = settings;
    if (self.neverAnswer)
        return;
    const BOOL accept = self.accept;
    // Answer from another thread, as the tvOS extension does.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        answer(accept);
    });
}
- (void)bridgeClientDidReadPackets:(NSArray<NSData *> *)packets protocols:(NSArray<NSNumber *> *)protocols
{
    @synchronized(self) {
        [self.packets addObjectsFromArray:packets];
        [self.protocols addObjectsFromArray:protocols];
    }
    [self.packetExpectation fulfill];
}
- (void)bridgeClientDidTearDownDisconnecting:(BOOL)disconnecting
{
    self.teardowns += 1;
}
@end

/// A delegate for BRTunnelClient that records the end of the session.
@interface TestDelegate : NSObject <BRTunnelClientDelegate>
@property (nonatomic, strong) XCTestExpectation *finished;
@property (nonatomic, strong) BRTunnelSessionStatus *status;
@property (nonatomic, strong) BRTunnelSettings *settings;
@end

@implementation TestDelegate
- (void)tunnelClient:(BRTunnelClient *)client didReceiveEvent:(BRTunnelEvent *)event {}
- (void)tunnelClient:(BRTunnelClient *)client
    establishTunnelWithSettings:(BRTunnelSettings *)settings
              completionHandler:(void (^)(BOOL))completionHandler
{
    self.settings = settings;
    completionHandler(NO);
}
- (void)tunnelClient:(BRTunnelClient *)client didReceivePackets:(NSArray<NSData *> *)packets protocols:(NSArray<NSNumber *> *)protocols {}
- (void)tunnelClient:(BRTunnelClient *)client didFinishWithStatus:(BRTunnelSessionStatus *)status
{
    self.status = status;
    [self.finished fulfill];
}
@end

// MARK: - Profile evaluation

@interface ProfileEvaluationTests : XCTestCase
@end

@implementation ProfileEvaluationTests

- (void)testGoodProfileWithCertificateIsAutologin
{
    NSString *profile = profileWithLines(@[ @"<cert>", @"placeholder", @"</cert>", @"<key>", @"placeholder", @"</key>" ]);
    BRProfileEvaluation *evaluation = [BRProfileEvaluation evaluateProfile:profile];
    XCTAssertFalse(evaluation.error, @"%@", evaluation.message);
    XCTAssertTrue(evaluation.autologin);
    XCTAssertFalse(evaluation.externalPKI);
    XCTAssertFalse(evaluation.privateKeyPasswordRequired);
    XCTAssertEqualObjects(evaluation.remoteHost, @"vpn.example.com");
    XCTAssertEqualObjects(evaluation.remotePort, @"1194");
    XCTAssertEqualObjects(evaluation.remoteProtocol, @"udp");
    XCTAssertEqualObjects(evaluation.staticChallenge, @"");
}

- (void)testProfileWithUserPasswordNeedsCredentials
{
    NSString *profile = profileWithLines(@[ @"auth-user-pass", @"static-challenge \"Enter code\" 1" ]);
    BRProfileEvaluation *evaluation = [BRProfileEvaluation evaluateProfile:profile];
    XCTAssertFalse(evaluation.error, @"%@", evaluation.message);
    XCTAssertFalse(evaluation.autologin);
    XCTAssertEqualObjects(evaluation.staticChallenge, @"Enter code");
    XCTAssertTrue(evaluation.staticChallengeEcho);
}

- (void)testProfileWithoutCertificateUsesExternalPKI
{
    BRProfileEvaluation *evaluation = [BRProfileEvaluation evaluateProfile:profileWithLines(@[])];
    XCTAssertFalse(evaluation.error, @"%@", evaluation.message);
    XCTAssertTrue(evaluation.externalPKI);
}

- (void)testCertificateDates
{
    BRProfileEvaluation *valid = [BRProfileEvaluation evaluateProfile:profileWithCertificate(kValidCertificate)];
    XCTAssertFalse(valid.error, @"%@", valid.message);
    XCTAssertEqualObjects(valid.certificateNotBefore, utc(@"2026-01-01T00:00:00Z"));
    XCTAssertEqualObjects(valid.certificateNotAfter, utc(@"2125-02-22T12:00:00Z"));

    BRProfileEvaluation *expired = [BRProfileEvaluation evaluateProfile:profileWithCertificate(kExpiredCertificate)];
    XCTAssertFalse(expired.error, @"%@", expired.message);
    XCTAssertEqualObjects(expired.certificateNotBefore, utc(@"2025-01-01T00:00:00Z"));
    XCTAssertEqualObjects(expired.certificateNotAfter, utc(@"2025-02-22T12:00:00Z"));
}

- (void)testFirstCertificateOfSeveralCounts
{
    NSString *both = [NSString stringWithFormat:@"%@\n%@", kExpiredCertificate, kValidCertificate];
    BRProfileEvaluation *evaluation = [BRProfileEvaluation evaluateProfile:profileWithCertificate(both)];
    XCTAssertEqualObjects(evaluation.certificateNotBefore, utc(@"2025-01-01T00:00:00Z"));
    XCTAssertEqualObjects(evaluation.certificateNotAfter, utc(@"2025-02-22T12:00:00Z"));
}

- (void)testNoDatesWithoutReadableCertificate
{
    // No cert block, a placeholder, a damaged certificate, and a profile the core refuses.
    NSString *damaged = [kValidCertificate stringByReplacingOccurrencesOfString:@"MIIBJzCBzgIBATAK" withString:@"MIIBJzCBzgIBATAA"];
    NSArray<NSString *> *profiles = @[
        profileWithLines(@[ @"auth-user-pass" ]),
        profileWithCertificate(@"placeholder"),
        profileWithCertificate(damaged),
        profileWithCertificate(@"-----BEGIN CERTIFICATE-----\nAAAA\n-----END CERTIFICATE-----"),
        [@"client\n<ca>\nunterminated\n<cert>\n" stringByAppendingString:kValidCertificate],
    ];
    for (NSString *profile in profiles) {
        BRProfileEvaluation *evaluation = [BRProfileEvaluation evaluateProfile:profile];
        XCTAssertNil(evaluation.certificateNotBefore, @"%@", profile);
        XCTAssertNil(evaluation.certificateNotAfter, @"%@", profile);
    }
}

- (void)testBrokenProfileReportsError
{
    BRProfileEvaluation *evaluation = [BRProfileEvaluation evaluateProfile:@"client\nremote vpn.example.com 1194\n<ca>\nunterminated\n"];
    XCTAssertTrue(evaluation.error);
    XCTAssertGreaterThan(evaluation.message.length, 0u);
}

- (void)testClientReportsProfileErrorAsFinishStatus
{
    TestDelegate *delegate = [[TestDelegate alloc] init];
    delegate.finished = [self expectationWithDescription:@"finished"];
    BRTunnelConfiguration *configuration = [[BRTunnelConfiguration alloc] initWithProfile:@"client\n<ca>\nunterminated\n"];
    BRTunnelClient *client = [[BRTunnelClient alloc] initWithConfiguration:configuration
                                                                  delegate:delegate
                                                             delegateQueue:dispatch_queue_create("test.delegate", DISPATCH_QUEUE_SERIAL)];
    [client connect];
    [client connect]; // ignored
    [self waitForExpectations:@[ delegate.finished ] timeout:10];
    XCTAssertTrue(delegate.status.error);
    XCTAssertGreaterThan(delegate.status.message.length, 0u);
    XCTAssertNil(client.connectionInfo);
    XCTAssertEqual(client.transportStatistics.bytesIn, 0);
}

@end

// MARK: - Unused options

namespace {

// THROWAWAY TEST MATERIAL: the self-signed certificate and P-256 key of TestKeyMaterial
// (Sources/TestMaterial), trusted by nothing and protecting nothing.
NSString *const kThrowawayCertificate = @"-----BEGIN CERTIFICATE-----\n"
    @"MIIBMjCB2AIJAPWDfaoAruwBMAoGCCqGSM49BAMCMCAxHjAcBgNVBAMMFXRocm93\n"
    @"YXdheS10ZXN0LWNsaWVudDAgFw0yNjExMjQwMDU1NThaGA8yMTI2MTAzMTAwNTU1\n"
    @"OFowIDEeMBwGA1UEAwwVdGhyb3dhd2F5LXRlc3QtY2xpZW50MFkwEwYHKoZIzj0C\n"
    @"AQYIKoZIzj0DAQcDQgAErci5TaC72Zz0R//T1QqcXjvKRhxLgdjiBf+1hdCwWlon\n"
    @"wo5kszzal5yub7UGeJB9lZe7TehcQ0Rm0UrZQnjUsjAKBggqhkjOPQQDAgNJADBG\n"
    @"AiEAybiHJS+Gpw+YDZ1eN42uc7FN30O0JWsLqAe2r/ORI+MCIQD3KZYzDHtka0Aj\n"
    @"deexFWulez3g3jkgeTRa7bM0x6415Q==\n"
    @"-----END CERTIFICATE-----";
NSString *const kThrowawayKey = @"-----BEGIN EC PRIVATE KEY-----\n"
    @"MHcCAQEEIAIxHoqvvANHbL8YUhQW8aM3X1FiZaCPY94YEd1v7B3koAoGCCqGSM49\n"
    @"AwEHoUQDQgAErci5TaC72Zz0R//T1QqcXjvKRhxLgdjiBf+1hdCwWlonwo5kszza\n"
    @"l5yub7UGeJB9lZe7TehcQ0Rm0UrZQnjUsg==\n"
    @"-----END EC PRIVATE KEY-----";

NSString *throwawayProfile(NSString *extra)
{
    return [NSString stringWithFormat:@"client\ndev tun\nremote 127.0.0.1 9 tcp\n%@<ca>\n%@\n</ca>\n<cert>\n%@\n</cert>\n"
                                      @"<key>\n%@\n</key>\n",
                                      extra, kThrowawayCertificate, kThrowawayCertificate, kThrowawayKey];
}

struct RecordingLog : openvpn::ClientAPI::LogReceiver
{
    std::vector<std::string> lines;
    void log(const openvpn::ClientAPI::LogInfo &info) override
    {
        lines.push_back(info.text);
    }
};

mach_msg_type_number_t threadCount()
{
    thread_act_array_t threads = nullptr;
    mach_msg_type_number_t count = 0;
    if (task_threads(mach_task_self(), &threads, &count) != KERN_SUCCESS)
        return 0;
    for (mach_msg_type_number_t i = 0; i < count; ++i)
        mach_port_deallocate(mach_task_self(), threads[i]);
    vm_deallocate(mach_task_self(), reinterpret_cast<vm_address_t>(threads), count * sizeof(thread_act_t));
    return count;
}

/// Which algorithms the core allows on the data channel.
std::vector<bool> allowedDataChannelAlgorithms()
{
    std::vector<bool> allowed;
    for (const auto &alg : openvpn::CryptoAlgs::algs)
        allowed.push_back(alg.dc_cipher() || alg.dc_digest());
    return allowed;
}

} // namespace

@interface UnusedOptionsTests : XCTestCase
@end

@implementation UnusedOptionsTests

- (void)testReportsNamesOnly
{
    BRProfileEvaluation *evaluation =
        [BRProfileEvaluation evaluateProfile:throwawayProfile(@"topology subnet\nverify-hash AB:CD\ntopology net30\n")];
    XCTAssertFalse(evaluation.error, @"%@", evaluation.message);
    XCTAssertEqualObjects(evaluation.unusableDirectives, (@[ @"topology", @"verify-hash" ]));
    XCTAssertEqualObjects([BRProfileEvaluation evaluateProfile:throwawayProfile(@"")].unusableDirectives, @[]);
}

- (void)testLeavesNoTraceBehind
{
    // A distinctive table, so that a rewrite by the client options shows.
    const auto original = openvpn::CryptoAlgs::algs;
    openvpn::CryptoAlgs::allow_dc_algs({openvpn::CryptoAlgs::AES_256_GCM});
    const std::vector<bool> table = allowedDataChannelAlgorithms();
    RecordingLog log;
    const mach_msg_type_number_t threadsBefore = threadCount();
    std::vector<std::string> names;
    {
        openvpn::Log::Context context(&log);
        OPENVPN_LOG("before");
        openvpn::ClientAPI::Config config;
        config.content = bridge::toStd(throwawayProfile(@"topology subnet\nmanagement 127.0.0.1 7505\n"));
        names = copenvpn3::unusableDirectives(config);
        XCTAssertEqual(openvpn::Log::global_log, &log, @"the thread keeps its log");
    }
    XCTAssertEqual(names, (std::vector<std::string>{"topology", "management"}));
    XCTAssertEqual(log.lines, std::vector<std::string>{"before\n"}, @"nothing logged by the check");
    XCTAssertEqual(allowedDataChannelAlgorithms(), table, @"the algorithm table is restored");
    XCTAssertEqual(threadCount(), threadsBefore, @"no thread left behind");
    XCTAssertEqual(ERR_peek_error(), 0ul, @"no OpenSSL errors left on the thread");
    openvpn::CryptoAlgs::algs = original;
}

@end

// MARK: - Tunnel configuration

@interface TunnelConfigurationTests : XCTestCase
@end

@implementation TunnelConfigurationTests

- (void)testDefaultOffersOnlyPreferredDataCiphers
{
    XCTAssertFalse([[BRTunnelConfiguration alloc] initWithProfile:@"client\n"].allowNonPreferredDataCiphers);
}

- (void)testCopyKeepsEveryValue
{
    BRTunnelConfiguration *configuration = [[BRTunnelConfiguration alloc] initWithProfile:@"client\n"];
    configuration.username = @"user";
    configuration.password = @"secret";
    configuration.staticChallengeResponse = @"123456";
    configuration.privateKeyPassword = @"key secret";
    configuration.connectionTimeout = 12;
    configuration.compressionMode = BRCompressionModeAsymmetric;
    configuration.minimumTLSVersion = BRTLSVersionMinimumTLS1_2;
    configuration.transportIPVersion = BRTransportIPVersionIPv6;
    configuration.allowNonPreferredDataCiphers = YES;
    configuration.guiVersion = @"test 1.0";
    configuration.hardwareAddressOverride = @"00:00:5e:00:53:01";

    BRTunnelConfiguration *copy = [configuration copy];
    configuration.staticChallengeResponse = nil;
    XCTAssertNotEqual(copy, configuration);
    XCTAssertEqualObjects(copy.profile, @"client\n");
    XCTAssertEqualObjects(copy.username, @"user");
    XCTAssertEqualObjects(copy.password, @"secret");
    XCTAssertEqualObjects(copy.staticChallengeResponse, @"123456");
    XCTAssertEqualObjects(copy.privateKeyPassword, @"key secret");
    XCTAssertEqual(copy.connectionTimeout, 12);
    XCTAssertEqual(copy.compressionMode, BRCompressionModeAsymmetric);
    XCTAssertEqual(copy.minimumTLSVersion, BRTLSVersionMinimumTLS1_2);
    XCTAssertEqual(copy.transportIPVersion, BRTransportIPVersionIPv6);
    XCTAssertTrue(copy.allowNonPreferredDataCiphers);
    XCTAssertEqualObjects(copy.guiVersion, @"test 1.0");
    XCTAssertEqualObjects(copy.hardwareAddressOverride, @"00:00:5e:00:53:01");
}

@end

// MARK: - Packet path

@interface PacketPathTests : XCTestCase
@end

@implementation PacketPathTests

- (void)testPacketsFromCoreLoseTheirPrefix
{
    NSMutableArray<NSData *> *packets = [NSMutableArray array];
    NSMutableArray<NSNumber *> *protocols = [NSMutableArray array];
    XCTestExpectation *received = [self expectationWithDescription:@"packets"];
    received.assertForOverFulfill = NO;
    NSError *error = nil;
    BRPacketPath *path = [[BRPacketPath alloc] initWithHandler:^(NSArray<NSData *> *batch, NSArray<NSNumber *> *families) {
        @synchronized(packets) {
            [packets addObjectsFromArray:batch];
            [protocols addObjectsFromArray:families];
            if (packets.count == 3)
                [received fulfill];
        }
    }
                                                         error:&error];
    XCTAssertNotNil(path, @"%@", error);
    [path start];

    NSData *v4 = bytes({0x45, 0x00, 0x00, 0x14, 0xc6, 0x33, 0x64, 0x02});
    NSData *v6 = bytes({0x60, 0x00, 0x00, 0x00, 0x20, 0x01, 0x0d, 0xb8});
    NSMutableData *large = [NSMutableData dataWithLength:9000];
    ((uint8_t *)large.mutableBytes)[0] = 0x45;
    for (NSData *datagram in @[ prefixed(AF_INET, v4), prefixed(AF_INET6, v6), prefixed(AF_INET, large) ])
        XCTAssertEqual(send(path.coreDescriptor, datagram.bytes, datagram.length, 0), (ssize_t)datagram.length);

    [self waitForExpectations:@[ received ] timeout:5];
    XCTAssertEqualObjects(packets[0], v4);
    XCTAssertEqualObjects(packets[1], v6);
    XCTAssertEqualObjects(packets[2], large);
    XCTAssertEqualObjects(protocols, (@[ @(AF_INET), @(AF_INET6), @(AF_INET) ]));
    [path invalidateClosingCoreEnd:YES];
}

- (void)testPacketsToCoreGetTheirPrefix
{
    BRPacketPath *path = [[BRPacketPath alloc] initWithHandler:^(NSArray<NSData *> *, NSArray<NSNumber *> *) {} error:nil];
    NSData *v4 = bytes({0x45, 0x00, 0x00, 0x14});
    NSData *v6 = bytes({0x60, 0x00, 0x00, 0x00, 0x00, 0x00});
    XCTAssertEqual(([path writePackets:@[ v4, v6 ] protocols:@[ @(AF_INET), @(AF_INET6) ]]), 2u);
    XCTAssertEqualObjects(receive(path.coreDescriptor), prefixed(AF_INET, v4));
    XCTAssertEqualObjects(receive(path.coreDescriptor), prefixed(AF_INET6, v6));
    // The prefix is the address family in network byte order.
    const uint8_t *raw = (const uint8_t *)prefixed(AF_INET6, v6).bytes;
    XCTAssertEqual(raw[3], (uint8_t)AF_INET6);
    [path invalidateClosingCoreEnd:YES];
}

- (void)testFullBufferDropsInsteadOfBlocking
{
    BRPacketPath *path = [[BRPacketPath alloc] initWithHandler:^(NSArray<NSData *> *, NSArray<NSNumber *> *) {} error:nil];
    NSMutableData *packet = [NSMutableData dataWithLength:1500];
    ((uint8_t *)packet.mutableBytes)[0] = 0x45;
    NSMutableArray<NSData *> *packets = [NSMutableArray array];
    NSMutableArray<NSNumber *> *protocols = [NSMutableArray array];
    for (int i = 0; i < 2000; ++i) {
        [packets addObject:packet];
        [protocols addObject:@(AF_INET)];
    }
    // Nobody reads the core's end: the buffer fills up and the rest is dropped.
    const NSUInteger written = [path writePackets:packets protocols:protocols];
    XCTAssertGreaterThan(written, 100u);
    XCTAssertLessThan(written, 2000u);
    XCTAssertEqual(path.droppedPackets, 2000u - written);
    [path invalidateClosingCoreEnd:YES];
    XCTAssertEqual([path writePackets:@[ packet ] protocols:@[ @(AF_INET) ]], 0u, "nothing is written after invalidation");
}

@end

// MARK: - Pushed configuration

@interface PushedConfigurationTests : XCTestCase
@end

@implementation PushedConfigurationTests

- (void)testTunBuilderCallsAreCollected
{
    bridge::Client client(nil);
    XCTAssertTrue(client.tun_builder_new());
    XCTAssertTrue(client.tun_builder_set_remote_address("192.0.2.10", false));
    XCTAssertTrue(client.tun_builder_set_layer(3));
    XCTAssertTrue(client.tun_builder_add_address("198.51.100.2", 24, "198.51.100.1", false, false));
    XCTAssertTrue(client.tun_builder_add_address("2001:db8:1::2", 64, "2001:db8:1::1", true, false));
    XCTAssertTrue(client.tun_builder_set_route_metric_default(7));
    XCTAssertTrue(client.tun_builder_reroute_gw(true, false, BRRedirectGatewayFlagEnable | BRRedirectGatewayFlagIPv4));
    XCTAssertTrue(client.tun_builder_add_route("203.0.113.0", 24, -1, false));
    XCTAssertTrue(client.tun_builder_add_route("2001:db8:2::", 48, 5, true));
    XCTAssertTrue(client.tun_builder_exclude_route("192.0.2.10", 32, -1, false));

    openvpn::DnsOptions dns;
    openvpn::DnsServer server;
    server.addresses.push_back(openvpn::DnsAddress("192.0.2.53"));
    server.addresses.push_back(openvpn::DnsAddress("[2001:db8::53]:853"));
    server.domains.push_back(openvpn::DnsDomain("example.com"));
    server.dnssec = openvpn::DnsServer::Security::Optional;
    server.transport = openvpn::DnsServer::Transport::TLS;
    server.sni = "dns.example.com";
    dns.servers[10] = server;
    openvpn::DnsServer second;
    second.addresses.push_back(openvpn::DnsAddress("198.51.100.53"));
    dns.servers[-1] = second;
    dns.search_domains.push_back(openvpn::DnsDomain("example.net"));
    XCTAssertTrue(client.tun_builder_set_dns_options(dns));

    XCTAssertTrue(client.tun_builder_set_mtu(1420));
    XCTAssertTrue(client.tun_builder_set_session_name("test session"));
    XCTAssertTrue(client.tun_builder_add_proxy_bypass("bypass.example.com"));
    XCTAssertTrue(client.tun_builder_set_proxy_auto_config_url("https://proxy.example.com/proxy.pac"));
    XCTAssertTrue(client.tun_builder_set_proxy_http("proxy.example.com", 8080));
    XCTAssertTrue(client.tun_builder_set_proxy_https("proxy.example.com", 8443));
    XCTAssertTrue(client.tun_builder_add_wins_server("192.0.2.137"));
    XCTAssertTrue(client.tun_builder_set_allow_family(AF_INET6, false));
    XCTAssertTrue(client.tun_builder_set_allow_local_dns(false));

    BRTunnelSettings *settings = client.collectedSettings();
    XCTAssertEqualObjects(settings.remoteAddress, @"192.0.2.10");
    XCTAssertFalse(settings.remoteAddressIPv6);
    XCTAssertEqual(settings.layer, 3);
    XCTAssertEqual(settings.addresses.count, 2u);
    XCTAssertEqualObjects(settings.addresses[0].address, @"198.51.100.2");
    XCTAssertEqual(settings.addresses[0].prefixLength, 24);
    XCTAssertEqualObjects(settings.addresses[0].gateway, @"198.51.100.1");
    XCTAssertFalse(settings.addresses[0].ipv6);
    XCTAssertEqualObjects(settings.addresses[1].address, @"2001:db8:1::2");
    XCTAssertTrue(settings.addresses[1].ipv6);
    XCTAssertEqual(settings.defaultRouteMetric, 7);
    XCTAssertTrue(settings.rerouteGatewayIPv4);
    XCTAssertFalse(settings.rerouteGatewayIPv6);
    XCTAssertEqual(settings.rerouteGatewayFlags, BRRedirectGatewayFlagEnable | BRRedirectGatewayFlagIPv4);
    XCTAssertEqual(settings.includedRoutes.count, 2u);
    XCTAssertEqualObjects(settings.includedRoutes[0].address, @"203.0.113.0");
    XCTAssertEqual(settings.includedRoutes[0].metric, -1);
    XCTAssertEqual(settings.includedRoutes[1].metric, 5);
    XCTAssertTrue(settings.includedRoutes[1].ipv6);
    XCTAssertEqual(settings.excludedRoutes.count, 1u);
    XCTAssertEqual(settings.excludedRoutes[0].prefixLength, 32);

    XCTAssertEqual(settings.dns.servers.count, 2u);
    XCTAssertEqual(settings.dns.servers[0].priority, -1, "servers are ordered by priority");
    BRDNSServer *dot = settings.dns.servers[1];
    XCTAssertEqual(dot.priority, 10);
    XCTAssertEqualObjects(dot.addresses[0].address, @"192.0.2.53");
    XCTAssertEqual(dot.addresses[0].port, 0);
    XCTAssertEqualObjects(dot.addresses[1].address, @"2001:db8::53");
    XCTAssertEqual(dot.addresses[1].port, 853);
    XCTAssertEqualObjects(dot.resolveDomains, @[ @"example.com" ]);
    XCTAssertEqual(dot.security, BRDNSSecurityOptional);
    XCTAssertEqual(dot.transport, BRDNSTransportTLS);
    XCTAssertEqualObjects(dot.serverName, @"dns.example.com");
    XCTAssertEqualObjects(settings.dns.searchDomains, @[ @"example.net" ]);
    XCTAssertFalse(settings.dns.fromDHCPOptions);

    XCTAssertEqual(settings.mtu, 1420);
    XCTAssertEqualObjects(settings.sessionName, @"test session");
    XCTAssertEqualObjects(settings.proxyBypassHosts, @[ @"bypass.example.com" ]);
    XCTAssertEqualObjects(settings.proxyAutoConfigURL, @"https://proxy.example.com/proxy.pac");
    XCTAssertEqualObjects(settings.httpProxy.host, @"proxy.example.com");
    XCTAssertEqual(settings.httpProxy.port, 8080);
    XCTAssertEqual(settings.httpsProxy.port, 8443);
    XCTAssertEqualObjects(settings.winsServers, @[ @"192.0.2.137" ]);
    XCTAssertTrue(settings.allowIPv4);
    XCTAssertFalse(settings.allowIPv6);
    XCTAssertFalse(settings.allowLocalDNS);

    // A new tun_builder_new() starts from scratch.
    client.tun_builder_new();
    BRTunnelSettings *fresh = client.collectedSettings();
    XCTAssertEqual(fresh.addresses.count, 0u);
    XCTAssertNil(fresh.dns);
    XCTAssertEqual(fresh.defaultRouteMetric, -1);
    XCTAssertTrue(fresh.allowLocalDNS);
}

- (void)testEstablishWithoutHostFails
{
    bridge::Client client(nil);
    client.tun_builder_new();
    XCTAssertEqual(client.tun_builder_establish(), -1);
}

- (void)testRefusedEstablishFails
{
    TestHost *host = [[TestHost alloc] init];
    host.accept = NO;
    bridge::Client client(host);
    client.tun_builder_new();
    client.tun_builder_add_address("198.51.100.2", 24, "", false, false);
    XCTAssertEqual(client.tun_builder_establish(), -1);
    XCTAssertEqualObjects(host.settings.addresses[0].address, @"198.51.100.2");
}

- (void)testStopReleasesWaitingEstablish
{
    TestHost *host = [[TestHost alloc] init];
    host.neverAnswer = YES;
    bridge::Client client(host);
    client.tun_builder_new();
    bridge::Client *pointer = &client;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 200 * NSEC_PER_MSEC), dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        pointer->requestStop();
    });
    XCTAssertEqual(client.tun_builder_establish(), -1);
}

- (void)testAcceptedEstablishCarriesPacketsBothWays
{
    TestHost *host = [[TestHost alloc] init];
    host.accept = YES;
    host.packetExpectation = [self expectationWithDescription:@"packet"];
    bridge::Client client(host);
    client.tun_builder_new();
    const int fd = client.tun_builder_establish();
    XCTAssertGreaterThanOrEqual(fd, 0);

    // Core to caller: the core writes a prefixed packet on its descriptor.
    NSData *fromCore = bytes({0x45, 0x00, 0x00, 0x1c, 0x01});
    NSData *datagram = prefixed(AF_INET, fromCore);
    XCTAssertEqual(send(fd, datagram.bytes, datagram.length, 0), (ssize_t)datagram.length);
    [self waitForExpectations:@[ host.packetExpectation ] timeout:5];
    @synchronized(host) {
        XCTAssertEqualObjects(host.packets, @[ fromCore ]);
        XCTAssertEqualObjects(host.protocols, @[ @(AF_INET) ]);
    }

    // Caller to core.
    NSData *toCore = bytes({0x60, 0x00, 0x00, 0x00, 0x02});
    client.writePackets(@[ toCore ], @[ @(AF_INET6) ]);
    XCTAssertEqualObjects(receive(fd), prefixed(AF_INET6, toCore));

    client.tun_builder_teardown(true);
    XCTAssertEqual(host.teardowns, 1);
    client.writePackets(@[ toCore ], @[ @(AF_INET6) ]); // dropped quietly
    XCTAssertEqual(client.droppedPacketsToCore(), 0u, "no path, nothing counted");
    // On macOS the core owns its end and closes it; here the test stands in for the core.
    close(fd);
}

@end

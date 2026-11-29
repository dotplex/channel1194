#import "BRTunnelClient.h"

#import "BRInternal.h"
#include "BridgeClient.hpp"

#include <atomic>
#include <memory>

#if !__has_feature(objc_arc)
#error "Compile with ARC"
#endif

// Packets from the core that may wait for the delegate before further ones are dropped.
static const NSUInteger kMaxPacketsWaitingForDelegate = 2048;

// The core's thread. Its stack holds TLS and crypto work; 1 MiB leaves ample room.
static const NSUInteger kCoreThreadStackSize = 1024 * 1024;

@interface BRTunnelClient () <BRBridgeClientHost>
@end

@implementation BRTunnelClient {
    BRTunnelConfiguration *_configuration;
    __weak id<BRTunnelClientDelegate> _delegate;
    dispatch_queue_t _delegateQueue;
    std::unique_ptr<bridge::Client> _client;
    std::atomic<bool> _connectCalled;
    std::atomic<NSUInteger> _packetsWaiting;
    std::atomic<uint64_t> _droppedFromCore;
    BOOL _finished; // delegate queue only
}

- (instancetype)initWithConfiguration:(BRTunnelConfiguration *)configuration
                             delegate:(id<BRTunnelClientDelegate>)delegate
                        delegateQueue:(dispatch_queue_t)delegateQueue
{
    if ((self = [super init])) {
        _configuration = [configuration copy];
        _delegate = delegate;
        _delegateQueue = delegateQueue;
        _client = std::make_unique<bridge::Client>(self);
        _connectCalled = false;
        _packetsWaiting = 0;
        _droppedFromCore = 0;
    }
    return self;
}

- (void)connect
{
    if (_connectCalled.exchange(true))
        return;
    // The thread keeps the client alive until the session has ended.
    NSThread *thread = [[NSThread alloc] initWithBlock:^{
        [self runSession];
    }];
    thread.name = @"bridge.core";
    thread.stackSize = kCoreThreadStackSize;
    thread.qualityOfService = NSQualityOfServiceUserInitiated;
    [thread start];
}

// Runs on the core's thread.
- (void)runSession
{
    openvpn::ClientAPI::Status status;
    try {
        const openvpn::ClientAPI::Config config = bridge::makeCoreConfig(_configuration);
        const openvpn::ClientAPI::EvalConfig eval = _client->eval_config(config);
        if (eval.error) {
            status.error = true;
            status.message = eval.message;
        } else {
            if (_configuration.username || _configuration.password || _configuration.staticChallengeResponse) {
                openvpn::ClientAPI::ProvideCreds creds;
                creds.username = bridge::toStd(_configuration.username);
                creds.password = bridge::toStd(_configuration.password);
                // The core sends password and response together in the SCRV1 form.
                creds.response = bridge::toStd(_configuration.staticChallengeResponse);
                status = _client->provide_creds(creds);
            }
            if (!status.error)
                status = _client->connect();
        }
    } catch (const std::exception &e) {
        status.error = true;
        status.message = e.what();
    }
    _client->finishSession();

    BRTunnelSessionStatus *result = [[BRTunnelSessionStatus alloc] initWithError:status.error
                                                                          status:bridge::toNS(status.status)
                                                                         message:bridge::toNS(status.message)];
    dispatch_async(_delegateQueue, ^{
        self->_finished = YES;
        [self->_delegate tunnelClient:self didFinishWithStatus:result];
    });
}

- (void)stop
{
    _client->requestStop();
}

- (void)pauseWithReason:(NSString *)reason
{
    _client->pause(bridge::toStd(reason));
}

- (void)resume
{
    _client->resume();
}

- (void)reconnectAfterSeconds:(NSInteger)seconds
{
    _client->reconnect(static_cast<int>(seconds));
}

- (void)writePackets:(NSArray<NSData *> *)packets withProtocols:(NSArray<NSNumber *> *)protocols
{
    _client->writePackets(packets, protocols);
}

- (BRTransportStatistics *)transportStatistics
{
    const openvpn::ClientAPI::TransportStats stats = _client->transport_stats();
    return [[BRTransportStatistics alloc] initWithBytesIn:stats.bytesIn
                                                 bytesOut:stats.bytesOut
                                                packetsIn:stats.packetsIn
                                               packetsOut:stats.packetsOut
                               millisecondsSinceLastPacket:stats.lastPacketReceived
                                             droppedToCore:_client->droppedPacketsToCore()
                                           droppedFromCore:_droppedFromCore.load()];
}

- (BRConnectionInfo *)connectionInfo
{
    const openvpn::ClientAPI::ConnectionInfo info = _client->connection_info();
    if (!info.defined)
        return nil;
    return [[BRConnectionInfo alloc] initWithUser:bridge::toNS(info.user)
                                       serverHost:bridge::toNS(info.serverHost)
                                       serverPort:bridge::toNS(info.serverPort)
                                   serverProtocol:bridge::toNS(info.serverProto)
                                    serverAddress:bridge::toNS(info.serverIp)
                                tunnelAddressIPv4:bridge::toNS(info.vpnIp4)
                                tunnelAddressIPv6:bridge::toNS(info.vpnIp6)
                                      gatewayIPv4:bridge::toNS(info.gw4)
                                      gatewayIPv6:bridge::toNS(info.gw6)
                                              mtu:bridge::toNS(info.vpnMtu)
                                    clientAddress:bridge::toNS(info.clientIp)];
}

// MARK: - BRBridgeClientHost

- (void)bridgeClientDidReceiveEvent:(BRTunnelEvent *)event
{
    dispatch_async(_delegateQueue, ^{
        [self->_delegate tunnelClient:self didReceiveEvent:event];
    });
}

- (void)bridgeClientDidLog:(NSString *)message
{
    dispatch_async(_delegateQueue, ^{
        id<BRTunnelClientDelegate> delegate = self->_delegate;
        if ([delegate respondsToSelector:@selector(tunnelClient:didLogMessage:)])
            [delegate tunnelClient:self didLogMessage:message];
    });
}

- (void)bridgeClientRequestsEstablishWithSettings:(BRTunnelSettings *)settings answer:(void (^)(BOOL))answer
{
    dispatch_async(_delegateQueue, ^{
        id<BRTunnelClientDelegate> delegate = self->_delegate;
        if (delegate)
            [delegate tunnelClient:self establishTunnelWithSettings:settings completionHandler:answer];
        else
            answer(NO);
    });
}

- (void)bridgeClientDidReadPackets:(NSArray<NSData *> *)packets protocols:(NSArray<NSNumber *> *)protocols
{
    const NSUInteger count = packets.count;
    if (_packetsWaiting.fetch_add(count) + count > kMaxPacketsWaitingForDelegate) {
        _packetsWaiting.fetch_sub(count);
        _droppedFromCore.fetch_add(count);
        return;
    }
    dispatch_async(_delegateQueue, ^{
        if (!self->_finished)
            [self->_delegate tunnelClient:self didReceivePackets:packets protocols:protocols];
        self->_packetsWaiting.fetch_sub(count);
    });
}

- (void)bridgeClientDidTearDownDisconnecting:(BOOL)disconnecting
{
    dispatch_async(_delegateQueue, ^{
        id<BRTunnelClientDelegate> delegate = self->_delegate;
        if ([delegate respondsToSelector:@selector(tunnelClient:didTearDownTunnelDisconnecting:)])
            [delegate tunnelClient:self didTearDownTunnelDisconnecting:disconnecting];
    });
}

@end

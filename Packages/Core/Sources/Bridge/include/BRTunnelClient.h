// A VPN session on top of the core's client API.
//
// Threads and queues:
// - The core runs on a thread the client starts in -connect. That thread blocks in the
//   core until the session ends.
// - Every delegate method is called on the serial queue given at initialisation, never
//   on the core's thread. The client never waits for a delegate method to return,
//   except that the core's thread waits for the completion handler of
//   -tunnelClient:establishTunnelWithSettings:completionHandler:.
// - All methods of BRTunnelClient may be called from any thread.

#import <Foundation/Foundation.h>

#import "BRTunnelConfiguration.h"
#import "BRTunnelSettings.h"
#import "BRTunnelValues.h"

NS_ASSUME_NONNULL_BEGIN

@class BRTunnelClient;

/// Receives everything a tunnel client reports. All methods are called on the
/// delegate queue.
NS_SWIFT_NAME(TunnelClientDelegate)
@protocol BRTunnelClientDelegate <NSObject>

/// An event of the core, for example "CONNECTED". Event names are passed through
/// as strings.
- (void)tunnelClient:(BRTunnelClient *)client didReceiveEvent:(BRTunnelEvent *)event
    NS_SWIFT_NAME(tunnelClient(_:didReceive:));

/// The core asks to establish the tunnel with the configuration the server pushed.
/// Call `completionHandler` exactly once, from any thread, with YES to accept or NO to
/// refuse. The core's thread waits for the answer; -stop answers NO for the caller.
- (void)tunnelClient:(BRTunnelClient *)client
    establishTunnelWithSettings:(BRTunnelSettings *)settings
              completionHandler:(void (NS_SWIFT_SENDABLE ^)(BOOL success))completionHandler
    NS_SWIFT_NAME(tunnelClient(_:establishTunnelWith:completionHandler:));

/// IP packets from the tunnel, without any prefix. `protocols` holds the address family
/// of each packet (AF_INET or AF_INET6), in the same order.
- (void)tunnelClient:(BRTunnelClient *)client
    didReceivePackets:(NSArray<NSData *> *)packets
            protocols:(NSArray<NSNumber *> *)protocols
    NS_SWIFT_NAME(tunnelClient(_:didReceivePackets:protocols:));

/// The session ended: the core's connect call returned. Called once, last.
- (void)tunnelClient:(BRTunnelClient *)client didFinishWithStatus:(BRTunnelSessionStatus *)status
    NS_SWIFT_NAME(tunnelClient(_:didFinishWith:));

@optional

/// A log line of the core.
- (void)tunnelClient:(BRTunnelClient *)client didLogMessage:(NSString *)message
    NS_SWIFT_NAME(tunnelClient(_:didLogMessage:));

/// The core tears the tunnel down. `disconnecting` is YES when the session ends and NO
/// before a reconnect, which establishes the tunnel again.
- (void)tunnelClient:(BRTunnelClient *)client didTearDownTunnelDisconnecting:(BOOL)disconnecting
    NS_SWIFT_NAME(tunnelClient(_:didTearDownTunnelDisconnecting:));

@end

/// One VPN session. Create it, call -connect once, and call -stop to end the session.
/// A client is not reused for another session.
NS_SWIFT_NAME(TunnelClient)
NS_SWIFT_SENDABLE
@interface BRTunnelClient : NSObject

/// `delegateQueue` must be a serial queue. The delegate is held weakly.
- (instancetype)initWithConfiguration:(BRTunnelConfiguration *)configuration
                             delegate:(id<BRTunnelClientDelegate>)delegate
                        delegateQueue:(dispatch_queue_t)delegateQueue NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

/// Starts the session on a thread of its own and returns at once. Later calls do nothing.
/// The end of the session, also a failure to start it, is reported through
/// -tunnelClient:didFinishWithStatus:.
- (void)connect;

/// Ends the session. Safe at any time, also before -connect and after the session ended.
- (void)stop;

/// Pauses the session, for example while the network is unavailable.
- (void)pauseWithReason:(NSString *)reason NS_SWIFT_NAME(pause(reason:));

/// Resumes a paused session.
- (void)resume;

/// Reconnects after `seconds` seconds.
- (void)reconnectAfterSeconds:(NSInteger)seconds NS_SWIFT_NAME(reconnect(afterSeconds:));

/// Hands IP packets to the tunnel. `protocols` holds the address family of each packet
/// (AF_INET or AF_INET6). Never blocks: packets that do not fit into the core's buffer,
/// or arrive while no tunnel is established, are dropped.
- (void)writePackets:(NSArray<NSData *> *)packets
       withProtocols:(NSArray<NSNumber *> *)protocols NS_SWIFT_NAME(writePackets(_:withProtocols:));

/// Transport statistics; all zero before the session has started.
@property (nonatomic, readonly) BRTransportStatistics *transportStatistics;

/// Information about the connection, or nil before the core reports it as connected.
@property (nonatomic, readonly, nullable) BRConnectionInfo *connectionInfo;

@end

NS_ASSUME_NONNULL_END

// Internal: carries IP packets between the core and the caller without a network
// interface.
//
// The core, in tun-builder mode, reads and writes packets on the descriptor that
// tun_builder_establish() returns. The packet path creates an AF_UNIX datagram socket
// pair, gives one end (`coreDescriptor`) to the core and keeps the other. On Apple
// platforms the core puts a 4-byte address family in network byte order in front of
// every packet on that descriptor (tun_prefix in openvpn/client/cliopt.hpp,
// prepend_pf_inet in openvpn/tun/tunio.hpp); the packet path adds and removes it.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Called on the packet path's own serial queue with a batch of packets from the core
/// and the address family of each.
typedef void (^BRPacketHandler)(NSArray<NSData *> *packets, NSArray<NSNumber *> *protocols);

/// Receive buffer of each socket end. A datagram must fit into the receiver's buffer.
extern const int BRPacketPathReceiveBufferSize;
/// Send buffer of each socket end. On Apple platforms it also limits the size of a
/// single datagram (2048 bytes by default for AF_UNIX).
extern const int BRPacketPathSendBufferSize;

@interface BRPacketPath : NSObject

/// Creates the socket pair. Returns nil and sets `error` if that fails.
- (nullable instancetype)initWithHandler:(BRPacketHandler)handler error:(NSError **)error NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// The end for the core, or -1 after invalidation with closing.
@property (nonatomic, readonly) int coreDescriptor;

/// Starts reading packets from the core. Call once.
- (void)start;

/// Writes packets towards the core with their prefix. Never blocks; returns the number
/// of packets written. Packets that do not fit are dropped and counted.
- (NSUInteger)writePackets:(NSArray<NSData *> *)packets protocols:(NSArray<NSNumber *> *)protocols;

/// Packets dropped by -writePackets:protocols: because the core's buffer was full or
/// the packet was malformed.
@property (atomic, readonly) uint64_t droppedPackets;

/// Stops reading and closes our end. Closes the core's end too when `closeCoreEnd` is
/// YES, which the caller decides from who owns it (see BridgeClient.mm).
- (void)invalidateClosingCoreEnd:(BOOL)closeCoreEnd;

@end

NS_ASSUME_NONNULL_END

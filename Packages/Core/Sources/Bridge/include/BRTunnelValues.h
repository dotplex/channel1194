// Small immutable values the tunnel client reports: events, the session's end status,
// transport statistics and connection information.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// One event of the VPN core, passed through unchanged.
NS_SWIFT_NAME(TunnelEvent)
NS_SWIFT_SENDABLE
@interface BRTunnelEvent : NSObject

/// The core's event name, for example "CONNECTED" or "DISCONNECTED".
@property (nonatomic, readonly, copy) NSString *name;
/// Additional information; may be empty.
@property (nonatomic, readonly, copy) NSString *info;
/// The event reports an error, fatal or not.
@property (nonatomic, readonly, getter=isError) BOOL error;
/// The error ends the session.
@property (nonatomic, readonly, getter=isFatal) BOOL fatal;

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@end

/// How a session ended, as the core reports it when its connect call returns.
NS_SWIFT_NAME(TunnelSessionStatus)
NS_SWIFT_SENDABLE
@interface BRTunnelSessionStatus : NSObject

/// The session ended because of an error.
@property (nonatomic, readonly, getter=isError) BOOL error;
/// A short error label from the core; may be empty.
@property (nonatomic, readonly, copy) NSString *status;
/// An error message; may be empty.
@property (nonatomic, readonly, copy) NSString *message;

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@end

/// Transport statistics of the running session.
NS_SWIFT_NAME(TransportStatistics)
NS_SWIFT_SENDABLE
@interface BRTransportStatistics : NSObject

/// Bytes received from the server on the transport (encrypted).
@property (nonatomic, readonly) int64_t bytesIn;
/// Bytes sent to the server on the transport (encrypted).
@property (nonatomic, readonly) int64_t bytesOut;
/// Packets received from the server on the transport.
@property (nonatomic, readonly) int64_t packetsIn;
/// Packets sent to the server on the transport.
@property (nonatomic, readonly) int64_t packetsOut;
/// Milliseconds since the last packet from the server, or -1 if unknown.
@property (nonatomic, readonly) int32_t millisecondsSinceLastPacketReceived;
/// Packets the caller handed in that the bridge dropped because the core's buffer was full.
@property (nonatomic, readonly) uint64_t droppedPacketsToCore;
/// Packets from the core that the bridge dropped because the delegate fell behind.
@property (nonatomic, readonly) uint64_t droppedPacketsFromCore;

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@end

/// Information about the established connection. Empty strings mean "not known".
NS_SWIFT_NAME(ConnectionInfo)
NS_SWIFT_SENDABLE
@interface BRConnectionInfo : NSObject

@property (nonatomic, readonly, copy) NSString *user;
@property (nonatomic, readonly, copy) NSString *serverHost;
@property (nonatomic, readonly, copy) NSString *serverPort;
@property (nonatomic, readonly, copy) NSString *serverProtocol;
@property (nonatomic, readonly, copy) NSString *serverAddress;
@property (nonatomic, readonly, copy) NSString *tunnelAddressIPv4;
@property (nonatomic, readonly, copy) NSString *tunnelAddressIPv6;
@property (nonatomic, readonly, copy) NSString *gatewayIPv4;
@property (nonatomic, readonly, copy) NSString *gatewayIPv6;
@property (nonatomic, readonly, copy) NSString *mtu;
/// The client's address as the server sees it.
@property (nonatomic, readonly, copy) NSString *clientAddress;

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END

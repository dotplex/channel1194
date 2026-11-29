#import "BRPacketPath.h"

#import <errno.h>
#import <fcntl.h>
#import <os/lock.h>
#import <stdatomic.h>
#import <sys/socket.h>
#import <sys/uio.h>
#import <unistd.h>

#if !__has_feature(objc_arc)
#error "Compile with ARC"
#endif

// About 700 full-size packets per direction. Memory is only used while packets wait.
const int BRPacketPathReceiveBufferSize = 1024 * 1024;
// Largest datagram: well above the core's largest tun MTU (tun-mtu-max) plus the prefix.
const int BRPacketPathSendBufferSize = 64 * 1024;

static const size_t kPrefixLength = 4;
static const NSUInteger kMaxPacketsPerRead = 64;

static BOOL BRConfigureDescriptor(int fd, BOOL nonBlocking)
{
    int value = 1;
    if (setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &value, sizeof(value)) != 0)
        return NO;
    int send = BRPacketPathSendBufferSize;
    if (setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &send, sizeof(send)) != 0)
        return NO;
    // The system may cap socket buffers lower than we ask; settle for less if needed.
    int receive = BRPacketPathReceiveBufferSize;
    while (setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &receive, sizeof(receive)) != 0) {
        receive /= 2;
        if (receive < BRPacketPathSendBufferSize)
            return NO;
    }
    if (fcntl(fd, F_SETFD, FD_CLOEXEC) != 0)
        return NO;
    if (nonBlocking) {
        const int flags = fcntl(fd, F_GETFL);
        if (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) != 0)
            return NO;
    }
    return YES;
}

@implementation BRPacketPath {
    BRPacketHandler _handler;
    dispatch_queue_t _queue;
    dispatch_source_t _source;
    os_unfair_lock _lock;
    int _ourDescriptor; // guarded by _lock
    BOOL _invalidated;  // guarded by _lock
    _Atomic uint64_t _dropped;
    uint8_t *_readBuffer;
}

- (nullable instancetype)initWithHandler:(BRPacketHandler)handler error:(NSError **)error
{
    if (!(self = [super init]))
        return nil;
    int pair[2];
    if (socketpair(AF_UNIX, SOCK_DGRAM, 0, pair) != 0) {
        if (error)
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
        return nil;
    }
    // Our end never blocks. The core's end stays blocking: the core makes it
    // non-blocking for its reads itself, and a write into a full AF_UNIX datagram
    // buffer fails with ENOBUFS at once instead of waiting, so the core drops the
    // packet rather than stalling.
    if (!BRConfigureDescriptor(pair[0], YES) || !BRConfigureDescriptor(pair[1], NO)) {
        const int code = errno;
        close(pair[0]);
        close(pair[1]);
        if (error)
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:nil];
        return nil;
    }
    _handler = [handler copy];
    _ourDescriptor = pair[0];
    _coreDescriptor = pair[1];
    _lock = OS_UNFAIR_LOCK_INIT;
    _queue = dispatch_queue_create("bridge.packet-path", DISPATCH_QUEUE_SERIAL);
    _readBuffer = malloc((size_t)BRPacketPathSendBufferSize);
    if (!_readBuffer) {
        close(pair[0]);
        close(pair[1]);
        // -dealloc must not close them a second time.
        _ourDescriptor = -1;
        _coreDescriptor = -1;
        if (error)
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:ENOMEM userInfo:nil];
        return nil;
    }
    return self;
}

- (void)dealloc
{
    [self invalidateClosingCoreEnd:NO];
    free(_readBuffer);
}

- (uint64_t)droppedPackets
{
    return atomic_load(&_dropped);
}

- (void)start
{
    os_unfair_lock_lock(&_lock);
    if (_invalidated || _source) {
        os_unfair_lock_unlock(&_lock);
        return;
    }
    const int fd = _ourDescriptor;
    dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)fd, 0, _queue);
    _source = source;
    os_unfair_lock_unlock(&_lock);

    __weak BRPacketPath *weakSelf = self;
    dispatch_source_set_event_handler(source, ^{
        [weakSelf readAvailableFromDescriptor:fd];
    });
    // The descriptor is closed only after the source is cancelled.
    dispatch_source_set_cancel_handler(source, ^{
        close(fd);
    });
    dispatch_resume(source);
}

// Runs on _queue. Reads what is waiting, at most kMaxPacketsPerRead datagrams, and
// hands them on as one batch; the source fires again if more is waiting.
- (void)readAvailableFromDescriptor:(int)fd
{
    NSMutableArray<NSData *> *packets = [NSMutableArray array];
    NSMutableArray<NSNumber *> *protocols = [NSMutableArray array];
    while (packets.count < kMaxPacketsPerRead) {
        const ssize_t length = recv(fd, _readBuffer, (size_t)BRPacketPathSendBufferSize, 0);
        if (length < 0) {
            if (errno == EINTR)
                continue;
            break; // EAGAIN: nothing more waiting; other errors end this round
        }
        if ((size_t)length <= kPrefixLength)
            continue; // no packet behind the prefix
        uint32_t family;
        memcpy(&family, _readBuffer, kPrefixLength);
        [packets addObject:[NSData dataWithBytes:_readBuffer + kPrefixLength length:(NSUInteger)length - kPrefixLength]];
        [protocols addObject:@(ntohl(family))];
    }
    if (packets.count > 0)
        _handler(packets, protocols);
}

- (NSUInteger)writePackets:(NSArray<NSData *> *)packets protocols:(NSArray<NSNumber *> *)protocols
{
    NSUInteger written = 0;
    const NSUInteger count = packets.count;
    os_unfair_lock_lock(&_lock);
    const int fd = _invalidated ? -1 : _ourDescriptor;
    for (NSUInteger i = 0; i < count; ++i) {
        NSData *packet = packets[i];
        if (fd < 0 || i >= protocols.count || packet.length == 0)
            continue;
        const uint32_t prefix = htonl((uint32_t)protocols[i].unsignedIntValue);
        struct iovec parts[2] = {
            {.iov_base = (void *)&prefix, .iov_len = kPrefixLength},
            {.iov_base = (void *)packet.bytes, .iov_len = packet.length},
        };
        struct msghdr message = {.msg_iov = parts, .msg_iovlen = 2};
        ssize_t sent;
        do {
            sent = sendmsg(fd, &message, 0);
        } while (sent < 0 && errno == EINTR);
        if (sent >= 0)
            ++written;
    }
    os_unfair_lock_unlock(&_lock);
    if (written < count)
        atomic_fetch_add(&_dropped, (uint64_t)(count - written));
    return written;
}

- (void)invalidateClosingCoreEnd:(BOOL)closeCoreEnd
{
    os_unfair_lock_lock(&_lock);
    const BOOL first = !_invalidated;
    _invalidated = YES;
    dispatch_source_t source = _source;
    const int ours = _ourDescriptor;
    _ourDescriptor = -1;
    os_unfair_lock_unlock(&_lock);

    if (first) {
        if (source)
            dispatch_source_cancel(source); // the cancel handler closes our end
        else if (ours >= 0)
            close(ours);
    }
    if (closeCoreEnd && _coreDescriptor >= 0) {
        close(_coreDescriptor);
        _coreDescriptor = -1;
    }
}

@end

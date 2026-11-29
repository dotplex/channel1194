// Internal: the C++ client on top of the core's client API (client/ovpncli.hpp).
// Not part of the public interface; tests include it to drive the tun-builder calls.

#ifndef BRIDGE_CLIENT_HPP
#define BRIDGE_CLIENT_HPP

#import <Foundation/Foundation.h>

#include "COpenVPN3Client.hpp"

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <memory>
#include <mutex>
#include <string>

@class BRPacketPath;
@class BRTunnelConfiguration;
@class BRTunnelEvent;
@class BRTunnelSettings;
@class BRTunnelSettingsBuilder;

NS_ASSUME_NONNULL_BEGIN

/// What the client reports to its owner. Methods are called on the core's thread,
/// except -bridgeClientDidReadPackets:protocols:, which runs on the packet path's queue.
@protocol BRBridgeClientHost <NSObject>
- (void)bridgeClientDidReceiveEvent:(BRTunnelEvent *)event;
- (void)bridgeClientDidLog:(NSString *)message;
/// Must lead to exactly one call of `answer`, from any thread.
- (void)bridgeClientRequestsEstablishWithSettings:(BRTunnelSettings *)settings answer:(void (^)(BOOL success))answer;
- (void)bridgeClientDidReadPackets:(NSArray<NSData *> *)packets protocols:(NSArray<NSNumber *> *)protocols;
- (void)bridgeClientDidTearDownDisconnecting:(BOOL)disconnecting;
@end

NS_ASSUME_NONNULL_END

namespace bridge {

/// Converts a configuration into the core's Config.
openvpn::ClientAPI::Config makeCoreConfig(BRTunnelConfiguration *_Nonnull configuration);

/// UTF-8 conversions; nil becomes an empty string.
std::string toStd(NSString *_Nullable string);
NSString *_Nonnull toNS(const std::string &string);

class Client final : public openvpn::ClientAPI::OpenVPNClient
{
  public:
    explicit Client(id<BRBridgeClientHost> _Nullable host);
    ~Client() override;

    /// Ends the session from any thread, also before connect() or while the core's
    /// thread waits for the answer to an establish request (which then is "refused").
    void requestStop();

    /// Hands packets towards the core; drops them while no tunnel is established.
    void writePackets(NSArray<NSData *> *_Nonnull packets, NSArray<NSNumber *> *_Nonnull protocols);

    /// Packets dropped on their way to the core, over the whole session.
    uint64_t droppedPacketsToCore() const;

    /// Releases the packet path after connect() returned.
    void finishSession();

    /// The configuration collected since the last tun_builder_new(). For tests.
    BRTunnelSettings *_Nonnull collectedSettings();

    // OpenVPNClient
    bool pause_on_connection_timeout() override;
    void event(const openvpn::ClientAPI::Event &event) override;
    void acc_event(const openvpn::ClientAPI::AppCustomControlMessageEvent &event) override;
    void log(const openvpn::ClientAPI::LogInfo &info) override;
    void external_pki_cert_request(openvpn::ClientAPI::ExternalPKICertRequest &request) override;
    void external_pki_sign_request(openvpn::ClientAPI::ExternalPKISignRequest &request) override;

    // TunBuilderBase
    bool tun_builder_new() override;
    bool tun_builder_set_layer(int layer) override;
    bool tun_builder_set_remote_address(const std::string &address, bool ipv6) override;
    bool tun_builder_add_address(const std::string &address, int prefix_length, const std::string &gateway, bool ipv6, bool net30) override;
    bool tun_builder_set_route_metric_default(int metric) override;
    bool tun_builder_reroute_gw(bool ipv4, bool ipv6, unsigned int flags) override;
    bool tun_builder_add_route(const std::string &address, int prefix_length, int metric, bool ipv6) override;
    bool tun_builder_exclude_route(const std::string &address, int prefix_length, int metric, bool ipv6) override;
    bool tun_builder_set_dns_options(const openvpn::DnsOptions &dns) override;
    bool tun_builder_set_mtu(int mtu) override;
    bool tun_builder_set_session_name(const std::string &name) override;
    bool tun_builder_add_proxy_bypass(const std::string &bypass_host) override;
    bool tun_builder_set_proxy_auto_config_url(const std::string &url) override;
    bool tun_builder_set_proxy_http(const std::string &host, int port) override;
    bool tun_builder_set_proxy_https(const std::string &host, int port) override;
    bool tun_builder_add_wins_server(const std::string &address) override;
    bool tun_builder_set_allow_family(int af, bool allow) override;
    bool tun_builder_set_allow_local_dns(bool allow) override;
    int tun_builder_establish() override;
    void tun_builder_teardown(bool disconnect) override;

  protected:
    void connect_run() override;

  private:
    /// The answer to one establish request.
    struct EstablishAnswer
    {
        std::mutex mutex;
        std::condition_variable condition;
        bool answered = false;
        bool success = false;
        void give(bool value);
        bool wait();
    };

    BRTunnelSettingsBuilder *_Nonnull builder();
    void releasePath(BRPacketPath *_Nullable path);

    __weak id<BRBridgeClientHost> _Nullable host_;
    BRTunnelSettingsBuilder *_Nullable builder_; // core's thread only
    std::atomic<bool> stopRequested_{false};
    mutable std::mutex mutex_;                         // guards the members below
    BRPacketPath *_Nullable path_;                     // the established packet path
    std::shared_ptr<EstablishAnswer> pendingAnswer_;   // while establish waits
    uint64_t droppedOnReleasedPaths_ = 0;
};

} // namespace bridge

#endif // BRIDGE_CLIENT_HPP

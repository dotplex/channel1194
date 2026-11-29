#include "BridgeClient.hpp"

#import "BRInternal.h"
#import "BRPacketPath.h"
#import "BRTunnelConfiguration.h"

#include <sys/socket.h>

#if !__has_feature(objc_arc)
#error "Compile with ARC"
#endif

namespace bridge {

namespace {

// Who closes the core's end of the packet path. On iOS-family platforms the core is set
// up with retain_sd (openvpn/client/cliopt.hpp), so its TunPersist object only releases
// the descriptor (TunWrapObjRetain::RETAIN in openvpn/tun/persist/tunwrap.hpp) and the
// bridge must close it. Elsewhere the core closes it itself (NO_RETAIN), right after it
// calls tun_builder_teardown(), so the bridge must not.
#if defined(OPENVPN_PLATFORM_IPHONE)
constexpr bool kBridgeClosesCoreEnd = true;
#else
constexpr bool kBridgeClosesCoreEnd = false;
#endif

BRDNSSecurity toSecurity(openvpn::DnsServer::Security security)
{
    switch (security)
    {
    case openvpn::DnsServer::Security::No:
        return BRDNSSecurityNo;
    case openvpn::DnsServer::Security::Yes:
        return BRDNSSecurityYes;
    case openvpn::DnsServer::Security::Optional:
        return BRDNSSecurityOptional;
    default:
        return BRDNSSecurityUnset;
    }
}

BRDNSTransport toTransport(openvpn::DnsServer::Transport transport)
{
    switch (transport)
    {
    case openvpn::DnsServer::Transport::Plain:
        return BRDNSTransportPlain;
    case openvpn::DnsServer::Transport::HTTPS:
        return BRDNSTransportHTTPS;
    case openvpn::DnsServer::Transport::TLS:
        return BRDNSTransportTLS;
    default:
        return BRDNSTransportUnset;
    }
}

std::string compressionString(BRCompressionMode mode)
{
    switch (mode)
    {
    case BRCompressionModeNo:
        return "no";
    case BRCompressionModeYes:
        return "yes";
    case BRCompressionModeAsymmetric:
        return "asym";
    default:
        return "";
    }
}

std::string tlsMinimumString(BRTLSVersionMinimum minimum)
{
    switch (minimum)
    {
    case BRTLSVersionMinimumDisabled:
        return "disabled";
    case BRTLSVersionMinimumTLS1_0:
        return "tls_1_0";
    case BRTLSVersionMinimumTLS1_1:
        return "tls_1_1";
    case BRTLSVersionMinimumTLS1_2:
        return "tls_1_2";
    case BRTLSVersionMinimumTLS1_3:
        return "tls_1_3";
    default:
        return "";
    }
}

} // namespace

std::string toStd(NSString *string)
{
    if (!string)
        return std::string();
    const char *utf8 = string.UTF8String;
    return utf8 ? std::string(utf8) : std::string();
}

NSString *toNS(const std::string &string)
{
    NSString *result = [[NSString alloc] initWithBytes:string.data() length:string.size() encoding:NSUTF8StringEncoding];
    return result ?: @"";
}

openvpn::ClientAPI::Config makeCoreConfig(BRTunnelConfiguration *configuration)
{
    openvpn::ClientAPI::Config config;
    config.content = toStd(configuration.profile);
    config.privateKeyPassword = toStd(configuration.privateKeyPassword);
    config.connTimeout = static_cast<int>(configuration.connectionTimeout);
    config.compressionMode = compressionString(configuration.compressionMode);
    config.enableNonPreferredDCAlgorithms = configuration.allowNonPreferredDataCiphers;
    config.tlsVersionMinOverride = tlsMinimumString(configuration.minimumTLSVersion);
    switch (configuration.transportIPVersion)
    {
    case BRTransportIPVersionIPv4:
        config.protoVersionOverride = 4;
        break;
    case BRTransportIPVersionIPv6:
        config.protoVersionOverride = 6;
        break;
    default:
        config.protoVersionOverride = 0;
        break;
    }
    config.guiVersion = toStd(configuration.guiVersion);
    config.hwAddrOverride = toStd(configuration.hardwareAddressOverride);
    return config;
}

// MARK: - EstablishAnswer

void Client::EstablishAnswer::give(bool value)
{
    {
        std::lock_guard<std::mutex> lock(mutex);
        if (answered)
            return; // only the first answer counts
        answered = true;
        success = value;
    }
    condition.notify_all();
}

bool Client::EstablishAnswer::wait()
{
    std::unique_lock<std::mutex> lock(mutex);
    condition.wait(lock, [this] { return answered; });
    return success;
}

// MARK: - Client

Client::Client(id<BRBridgeClientHost> host)
    : host_(host)
{
}

Client::~Client()
{
    finishSession();
}

void Client::requestStop()
{
    stopRequested_.store(true);
    std::shared_ptr<EstablishAnswer> pending;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        pending = pendingAnswer_;
    }
    if (pending)
        pending->give(false);
    // Does nothing until the core allows calls from other threads; connect_run()
    // picks up stopRequested_ for that case.
    stop();
}

void Client::connect_run()
{
    if (stopRequested_.load())
        stop();
    OpenVPNClient::connect_run();
}

void Client::writePackets(NSArray<NSData *> *packets, NSArray<NSNumber *> *protocols)
{
    BRPacketPath *path;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        path = path_;
    }
    if (path)
        [path writePackets:packets protocols:protocols];
}

uint64_t Client::droppedPacketsToCore() const
{
    std::lock_guard<std::mutex> lock(mutex_);
    return droppedOnReleasedPaths_ + (path_ ? path_.droppedPackets : 0);
}

void Client::finishSession()
{
    BRPacketPath *path;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        path = path_;
        path_ = nil;
    }
    releasePath(path);
}

void Client::releasePath(BRPacketPath *path)
{
    if (!path)
        return;
    [path invalidateClosingCoreEnd:kBridgeClosesCoreEnd];
    std::lock_guard<std::mutex> lock(mutex_);
    droppedOnReleasedPaths_ += path.droppedPackets;
}

BRTunnelSettings *Client::collectedSettings()
{
    return [builder() build];
}

BRTunnelSettingsBuilder *Client::builder()
{
    if (!builder_)
        builder_ = [[BRTunnelSettingsBuilder alloc] init];
    return builder_;
}

// MARK: OpenVPNClient

bool Client::pause_on_connection_timeout()
{
    return false;
}

void Client::event(const openvpn::ClientAPI::Event &event)
{
    BRTunnelEvent *value = [[BRTunnelEvent alloc] initWithName:toNS(event.name)
                                                          info:toNS(event.info)
                                                         error:event.error
                                                         fatal:event.fatal];
    [host_ bridgeClientDidReceiveEvent:value];
}

void Client::acc_event(const openvpn::ClientAPI::AppCustomControlMessageEvent &)
{
    // Only sent for app custom protocols, which the bridge does not announce.
}

void Client::log(const openvpn::ClientAPI::LogInfo &info)
{
    std::string text = info.text;
    while (!text.empty() && (text.back() == '\n' || text.back() == '\r'))
        text.pop_back();
    [host_ bridgeClientDidLog:toNS(text)];
}

void Client::external_pki_cert_request(openvpn::ClientAPI::ExternalPKICertRequest &request)
{
    request.error = true;
    request.errorText = "external PKI is not supported";
}

void Client::external_pki_sign_request(openvpn::ClientAPI::ExternalPKISignRequest &request)
{
    request.error = true;
    request.errorText = "external PKI is not supported";
}

// MARK: TunBuilderBase

bool Client::tun_builder_new()
{
    builder_ = [[BRTunnelSettingsBuilder alloc] init];
    return true;
}

bool Client::tun_builder_set_layer(int layer)
{
    builder().layer = layer;
    return true;
}

bool Client::tun_builder_set_remote_address(const std::string &address, bool ipv6)
{
    builder().remoteAddress = toNS(address);
    builder().remoteAddressIPv6 = ipv6;
    return true;
}

bool Client::tun_builder_add_address(const std::string &address, int prefix_length, const std::string &gateway, bool ipv6, bool net30)
{
    [builder().addresses addObject:[[BRTunnelAddress alloc] initWithAddress:toNS(address)
                                                               prefixLength:prefix_length
                                                                    gateway:gateway.empty() ? nil : toNS(gateway)
                                                                       ipv6:ipv6
                                                                      net30:net30]];
    return true;
}

bool Client::tun_builder_set_route_metric_default(int metric)
{
    builder().defaultRouteMetric = metric;
    return true;
}

bool Client::tun_builder_reroute_gw(bool ipv4, bool ipv6, unsigned int flags)
{
    builder().rerouteGatewayIPv4 = ipv4;
    builder().rerouteGatewayIPv6 = ipv6;
    builder().rerouteGatewayFlags = static_cast<BRRedirectGatewayFlags>(flags);
    return true;
}

bool Client::tun_builder_add_route(const std::string &address, int prefix_length, int metric, bool ipv6)
{
    [builder().includedRoutes addObject:[[BRTunnelRoute alloc] initWithAddress:toNS(address) prefixLength:prefix_length metric:metric ipv6:ipv6]];
    return true;
}

bool Client::tun_builder_exclude_route(const std::string &address, int prefix_length, int metric, bool ipv6)
{
    [builder().excludedRoutes addObject:[[BRTunnelRoute alloc] initWithAddress:toNS(address) prefixLength:prefix_length metric:metric ipv6:ipv6]];
    return true;
}

bool Client::tun_builder_set_dns_options(const openvpn::DnsOptions &dns)
{
    NSMutableArray<BRDNSServer *> *servers = [NSMutableArray array];
    for (const auto &[priority, server] : dns.servers) // std::map: ordered by priority
    {
        NSMutableArray<BRDNSServerAddress *> *addresses = [NSMutableArray array];
        for (const auto &address : server.addresses)
            [addresses addObject:[[BRDNSServerAddress alloc] initWithAddress:toNS(address.address) port:address.port]];
        NSMutableArray<NSString *> *domains = [NSMutableArray array];
        for (const auto &domain : server.domains)
            [domains addObject:toNS(domain.domain)];
        [servers addObject:[[BRDNSServer alloc] initWithPriority:priority
                                                       addresses:addresses
                                                  resolveDomains:domains
                                                        security:toSecurity(server.dnssec)
                                                       transport:toTransport(server.transport)
                                                      serverName:toNS(server.sni)]];
    }
    NSMutableArray<NSString *> *searchDomains = [NSMutableArray array];
    for (const auto &domain : dns.search_domains)
        [searchDomains addObject:toNS(domain.domain)];
    builder().dns = [[BRDNSSettings alloc] initWithServers:servers searchDomains:searchDomains fromDHCPOptions:dns.from_dhcp_options];
    return true;
}

bool Client::tun_builder_set_mtu(int mtu)
{
    builder().mtu = mtu;
    return true;
}

bool Client::tun_builder_set_session_name(const std::string &name)
{
    builder().sessionName = toNS(name);
    return true;
}

bool Client::tun_builder_add_proxy_bypass(const std::string &bypass_host)
{
    [builder().proxyBypassHosts addObject:toNS(bypass_host)];
    return true;
}

bool Client::tun_builder_set_proxy_auto_config_url(const std::string &url)
{
    builder().proxyAutoConfigURL = toNS(url);
    return true;
}

bool Client::tun_builder_set_proxy_http(const std::string &host, int port)
{
    builder().httpProxy = [[BRProxyServer alloc] initWithHost:toNS(host) port:port];
    return true;
}

bool Client::tun_builder_set_proxy_https(const std::string &host, int port)
{
    builder().httpsProxy = [[BRProxyServer alloc] initWithHost:toNS(host) port:port];
    return true;
}

bool Client::tun_builder_add_wins_server(const std::string &address)
{
    [builder().winsServers addObject:toNS(address)];
    return true;
}

bool Client::tun_builder_set_allow_family(int af, bool allow)
{
    if (af == AF_INET)
        builder().allowIPv4 = allow;
    else if (af == AF_INET6)
        builder().allowIPv6 = allow;
    return true;
}

bool Client::tun_builder_set_allow_local_dns(bool allow)
{
    builder().allowLocalDNS = allow;
    return true;
}

int Client::tun_builder_establish()
{
    id<BRBridgeClientHost> host = host_;
    if (!host || stopRequested_.load())
        return -1;

    BRTunnelSettings *settings = [builder() build];

    __weak id<BRBridgeClientHost> weakHost = host;
    NSError *error = nil;
    BRPacketPath *path = [[BRPacketPath alloc] initWithHandler:^(NSArray<NSData *> *packets, NSArray<NSNumber *> *protocols) {
        [weakHost bridgeClientDidReadPackets:packets protocols:protocols];
    }
                                                         error:&error];
    if (!path)
    {
        [host bridgeClientDidLog:[NSString stringWithFormat:@"Bridge: cannot create the packet path: %@", error.localizedDescription]];
        return -1;
    }

    auto answer = std::make_shared<EstablishAnswer>();
    {
        std::lock_guard<std::mutex> lock(mutex_);
        pendingAnswer_ = answer;
    }
    if (stopRequested_.load())
        answer->give(false);
    [host bridgeClientRequestsEstablishWithSettings:settings
                                             answer:^(BOOL success) {
                                                 answer->give(success);
                                             }];
    const bool accepted = answer->wait();

    BRPacketPath *previous;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        pendingAnswer_.reset();
        previous = path_;
        if (accepted)
            path_ = path;
        else
            path_ = nil;
    }
    releasePath(previous);
    if (!accepted)
    {
        // The core never saw this descriptor, so both ends are ours to close.
        [path invalidateClosingCoreEnd:YES];
        return -1;
    }
    [path start];
    return path.coreDescriptor;
}

void Client::tun_builder_teardown(bool disconnect)
{
    BRPacketPath *path;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        path = path_;
        path_ = nil;
    }
    releasePath(path);
    [host_ bridgeClientDidTearDownDisconnecting:disconnect];
}

} // namespace bridge

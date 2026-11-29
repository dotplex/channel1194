// Compiles the OpenVPN 3 client library as a single translation unit.
//
// Upstream builds the client from client/ovpncli.cpp plus openvpn/crypto/data_epoch.cpp
// (cmake/findcoredeps.cmake, add_core_dependencies). Both are included here, unchanged,
// so that they see exactly the same definitions, including the ones ovpncli.cpp sets
// at its top (logging, debug levels, USE_TUN_BUILDER on iOS-family platforms).
//
// This file is Objective-C++ because the iOS-family code path of the core includes
// Foundation headers.
//
// It also holds the helpers of COpenVPN3Helpers.hpp that need core internals beyond
// the client API. They live here so that those internals are compiled once, with the
// definitions above, and not again in another target.

#include "COpenVPN3Config.h"

#include <client/ovpncli.cpp>
#include <openvpn/crypto/data_epoch.cpp>

#include "COpenVPN3Helpers.hpp"

#include <unordered_set>

namespace copenvpn3 {

namespace {

/// Keeps the core's log output on this thread off while in scope, whatever log the thread
/// has, and gives the thread its log back afterwards.
class LogSilence
{
  public:
    LogSilence()
        : saved_(openvpn::Log::global_log)
    {
        openvpn::Log::global_log = nullptr;
    }
    ~LogSilence()
    {
        openvpn::Log::global_log = saved_;
    }
    LogSilence(const LogSilence &) = delete;
    LogSilence &operator=(const LogSilence &) = delete;

  private:
    decltype(openvpn::Log::global_log) saved_;
};

/// Restores the core's process-wide table of allowed data-channel algorithms, which the
/// client options' constructor rewrites (CryptoAlgs::allow_default_dc_algs).
class AlgorithmTableRestore
{
  public:
    AlgorithmTableRestore()
        : saved_(openvpn::CryptoAlgs::algs)
    {
    }
    ~AlgorithmTableRestore()
    {
        openvpn::CryptoAlgs::algs = saved_;
    }
    AlgorithmTableRestore(const AlgorithmTableRestore &) = delete;
    AlgorithmTableRestore &operator=(const AlgorithmTableRestore &) = delete;

  private:
    decltype(openvpn::CryptoAlgs::algs) saved_;
};

/// Builds the client options from a copy of `options` as a connect does; true if the build
/// ends on the check of unused options, false if it succeeds or fails for another reason.
/// The copy, because the build marks the options it looks at as used.
bool endsOnUnusedOptions(const openvpn::OptionList &options, const openvpn::ClientOptions::Config &config)
{
    try
    {
        const openvpn::OptionList copy = options;
        const openvpn::ClientOptions::Ptr built(new openvpn::ClientOptions(copy, config));
        return false;
    }
    catch (const openvpn::ExceptionCode &e)
    {
        return e.code() == openvpn::Error::UNUSED_OPTIONS;
    }
    catch (const std::exception &)
    {
        return false;
    }
}

/// The directive name of an option, empty for an empty option.
const std::string &nameOf(const openvpn::Option &option)
{
    static const std::string none;
    return option.size() ? option.ref(0) : none;
}

} // namespace

std::string inlineClientCertificate(const std::string &profile)
{
    try
    {
        // The parser and the lookup the core uses when it loads the certificate for a
        // session (ParseClientConfig::parse, then the "cert" option's first argument).
        openvpn::OptionList options;
        const openvpn::ParseClientConfig config = openvpn::ParseClientConfig::parse(profile, nullptr, options);
        if (config.error())
            return std::string();
        return options.get_optional("cert", 1, openvpn::Option::MULTILINE);
    }
    catch (const std::exception &)
    {
        return std::string();
    }
}

std::vector<std::string> unusableDirectives(const openvpn::ClientAPI::Config &config)
{
    std::vector<std::string> names;
    const openvpn::InitProcess::Init init;
    const LogSilence silence;
    const AlgorithmTableRestore restore;
    try
    {
        // Read the profile as OpenVPNClientHelper::parse_config does for eval_config.
        openvpn::OptionList::KeyValueList keyValues;
        for (const auto &kv : config.contentList)
            keyValues.push_back(new openvpn::OptionList::KeyValue(kv.key, kv.value));
        openvpn::OptionList options;
        const openvpn::ParseClientConfig parsed = openvpn::ParseClientConfig::parse(config.content, &keyValues, options);
        if (parsed.error() || parsed.externalPki())
            return names;

        // The settings as OpenVPNClient::parse_extras and connect_setup pass them.
        openvpn::ClientOptions::Config settings;
        settings.clientconf.import_client_settings(config);
        settings.cli_stats.reset(new openvpn::SessionStats());
        settings.proto_context_options.reset(new openvpn::ProtoContextCompressionOptions());
        if (!config.compressionMode.empty())
            settings.proto_context_options->parse_compression_mode(config.compressionMode);
        settings.extra_peer_info = openvpn::PeerInfo::Set::new_from_foreign_set(config.peerInfo);

        // A key that needs a password cannot be loaded without it. Build without the client
        // certificate then, and mark its directives as used the way loading them does
        // (OpenSSLContext::Config::load: "cert" and "key" by get, "extra-certs" by cat).
        if (parsed.privateKeyPasswordRequired() && parsed.clientCertEnabled() && !settings.clientconf.disableClientCert)
        {
            settings.clientconf.disableClientCert = true;
            options.touch("cert");
            options.cat("extra-certs");
            options.touch("key");
        }

        if (!endsOnUnusedOptions(options, settings))
            return names;

        // The check classes each option by its own name and state, so a name is refused
        // exactly when the build still ends on the check with all other options marked as
        // used. The core's message is not parsed.
        std::unordered_set<std::string> tried;
        for (const auto &option : options)
        {
            const std::string &name = nameOf(option);
            if (!tried.insert(name).second)
                continue;
            openvpn::OptionList alone = options;
            for (const auto &other : alone)
                if (nameOf(other) != name)
                    other.touch();
            if (endsOnUnusedOptions(alone, settings))
                names.push_back(name);
        }
    }
    catch (const std::exception &)
    {
        names.clear();
    }
    // Failed loads leave entries in OpenSSL's per-thread error queue; later OpenSSL calls on
    // this thread must not find them.
    ERR_clear_error();
    return names;
}

} // namespace copenvpn3

// Helpers next to the client API that need core internals the API does not expose. They
// are compiled in COpenVPN3.mm, together with the core. This header includes no core
// header, so that COpenVPN3.mm can include it after the core's own sources.

#ifndef CORE_COPENVPN3_HELPERS_HPP
#define CORE_COPENVPN3_HELPERS_HPP

#include <string>
#include <vector>

namespace openvpn::ClientAPI {
struct Config;
}

namespace copenvpn3 {

/// The text of the profile's inline client certificate (the first argument of its "cert"
/// option), as the core's option parser reads it; empty when the profile has none or
/// cannot be read. Safe to call from any thread.
std::string inlineClientCertificate(const std::string &profile);

/// The names of the profile's directives that make the core end a connect as unused
/// options (handle_unused_options in openvpn/client/cliopt.hpp), in the order they first
/// appear, each once. Found by building the client options the way a connect does, from
/// `config` (the profile and the settings), without a session: no socket, no name lookup,
/// no thread, no log output. A key that needs a password is not loaded. Empty when there
/// are none, and when the build fails for any other reason, which this does not report.
/// Must not run at the same time as a connect in the same process: the build rewrites the
/// core's process-wide table of allowed data-channel algorithms, and this restores it
/// before it returns.
std::vector<std::string> unusableDirectives(const openvpn::ClientAPI::Config &config);

} // namespace copenvpn3

#endif // CORE_COPENVPN3_HELPERS_HPP

// The OpenVPN 3 client API (client/ovpncli.hpp) for targets that link COpenVPN3.
//
// The implementation is compiled once, in COpenVPN3. A target that includes this
// header must be compiled with coreCXXSettings from Package.swift, because the API
// header pulls in core and asio headers whose inline code depends on those settings.

#ifndef CORE_COPENVPN3_CLIENT_HPP
#define CORE_COPENVPN3_CLIENT_HPP

#include "COpenVPN3Config.h"

#include <client/ovpncli.hpp>

#include "COpenVPN3Helpers.hpp"

#endif // CORE_COPENVPN3_CLIENT_HPP

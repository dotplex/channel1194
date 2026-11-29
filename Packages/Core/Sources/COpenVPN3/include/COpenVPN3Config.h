/*
 * Guard for every translation unit that includes OpenVPN 3 core headers.
 *
 * The core changes its inline code and class layouts depending on preprocessor
 * definitions, so everything that includes core headers must be compiled with the
 * same set. That set lives in one place, coreCXXSettings in Package.swift. This header
 * stops the build if a target forgot to apply it. Include it before any core header.
 */

#ifndef CORE_COPENVPN3_CONFIG_H
#define CORE_COPENVPN3_CONFIG_H

#if !defined(COPENVPN3_CORE_SETTINGS)
#error "Compile this target with coreCXXSettings from Package.swift"
#endif

#if !defined(ASIO_STANDALONE) || !defined(USE_ASIO) || !defined(USE_OPENSSL) || !defined(HAVE_LZ4) \
    || !defined(USE_TUN_BUILDER)
#error "coreCXXSettings in Package.swift are incomplete"
#endif

#if defined(USE_MBEDTLS) || defined(USE_MBEDTLS_APPLE_HYBRID) || defined(USE_APPLE_SSL) \
    || defined(ENABLE_EXTERNAL_PKI) || defined(HAVE_XXHASH) || defined(HAVE_JSONCPP) || defined(ENABLE_OVPNDCO) \
    || defined(OPENVPN_EXTERNAL_TUN_FACTORY) || defined(OPENVPN_EXTERNAL_TRANSPORT_FACTORY)
#error "This build of the OpenVPN 3 core does not support this option"
#endif

#endif /* CORE_COPENVPN3_CONFIG_H */

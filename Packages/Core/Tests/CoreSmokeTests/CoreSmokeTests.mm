// Test only: smoke tests proving that LZ4, OpenSSL and the OpenVPN 3 client library
// are linked and work together. They use the library directly, not the bridge the app uses.

#import <XCTest/XCTest.h>

#include "COpenVPN3Client.hpp"

#include <lz4.h>

#include <openssl/crypto.h>
#include <openssl/evp.h>
#include <openssl/opensslv.h>
#include <openssl/x509.h>

#include <cstdlib>
#include <cstring>
#include <memory>
#include <string>
#include <vector>

namespace {

std::vector<unsigned char> patternBytes(size_t count)
{
    std::vector<unsigned char> bytes(count);
    for (size_t i = 0; i < count; ++i)
        bytes[i] = static_cast<unsigned char>((i * 7) % 61);
    return bytes;
}

// RAII helpers for the OpenSSL objects the tests create.
struct PKeyDeleter
{
    void operator()(EVP_PKEY *key) const { EVP_PKEY_free(key); }
};
struct MDContextDeleter
{
    void operator()(EVP_MD_CTX *context) const { EVP_MD_CTX_free(context); }
};
struct CipherContextDeleter
{
    void operator()(EVP_CIPHER_CTX *context) const { EVP_CIPHER_CTX_free(context); }
};
using CipherContext = std::unique_ptr<EVP_CIPHER_CTX, CipherContextDeleter>;

// Encrypts `plaintext` with an AEAD cipher; returns false on any failure.
bool aeadEncrypt(const char *cipherName, const std::vector<unsigned char> &key, const std::vector<unsigned char> &iv,
                 const std::vector<unsigned char> &aad, const std::vector<unsigned char> &plaintext,
                 std::vector<unsigned char> &ciphertext, unsigned char tag[16])
{
    EVP_CIPHER *cipher = EVP_CIPHER_fetch(nullptr, cipherName, nullptr);
    CipherContext context(EVP_CIPHER_CTX_new());
    int length = 0;
    int finalLength = 0;
    ciphertext.assign(plaintext.size(), 0);
    const bool ok = cipher && context
                    && EVP_EncryptInit_ex2(context.get(), cipher, key.data(), iv.data(), nullptr) == 1
                    && EVP_EncryptUpdate(context.get(), nullptr, &length, aad.data(), static_cast<int>(aad.size())) == 1
                    && EVP_EncryptUpdate(context.get(), ciphertext.data(), &length, plaintext.data(), static_cast<int>(plaintext.size())) == 1
                    && EVP_EncryptFinal_ex(context.get(), ciphertext.data() + length, &finalLength) == 1
                    && length + finalLength == static_cast<int>(plaintext.size())
                    && EVP_CIPHER_CTX_ctrl(context.get(), EVP_CTRL_AEAD_GET_TAG, 16, tag) == 1;
    EVP_CIPHER_free(cipher);
    return ok;
}

// Decrypts and checks the tag; returns false when the tag does not match.
bool aeadDecrypt(const char *cipherName, const std::vector<unsigned char> &key, const std::vector<unsigned char> &iv,
                 const std::vector<unsigned char> &aad, const std::vector<unsigned char> &ciphertext,
                 const unsigned char tag[16], std::vector<unsigned char> &plaintext)
{
    EVP_CIPHER *cipher = EVP_CIPHER_fetch(nullptr, cipherName, nullptr);
    CipherContext context(EVP_CIPHER_CTX_new());
    int length = 0;
    int finalLength = 0;
    plaintext.assign(ciphertext.size(), 0);
    const bool ok = cipher && context
                    && EVP_DecryptInit_ex2(context.get(), cipher, key.data(), iv.data(), nullptr) == 1
                    && EVP_CIPHER_CTX_ctrl(context.get(), EVP_CTRL_AEAD_SET_TAG, 16, const_cast<unsigned char *>(tag)) == 1
                    && EVP_DecryptUpdate(context.get(), nullptr, &length, aad.data(), static_cast<int>(aad.size())) == 1
                    && EVP_DecryptUpdate(context.get(), plaintext.data(), &length, ciphertext.data(), static_cast<int>(ciphertext.size())) == 1
                    && EVP_DecryptFinal_ex(context.get(), plaintext.data() + length, &finalLength) == 1;
    EVP_CIPHER_free(cipher);
    return ok;
}

// A synthetic profile: no real host, no keys. The server is identified by a
// made-up certificate fingerprint, so no CA certificate is needed.
const char *const syntheticProfile =
    "client\n"
    "dev tun\n"
    "proto udp\n"
    "remote vpn.example.com 1194\n"
    "nobind\n"
    "cipher AES-256-GCM\n"
    "data-ciphers AES-256-GCM:CHACHA20-POLY1305\n"
    "auth-user-pass\n"
    "peer-fingerprint "
    "00:11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF:"
    "00:11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF\n"
    "verb 3\n";

} // namespace

@interface CoreSmokeTests : XCTestCase
@end

@implementation CoreSmokeTests

- (void)testLZ4RoundTrip
{
    const std::vector<unsigned char> input = patternBytes(8192);
    std::vector<char> compressed(static_cast<size_t>(LZ4_compressBound(static_cast<int>(input.size()))));
    const int compressedSize = LZ4_compress_default(reinterpret_cast<const char *>(input.data()),
                                                    compressed.data(),
                                                    static_cast<int>(input.size()),
                                                    static_cast<int>(compressed.size()));
    XCTAssertGreaterThan(compressedSize, 0);
    XCTAssertLessThan(compressedSize, static_cast<int>(input.size()));

    std::vector<unsigned char> output(input.size());
    const int outputSize = LZ4_decompress_safe(compressed.data(),
                                               reinterpret_cast<char *>(output.data()),
                                               compressedSize,
                                               static_cast<int>(output.size()));
    XCTAssertEqual(outputSize, static_cast<int>(input.size()));
    XCTAssertTrue(output == input);
}

- (void)testOpenSSLVersion
{
    XCTAssertEqual(OPENSSL_VERSION_NUMBER, 0x30500090L);
    XCTAssertEqual(OpenSSL_version_num(), 0x30500090UL);
    XCTAssertTrue(std::strstr(OpenSSL_version(OPENSSL_VERSION), "OpenSSL 3.5.9") != nullptr, @"%s", OpenSSL_version(OPENSSL_VERSION));
}

- (void)testOpenSSLP384ECDSASignAndVerify
{
    std::unique_ptr<EVP_PKEY, PKeyDeleter> key(EVP_PKEY_Q_keygen(nullptr, nullptr, "EC", "P-384"));
    XCTAssertTrue(key != nullptr);

    std::string message = "message signed with P-384";
    unsigned char signature[256];
    size_t signatureLength = sizeof(signature);
    {
        std::unique_ptr<EVP_MD_CTX, MDContextDeleter> context(EVP_MD_CTX_new());
        XCTAssertEqual(EVP_DigestSignInit_ex(context.get(), nullptr, "SHA384", nullptr, nullptr, key.get(), nullptr), 1);
        XCTAssertEqual(EVP_DigestSign(context.get(), signature, &signatureLength,
                                      reinterpret_cast<const unsigned char *>(message.data()), message.size()), 1);
    }
    auto verify = [&](const std::string &text) {
        std::unique_ptr<EVP_MD_CTX, MDContextDeleter> context(EVP_MD_CTX_new());
        if (EVP_DigestVerifyInit_ex(context.get(), nullptr, "SHA384", nullptr, nullptr, key.get(), nullptr) != 1)
            return -1;
        return EVP_DigestVerify(context.get(), signature, signatureLength,
                                reinterpret_cast<const unsigned char *>(text.data()), text.size());
    };
    XCTAssertEqual(verify(message), 1);
    message[0] ^= 0x01;
    XCTAssertEqual(verify(message), 0, @"tampered message accepted");
}

- (void)roundTripWithCipher:(const char *)cipherName
{
    const std::vector<unsigned char> key = patternBytes(32);
    const std::vector<unsigned char> iv = patternBytes(12);
    const std::vector<unsigned char> aad = {'h', 'e', 'a', 'd', 'e', 'r'};
    const std::vector<unsigned char> plaintext = patternBytes(1000);
    std::vector<unsigned char> ciphertext;
    std::vector<unsigned char> decrypted;
    unsigned char tag[16];

    XCTAssertTrue(aeadEncrypt(cipherName, key, iv, aad, plaintext, ciphertext, tag), @"%s", cipherName);
    XCTAssertTrue(ciphertext != plaintext);
    XCTAssertTrue(aeadDecrypt(cipherName, key, iv, aad, ciphertext, tag, decrypted), @"%s", cipherName);
    XCTAssertTrue(decrypted == plaintext);

    tag[0] ^= 0x01;
    XCTAssertFalse(aeadDecrypt(cipherName, key, iv, aad, ciphertext, tag, decrypted), @"%s: tampered tag accepted", cipherName);
}

- (void)testOpenSSLAES256GCMRoundTrip
{
    [self roundTripWithCipher:"AES-256-GCM"];
}

- (void)testOpenSSLChaCha20Poly1305RoundTrip
{
    [self roundTripWithCipher:"ChaCha20-Poly1305"];
}

- (void)testOpenSSLUsesHardwareOnArm64
{
#if defined(__aarch64__)
    // OPENSSL_info reports the capability bits armcap.c detected (crypto/arm_arch.h):
    // AES (1 << 2), SHA-1 (1 << 3), SHA-256 (1 << 4), PMULL for GHASH (1 << 5).
    const char *settings = OPENSSL_info(OPENSSL_INFO_CPU_SETTINGS);
    XCTAssertTrue(settings != nullptr);
    const char *value = settings ? std::strstr(settings, "OPENSSL_armcap=0x") : nullptr;
    XCTAssertTrue(value != nullptr, @"%s", settings ? settings : "(null)");
    if (value)
    {
        const unsigned long caps = std::strtoul(value + std::strlen("OPENSSL_armcap=0x"), nullptr, 16);
        const unsigned long required = (1UL << 2) | (1UL << 3) | (1UL << 4) | (1UL << 5);
        XCTAssertEqual(caps & required, required, @"%s", settings);
    }
#else
    XCTSkip(@"hardware check only on arm64");
#endif
}

- (void)testNoBuildMachinePathIsCompiledIn
{
    XCTAssertEqualObjects(@(OpenSSL_version(OPENSSL_DIR)), @"OPENSSLDIR: \"/nonexistent/ssl\"");
    XCTAssertEqualObjects(@(OpenSSL_version(OPENSSL_ENGINES_DIR)), @"ENGINESDIR: \"/nonexistent/lib/engines-3\"");
    XCTAssertEqualObjects(@(OpenSSL_version(OPENSSL_MODULES_DIR)), @"MODULESDIR: \"/nonexistent/lib/ossl-modules\"");
    XCTAssertEqualObjects(@(OPENSSL_info(OPENSSL_INFO_CONFIG_DIR)), @"/nonexistent/ssl");
    XCTAssertEqualObjects(@(X509_get_default_cert_dir()), @"/nonexistent/ssl/certs");
    XCTAssertEqualObjects(@(OpenSSL_version(OPENSSL_CFLAGS)),
                          @"compiler: Swift package build, see Vendor/openssl-generated/manifest.json");
    for (int type : {OPENSSL_DIR, OPENSSL_ENGINES_DIR, OPENSSL_MODULES_DIR, OPENSSL_CFLAGS, OPENSSL_PLATFORM, OPENSSL_BUILT_ON})
    {
        NSString *text = @(OpenSSL_version(type));
        XCTAssertFalse([text containsString:@"/Users/"] || [text containsString:@"/private/"]
                           || [text containsString:@"/Applications/"],
                       @"%@", text);
    }
}

- (void)testClientAPIEvaluatesSyntheticProfile
{
    openvpn::ClientAPI::OpenVPNClientHelper helper;
    openvpn::ClientAPI::Config config;
    config.content = syntheticProfile;

    const openvpn::ClientAPI::EvalConfig result = helper.eval_config(config);
    XCTAssertFalse(result.error, @"%s", result.message.c_str());
    XCTAssertEqual(result.remoteHost, std::string("vpn.example.com"));
    XCTAssertEqual(result.remotePort, std::string("1194"));
    XCTAssertEqual(result.remoteProto, std::string("udp"));
    XCTAssertFalse(result.autologin);
    XCTAssertTrue(result.vpnCa.empty());
}

- (void)testClientAPIRejectsBrokenProfile
{
    openvpn::ClientAPI::OpenVPNClientHelper helper;
    openvpn::ClientAPI::Config config;
    config.content = "client\nremote vpn.example.com 1194\ncipher NOT-A-CIPHER\n<ca>\nnot a certificate\n";

    const openvpn::ClientAPI::EvalConfig result = helper.eval_config(config);
    XCTAssertTrue(result.error);
    XCTAssertFalse(result.message.empty());
}

- (void)testClientAPICryptoSelfTestAndPlatform
{
    openvpn::ClientAPI::OpenVPNClientHelper helper;
    const std::string report = helper.crypto_self_test();
    // With OpenSSL the core's crypto self test is empty (openvpn/crypto/selftest.hpp).
    XCTAssertTrue(report.empty(), @"%s", report.c_str());

    const std::string platform = openvpn::ClientAPI::OpenVPNClientHelper::platform();
    XCTAssertNotEqual(platform.find("3.11.8"), std::string::npos, @"%s", platform.c_str());
    XCTAssertNotEqual(platform.find("mac"), std::string::npos, @"%s", platform.c_str());
}

@end

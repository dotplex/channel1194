// THROWAWAY TEST MATERIAL. A self-signed P-256 client certificate that expired on
// 2025-02-22 12:00:00 UTC, made for these tests only and trusted by nothing: a key from
// `openssl ecparam -name prime256v1 -genkey`, then `openssl req -new
// -subj /CN=throwaway-test-expired` and `openssl ca -selfsign -startdate 250101000000Z
// -enddate 250222120000Z`. It protects nothing.

enum TestCertificates {
    static let expired = """
-----BEGIN CERTIFICATE-----
MIIBKTCB0AIBAjAKBggqhkjOPQQDAjAhMR8wHQYDVQQDDBZ0aHJvd2F3YXktdGVz
dC1leHBpcmVkMB4XDTI1MDEwMTAwMDAwMFoXDTI1MDIyMjEyMDAwMFowITEfMB0G
A1UEAwwWdGhyb3dhd2F5LXRlc3QtZXhwaXJlZDBZMBMGByqGSM49AgEGCCqGSM49
AwEHA0IABGs4P7NvugNw+d4N7JP89CaM7JPfQ/3+TQcm95+c1imCMN4ouKJmNd0y
MnCGQPMKIZt5JlYrZ08npyaS/UMCGw8wCgYIKoZIzj0EAwIDSAAwRQIhAKAQOHq8
gqZthqMHgqDFncjNoM8SmSkPVoyv57s/wpwwAiAVR9gDC3LdWYwnvQBqiZwC2Q37
xTNhxp7/KYkG6zrZlA==
-----END CERTIFICATE-----
"""
}

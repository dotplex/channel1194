// THROWAWAY TEST MATERIAL. Self-signed P-256 client certificates with chosen dates, made for
// these tests only and trusted by nothing: one key from `openssl ecparam -name prime256v1
// -genkey`, then per certificate `openssl req -new -subj /CN=throwaway-test-<name>` and
// `openssl ca -selfsign -startdate <date> -enddate <date>`. None of it protects anything.
// The same certificates as in the Core package's tests, which this target cannot import.

enum TestCertificates {
    /// Valid from 2026-01-01 00:00:00 UTC until 2125-02-22 12:00:00 UTC.
    static let valid = """
-----BEGIN CERTIFICATE-----
MIIBJzCBzgIBATAKBggqhkjOPQQDAjAfMR0wGwYDVQQDDBR0aHJvd2F3YXktdGVz
dC12YWxpZDAgFw0yNjAxMDEwMDAwMDBaGA8yMTI1MDIyMjEyMDAwMFowHzEdMBsG
A1UEAwwUdGhyb3dhd2F5LXRlc3QtdmFsaWQwWTATBgcqhkjOPQIBBggqhkjOPQMB
BwNCAARrOD+zb7oDcPneDeyT/PQmjOyT30P9/k0HJvefnNYpgjDeKLiiZjXdMjJw
hkDzCiGbeSZWK2dPJ6cmkv1DAhsPMAoGCCqGSM49BAMCA0gAMEUCIQCNMa288nR0
kKgFI5/EYjNpcghB+BrE1kGXL7mRqtK26gIgLrf5HEpJJaUzH1QLC14P9Ku1DEIq
33B9JxcjcMT6zgA=
-----END CERTIFICATE-----
"""

    /// Valid from 2025-01-01 00:00:00 UTC until 2025-02-22 12:00:00 UTC.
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

    /// Valid from 2125-03-03 12:00:00 UTC until 2126-03-03 12:00:00 UTC.
    static let notYetValid = """
-----BEGIN CERTIFICATE-----
MIIBKjCB0gIBAzAKBggqhkjOPQQDAjAgMR4wHAYDVQQDDBV0aHJvd2F3YXktdGVz
dC1mdXR1cmUwIhgPMjEyNTAzMDMxMjAwMDBaGA8yMTI2MDMwMzEyMDAwMFowIDEe
MBwGA1UEAwwVdGhyb3dhd2F5LXRlc3QtZnV0dXJlMFkwEwYHKoZIzj0CAQYIKoZI
zj0DAQcDQgAEazg/s2+6A3D53g3sk/z0Jozsk99D/f5NByb3n5zWKYIw3ii4omY1
3TIycIZA8wohm3kmVitnTyenJpL9QwIbDzAKBggqhkjOPQQDAgNHADBEAiAk63fM
Ged+c+s6DoD79I4FWN4n0ToTLI3i0E5Fvs2D7wIgQJmcN1ItZHcIrRGRaACuHQFr
VT5ZEORmvOa6mHm6yTY=
-----END CERTIFICATE-----
"""
}

extension TestProfiles {
    /// A profile whose client certificate is `certificate`, with a placeholder key. The
    /// app's check accepts it and reads the certificate's dates.
    static func with(certificate: String) -> String {
        make(["verb 3", "<cert>", certificate, "</cert>", "<key>", "placeholder-key-text", "</key>"],
             certificate: false)
    }
}

/// THROWAWAY TEST MATERIAL. A self-signed certificate and its unencrypted P-256 private key,
/// made with `openssl` for tests only and trusted by nothing; the same as in the Core
/// package's test material, which this target cannot import. The app's check needs a real
/// certificate and key to read which lines of a profile a connect would end on. None of it
/// protects anything.
enum TestKeyMaterial {
    static let certificate = """
-----BEGIN CERTIFICATE-----
MIIBMjCB2AIJAPWDfaoAruwBMAoGCCqGSM49BAMCMCAxHjAcBgNVBAMMFXRocm93
YXdheS10ZXN0LWNsaWVudDAgFw0yNjExMjQwMDU1NThaGA8yMTI2MTAzMTAwNTU1
OFowIDEeMBwGA1UEAwwVdGhyb3dhd2F5LXRlc3QtY2xpZW50MFkwEwYHKoZIzj0C
AQYIKoZIzj0DAQcDQgAErci5TaC72Zz0R//T1QqcXjvKRhxLgdjiBf+1hdCwWlon
wo5kszzal5yub7UGeJB9lZe7TehcQ0Rm0UrZQnjUsjAKBggqhkjOPQQDAgNJADBG
AiEAybiHJS+Gpw+YDZ1eN42uc7FN30O0JWsLqAe2r/ORI+MCIQD3KZYzDHtka0Aj
deexFWulez3g3jkgeTRa7bM0x6415Q==
-----END CERTIFICATE-----
"""

    static let plainKey = """
-----BEGIN EC PRIVATE KEY-----
MHcCAQEEIAIxHoqvvANHbL8YUhQW8aM3X1FiZaCPY94YEd1v7B3koAoGCCqGSM49
AwEHoUQDQgAErci5TaC72Zz0R//T1QqcXjvKRhxLgdjiBf+1hdCwWlonwo5kszza
l5yub7UGeJB9lZe7TehcQ0Rm0UrZQnjUsg==
-----END EC PRIVATE KEY-----
"""

    /// A client profile with the certificate (also as its CA), the key and `extra` lines.
    static func profile(extra: [String]) -> String {
        (["client", "dev tun", "remote vpn.example.net 1194 udp"] + extra
            + ["<ca>", certificate, "</ca>", "<cert>", certificate, "</cert>", "<key>", plainKey, "</key>"])
            .joined(separator: "\n") + "\n"
    }
}

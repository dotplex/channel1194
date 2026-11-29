// THROWAWAY TEST MATERIAL. Self-signed P-256 client certificates with chosen dates, made for
// these tests only and trusted by nothing: one key from `openssl ecparam -name prime256v1
// -genkey`, then per certificate `openssl req -new -subj /CN=throwaway-test-<name>` and
// `openssl ca -selfsign -startdate <date> -enddate <date>`. None of it protects anything.

import Foundation
import Shared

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
    static let validDates = dates("2026-01-01T00:00:00Z", "2125-02-22T12:00:00Z")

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
    static let expiredDates = dates("2025-01-01T00:00:00Z", "2025-02-22T12:00:00Z")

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
    static let notYetValidDates = dates("2125-03-03T12:00:00Z", "2126-03-03T12:00:00Z")

    private static func dates(_ notBefore: String, _ notAfter: String) -> CertificateValidity {
        let formatter = ISO8601DateFormatter()
        return CertificateValidity(notBefore: formatter.date(from: notBefore)!, notAfter: formatter.date(from: notAfter)!)
    }
}

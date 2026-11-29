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

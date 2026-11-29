// THROWAWAY TEST MATERIAL. A self-signed certificate and its P-256 private key, made with
// `openssl` for these tests only and trusted by nothing. The key appears unencrypted, as an
// encrypted PKCS #8 key and as an encrypted traditional PEM key; both encrypted forms use
// the password in `TestKeyMaterial.keyPassword`. A second self-signed certificate for the
// same key has expired. None of it protects anything.

public enum TestKeyMaterial {
    /// The password of both encrypted forms of the key.
    public static let keyPassword = "throwaway-key-password"

    public static let certificate = """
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

    /// The same key in a certificate that expired: valid from 2025-01-01 00:00:00 UTC until
    /// 2025-02-22 12:00:00 UTC. Made from `plainKey` with `openssl req -new -subj
    /// /CN=throwaway-test-expired-client` and `openssl ca -selfsign -startdate 20250101000000Z
    /// -enddate 20250222120000Z`.
    public static let expiredCertificate = """
-----BEGIN CERTIFICATE-----
MIIBNjCB3gIBATAKBggqhkjOPQQDAjAoMSYwJAYDVQQDDB10aHJvd2F3YXktdGVz
dC1leHBpcmVkLWNsaWVudDAeFw0yNTAxMDEwMDAwMDBaFw0yNTAyMjIxMjAwMDBa
MCgxJjAkBgNVBAMMHXRocm93YXdheS10ZXN0LWV4cGlyZWQtY2xpZW50MFkwEwYH
KoZIzj0CAQYIKoZIzj0DAQcDQgAErci5TaC72Zz0R//T1QqcXjvKRhxLgdjiBf+1
hdCwWlonwo5kszzal5yub7UGeJB9lZe7TehcQ0Rm0UrZQnjUsjAKBggqhkjOPQQD
AgNHADBEAh9r9Th5DkhDuyfIl69sLk7uhpOXJdA4thvnZn7cv2NuAiEAgAvdaNSL
1pzSd67sQqf2vQuRlt8tb3JM4mjkXzIy548=
-----END CERTIFICATE-----
"""

    public static let plainKey = """
-----BEGIN EC PRIVATE KEY-----
MHcCAQEEIAIxHoqvvANHbL8YUhQW8aM3X1FiZaCPY94YEd1v7B3koAoGCCqGSM49
AwEHoUQDQgAErci5TaC72Zz0R//T1QqcXjvKRhxLgdjiBf+1hdCwWlonwo5kszza
l5yub7UGeJB9lZe7TehcQ0Rm0UrZQnjUsg==
-----END EC PRIVATE KEY-----
"""

    /// `openssl pkcs8 -topk8 -v2 aes-256-cbc`
    public static let encryptedPKCS8Key = """
-----BEGIN ENCRYPTED PRIVATE KEY-----
MIHeMEkGCSqGSIb3DQEFDTA8MBsGCSqGSIb3DQEFDDAOBAhUcb827SyOFwICCAAw
HQYJYIZIAWUDBAEqBBC4XMTGW+niYDDPJypHULtsBIGQ/ReRqXX5107/ff7z5eZy
XVjVLFIbALGRStHc8t6ZKMocZ7pYU1sR1b8wuyGifxDwlJXADwxTXFMQWCj3hSbn
yMoj33hUHDul6gYGYz2eEkTD8S0DfHp4kpXQeGAzF6hWbYjE/dNtTjm8a1BoVac7
XbEqzOtYdXeD8B1uf3Td/clOCLl/nfWkVwGQ0kflrBHp
-----END ENCRYPTED PRIVATE KEY-----
"""

    /// `openssl ec -aes256`
    public static let encryptedTraditionalKey = """
-----BEGIN EC PRIVATE KEY-----
Proc-Type: 4,ENCRYPTED
DEK-Info: AES-256-CBC,491723675DD57115FC07530DC8ADDEFA

NsBl+EynmMJuGEsrcuuxvDWJEGJrcA/YyKOHeJ0msnU1YRG2A952vW7i+oV4XOhv
u12eL5C+81Jf2GIu2U5tysciQdO0WTQPibBUDq1taW2vgJ0IWzZsf5TB4MGLO3cL
WFQiDPIm45OSh5/GQjLs/Fjc58UN2rOfGkH5N83m48M=
-----END EC PRIVATE KEY-----
"""

    /// A client profile with `certificate` (also as its CA) and `key`. Its remote is a
    /// closed port on the loopback address, so a connect is refused at once and retried.
    public static func profile(key: String, extra: String = "", certificate: String = Self.certificate) -> String {
        "client\ndev tun\nremote 127.0.0.1 9 tcp\n\(extra)<ca>\n\(certificate)\n</ca>\n<cert>\n\(certificate)\n</cert>\n"
            + "<key>\n\(key)\n</key>\n"
    }
}

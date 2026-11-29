import XCTest

@testable import Shared
@testable import TunnelCore

final class EventMappingTests: XCTestCase {
    func testSteps() {
        let expected: [(String, TunnelStatus.ConnectStep?)] = [
            ("RESOLVE", .resolving), ("WAIT", .contacting), ("CONNECTING", .contacting), ("GET_CONFIG", .authenticating),
            ("ASSIGN_IP", .authenticating), ("AUTH_PENDING", .authenticating), ("CONNECTED", .connected),
            ("RECONNECTING", .reconnecting), ("RESUME", .reconnecting), ("PAUSE", .paused),
            ("DISCONNECTED", .disconnected), ("INFO", nil), ("WARN", nil),
        ]
        for (name, step) in expected {
            XCTAssertEqual(EventMapping.step(for: name), step, name)
        }
    }

    func testLogLines() {
        XCTAssertEqual(EventMapping.logLine(for: CoreEvent(name: "RESOLVE")), "Resolving server address")
        XCTAssertEqual(EventMapping.logLine(for: CoreEvent(name: "CONNECTED", info: "x")), "Connected")
        XCTAssertEqual(EventMapping.logLine(for: CoreEvent(name: "PAUSE", info: "sleep")), "Paused (sleep)")
        XCTAssertNil(EventMapping.logLine(for: CoreEvent(name: "INFO", info: "x")))
        XCTAssertEqual(EventMapping.logLine(for: CoreEvent(name: "TRANSPORT_ERROR",
                                                           info: "DNS resolve error on 'vpn.example.net' for UDP session",
                                                           isError: true)),
                       "Server name could not be resolved")
        XCTAssertEqual(EventMapping.logLine(for: CoreEvent(name: "AUTH_FAILED", isError: true, isFatal: true)),
                       "Sign-in rejected by the server")
        XCTAssertEqual(EventMapping.logLine(for: CoreEvent(name: "RELAY_ERROR", isError: true, isFatal: true)),
                       "Error RELAY_ERROR")
    }

    func testFatalEventFailures() {
        let context = FailureContext(madeProgress: true)
        let expected: [(String, TunnelFailure.Reason)] = [
            ("AUTH_FAILED", .authenticationRejected), ("SESSION_EXPIRED", .authenticationRejected),
            ("CERT_VERIFY_FAIL", .serverCertificateRejected), ("TLS_VERSION_MIN", .tlsFailure),
            ("TLS_ALERT_PROTOCOL_VERSION", .tlsFailure), ("TLS_ALERT_HANDSHAKE_FAILURE", .tlsFailure),
            ("TLS_ALERT_UNKNOWN_CA", .clientCertificateRejected), ("TLS_ALERT_CERTIFICATE_EXPIRED", .clientCertificateRejected),
            ("CONNECTION_TIMEOUT", .serverTimeout), ("TUN_SETUP_FAILED", .unsupportedServerConfiguration),
            ("NEED_CREDS", .credentialsRequired), ("DYNAMIC_CHALLENGE", .unsupportedSignIn),
            ("PROXY_NEED_CREDS", .unsupportedSignIn), ("PEM_PASSWORD_FAIL", .privateKeyPasswordRejected),
            ("CLIENT_HALT", .serverEndedSession), ("PROXY_ERROR", .other), ("SOMETHING_NEW", .other),
        ]
        for (name, reason) in expected {
            let failure = EventMapping.failure(forFatal: CoreEvent(name: name, info: "info", isError: true, isFatal: true),
                                               context: context)
            XCTAssertEqual(failure.reason, reason, name)
            XCTAssertEqual(failure.detail, "\(name): info")
        }
    }

    func testTimeoutRefinement() {
        let timeout = CoreEvent(name: "CONNECTION_TIMEOUT", isError: true, isFatal: true)
        XCTAssertEqual(EventMapping.failure(forFatal: timeout, context: FailureContext(resolveFailed: true)).reason, .serverNotResolved)
        XCTAssertEqual(EventMapping.failure(forFatal: timeout, context: FailureContext(networkUsable: false)).reason, .networkUnavailable)
        XCTAssertEqual(EventMapping.failure(forFatal: timeout, context: FailureContext()).reason, .serverTimeout)
    }

    func testFirstConnectTimeoutFailure() {
        XCTAssertEqual(EventMapping.timeoutFailure(context: FailureContext(), seconds: 30),
                       TunnelFailure(.serverTimeout, detail: "no connection after 30 s"))
        XCTAssertEqual(EventMapping.timeoutFailure(context: FailureContext(resolveFailed: true), seconds: 30).reason, .serverNotResolved)
        XCTAssertEqual(EventMapping.timeoutFailure(context: FailureContext(networkUsable: false), seconds: 30).reason, .networkUnavailable)
        XCTAssertNil(EventMapping.logLine(for: .authenticationRejected))
    }

    func testSessionEndFailures() {
        let progressed = FailureContext(madeProgress: true)
        XCTAssertEqual(EventMapping.failure(forSessionEndLabel: "NETWORK_UNAVAILABLE", message: "Network Unavailable",
                                            context: progressed).reason, .networkUnavailable)
        XCTAssertEqual(EventMapping.failure(forSessionEndLabel: "", message: "option error", context: FailureContext()),
                       TunnelFailure(.profileInvalid, detail: "option error"))
        XCTAssertEqual(EventMapping.failure(forSessionEndLabel: "", message: "odd", context: progressed),
                       TunnelFailure(.other, detail: "odd"))
        XCTAssertEqual(EventMapping.failure(forSessionEndLabel: "PEM_PASSWORD_FAIL", message: "", context: FailureContext()).reason,
                       .privateKeyPasswordRejected)
    }

    // MARK: Sign-in

    func testAuthFailedDependsOnWhatWasSent() {
        let event = CoreEvent(name: "AUTH_FAILED", info: "bad credentials", isError: true, isFatal: true)
        let withoutCredentials = FailureContext(madeProgress: true)
        let withCredentials = FailureContext(madeProgress: true, sentCredentials: true)
        XCTAssertEqual(EventMapping.failure(forFatal: event, context: withoutCredentials),
                       TunnelFailure(.authenticationRejected, detail: "AUTH_FAILED: bad credentials"))
        XCTAssertEqual(EventMapping.failure(forFatal: event, context: withCredentials),
                       TunnelFailure(.credentialsRejected, detail: "AUTH_FAILED: bad credentials"))
        XCTAssertEqual(EventMapping.logLine(for: event, context: withoutCredentials), "Sign-in rejected by the server")
        XCTAssertEqual(EventMapping.logLine(for: event, context: withCredentials),
                       "User name, password or challenge answer rejected by the server")
        let bare = CoreEvent(name: "AUTH_FAILED", isError: true, isFatal: true)
        XCTAssertEqual(EventMapping.failure(forFatal: bare, context: withCredentials).reason, .credentialsRejected)
    }

    func testAuthFailedWithoutSharedCipher() {
        // What an OpenVPN 2.6 server sends after "AUTH_FAILED,", and variants of it.
        let texts = ["Data channel cipher negotiation failed (no shared cipher)",
                     "data channel cipher negotiation failed (No Shared Cipher)",
                     "  Data channel cipher negotiation failed",
                     "no shared cipher"]
        for text in texts {
            let event = CoreEvent(name: "AUTH_FAILED", info: text, isError: true, isFatal: true)
            for context in [FailureContext(), FailureContext(sentCredentials: true)] {
                let failure = EventMapping.failure(forFatal: event, context: context)
                XCTAssertEqual(failure.reason, .unsupportedServerConfiguration, text)
                XCTAssertEqual(failure.detail, "AUTH_FAILED: \(text)")
                XCTAssertEqual(EventMapping.logLine(for: event, context: context),
                               "No data-channel cipher in common with the server")
            }
        }
        XCTAssertFalse(EventMapping.isNoSharedCipher("cipher AES-256-GCM"))
        XCTAssertFalse(EventMapping.isNoSharedCipher(""))
        // Only AUTH_FAILED carries this meaning.
        let expired = CoreEvent(name: "SESSION_EXPIRED", info: "no shared cipher", isError: true, isFatal: true)
        XCTAssertEqual(EventMapping.failure(forFatal: expired, context: FailureContext(sentCredentials: true)).reason,
                       .authenticationRejected)
    }

    func testSignInEvents() {
        let context = FailureContext(madeProgress: true, sentCredentials: true)
        let expected: [(String, TunnelFailure.Reason, String)] = [
            ("NEED_CREDS", .credentialsRequired, "The server asks for credentials"),
            ("DYNAMIC_CHALLENGE", .unsupportedSignIn, "The server asks for a sign-in step that is not supported"),
            ("PROXY_NEED_CREDS", .unsupportedSignIn, "The server asks for a sign-in step that is not supported"),
            ("SESSION_EXPIRED", .authenticationRejected, "Sign-in rejected by the server"),
            ("PEM_PASSWORD_FAIL", .privateKeyPasswordRejected, "The private key password was not accepted"),
        ]
        for (name, reason, line) in expected {
            let event = CoreEvent(name: name, info: "CRV1:R:x:y:z", isError: true, isFatal: true)
            XCTAssertEqual(EventMapping.failure(forFatal: event, context: context).reason, reason, name)
            XCTAssertEqual(EventMapping.logLine(for: event, context: context), line, name)
        }
    }

    func testPrivateKeyDecryptErrorAtSessionEnd() {
        let pkcs8 = "PKey::parse_pem: error in private key:: error:1C800064:Provider routines::bad decrypt / "
            + "error:11800074:PKCS12 routines::pkcs12 cipherfinal error"
        let traditional = "PKey::parse_pem: error in private key:: error:1C800064:Provider routines::bad decrypt / "
            + "error:04800065:PEM routines::bad decrypt"
        let emptyPassword = "PKey::parse_pem: error in private key:: error:0480006D:PEM routines::bad password read"
        for context in [FailureContext(), FailureContext(madeProgress: true)] {
            XCTAssertEqual(EventMapping.failure(forSessionEndLabel: "", message: pkcs8, context: context),
                           TunnelFailure(.privateKeyPasswordRejected, detail: pkcs8))
            XCTAssertEqual(EventMapping.failure(forSessionEndLabel: "PEM_PASSWORD_FAIL", message: traditional, context: context),
                           TunnelFailure(.privateKeyPasswordRejected, detail: "PEM_PASSWORD_FAIL: \(traditional)"))
            XCTAssertEqual(EventMapping.failure(forSessionEndLabel: "", message: emptyPassword, context: context).reason,
                           .privateKeyPasswordRejected)
        }
        // A damaged key is no password matter, nor is a bad decrypt elsewhere.
        let damaged = "PKey::parse_pem: error in private key:: error:1E08010C:DECODER routines::unsupported"
        XCTAssertEqual(EventMapping.failure(forSessionEndLabel: "", message: damaged, context: FailureContext()).reason,
                       .profileInvalid)
        XCTAssertEqual(EventMapping.failure(forSessionEndLabel: "", message: "bad decrypt", context: FailureContext()).reason,
                       .profileInvalid)
        XCTAssertEqual(EventMapping.logLine(forSessionEnd: .privateKeyPasswordRejected), "The private key password was not accepted")
        XCTAssertNil(EventMapping.logLine(forSessionEnd: .profileInvalid))
    }

    func testHandshakeSummary() {
        let line = "SSL Handshake: peer certificate: CN=server, 2048 bit RSA, cipher: TLS_AES_256_GCM_SHA384          "
            + "TLSv1.3 Kx=any      Au=any   Enc=AESGCM(256)            Mac=AEAD"
        XCTAssertEqual(EventMapping.handshakeSummary(fromLog: line), "TLS 1.3, TLS_AES_256_GCM_SHA384")
        let ecdhe = "SSL Handshake: peer certificate: CN=server, 256 bit EC, group:prime256v1, cipher: ECDHE-ECDSA-AES256-GCM-SHA384 TLSv1.2 Kx=ECDH"
        XCTAssertEqual(EventMapping.handshakeSummary(fromLog: ecdhe), "TLS 1.2, ECDHE-ECDSA-AES256-GCM-SHA384")
        XCTAssertNil(EventMapping.handshakeSummary(fromLog: "Contacting 192.0.2.1:1194 via UDP"))
        XCTAssertNil(EventMapping.handshakeSummary(fromLog: "SSL Handshake: cipher: "))
    }
}

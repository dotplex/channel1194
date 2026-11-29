// A known starting state for the interface tests, honoured only in simulator builds.
//
// Launch arguments:
//   --test-mode                 fresh settings, profiles in memory, a quick stand-in
//   --test-profile Name@host[/kind[/stored[/certificate]]]
//                               adds a profile (port 1194, UDP); repeat for more, in order.
//                               `kind` is how it signs in (default certificate):
//                                 certificate     the certificate only
//                                 password        certificate, user name and password
//                                 password-only   user name and password, no certificate
//                                 no-save         certificate, user name and password; the
//                                                 profile does not allow saving passwords
//                                 fixed-user      certificate, password; the profile fixes the
//                                                 user name "alice"
//                                 code            as password, with a static challenge whose
//                                                 answer is shown while typed
//                                 hidden-code     as code, with the answer hidden
//                                 key-password    certificate with a password on its key
//                                 both-passwords  key-password and password together
//                                 in-profile      certificate, user name and password in the
//                                                 profile itself
//                               `stored` is what is kept for it (default nothing): "saved"
//                               keeps the user name "jane" and the password "secret" for each
//                               password it asks for, by the rule for saving; "user" keeps
//                               only the user name; empty keeps nothing
//                               `certificate` gives the client certificate's dates (default
//                               none, as for a profile whose dates are unknown), all at
//                               12:00 UTC: "valid" until 22 February 2125, "expired" on
//                               22 February 2025, "not-yet-valid" from 3 March 2125;
//                               "recent" from 30 days before the launch until two years
//                               after it, for the store screenshots
//   --test-step-delay ms        the stand-in's time per connecting step (default 200)
//   --test-stop-delay ms        the stand-in's time to disconnect (default 100)
//   --test-appearance light|dark  the appearance, for screenshots (the tvOS simulator
//                               cannot switch its own from the command line)
//   --test-fail-save            the next save of a profile fails (adding or renaming)
//   --test-fail-remove          the next removal of a profile fails
//   --test-fail-load            the first load of the profiles fails; Try Again succeeds
//   --test-reconnect-after ms   a session reconnects by itself this long after it first
//                               connected, once
//   --test-reconnect-for ms     how long that reconnect takes (default 2000)
//   --test-log-lines count      a session writes this many extra lines to its log when it
//                               first connects
//   --test-import-no-address    each Add Profile screen first finds no network address;
//                               Try Again succeeds
//   --test-import-cannot-listen each Add Profile screen first cannot start its listener;
//                               Try Again succeeds
//   --test-import-shown-address address
//                               Add Profile shows this address instead of the real one, to
//                               check the layout with the longest one; the page still listens
//                               on 127.0.0.1
//   --test-start-outside-after ms
//                               this long after the profiles are seeded, the session of the
//                               first profile starts as the system starts it from tvOS
//                               Settings or by Connect On Demand: directly on the stand-in,
//                               without sign-in values, not through the app's Connect
//
// A host ending in ".invalid" fails while connecting and one ending in ".silent" does not
// answer, as the stand-in defines; so do the password and key password "wrong" and the
// code "000000". The stand-in reads the stored
// credentials from the test mode's secret store. The import page listens on 127.0.0.1 only,
// so that test runs open no port in the Mac's network.

#if targetEnvironment(simulator)

import AppCore
import Foundation
import ImportServer
import Shared
import SwiftUI

@MainActor
struct TestMode {
    let models: AppModels
    let colorScheme: ColorScheme?
    /// Where the import page listens: 127.0.0.1 only, with a first failure if asked.
    let importListening: ImportSession.Listening
    /// The address Add Profile shows instead of the real one, if given.
    let importShownAddress: String?
    private let backend: StandInVPNBackend
    private let secretStore: InMemorySecretStore
    private let profiles: [SeededProfile]
    private let failSave: Bool
    private let failRemove: Bool
    private let failLoad: Bool
    private let startOutsideAfter: Int?

    private struct InjectedFailure: Error {}

    /// A profile of `--test-profile`.
    private struct SeededProfile {
        var name: String
        var host: String
        var signIn: SignInRequirements
        var credentials: StoredCredentials?
        var certificateValidity: CertificateValidity?

        /// Reads "Name@host[/kind[/stored[/certificate]]]"; nil for anything else.
        init?(_ value: String) {
            guard let separator = value.lastIndex(of: "@") else { return nil }
            name = String(value[..<separator])
            let parts = value[value.index(after: separator)...].split(separator: "/", omittingEmptySubsequences: false)
            host = String(parts[0])
            guard parts.count <= 4, let signIn = Self.requirements(parts.count > 1 ? String(parts[1]) : "certificate") else {
                return nil
            }
            self.signIn = signIn
            switch parts.count > 2 ? String(parts[2]) : nil {
            case nil, "":
                credentials = nil
            case "user":
                credentials = StoredCredentials(userName: "jane")
            case "saved":
                // By the rule for saving: only what the profile asks for and allows to keep.
                let save = signIn.allowsPasswordSave
                credentials = StoredCredentials(
                    userName: signIn.userNameAndPassword && signIn.lockedUserName == nil ? "jane" : nil,
                    password: save && signIn.userNameAndPassword ? "secret" : nil,
                    privateKeyPassword: save && signIn.privateKeyPassword ? "secret" : nil)
            default:
                return nil
            }
            switch parts.count > 3 ? String(parts[3]) : nil {
            case nil: certificateValidity = nil
            case "valid": certificateValidity = Self.validity("2026-01-01T12:00:00Z", "2125-02-22T12:00:00Z")
            case "expired": certificateValidity = Self.validity("2025-01-01T12:00:00Z", "2025-02-22T12:00:00Z")
            case "not-yet-valid": certificateValidity = Self.validity("2125-03-03T12:00:00Z", "2126-03-03T12:00:00Z")
            case "recent":
                let now = Date()
                certificateValidity = CertificateValidity(notBefore: now.addingTimeInterval(-30 * 86_400),
                                                          notAfter: now.addingTimeInterval(730 * 86_400))
            default: return nil
            }
        }

        private static func validity(_ notBefore: String, _ notAfter: String) -> CertificateValidity? {
            let formatter = ISO8601DateFormatter()
            guard let start = formatter.date(from: notBefore), let end = formatter.date(from: notAfter) else { return nil }
            return CertificateValidity(notBefore: start, notAfter: end)
        }

        private static func requirements(_ kind: String) -> SignInRequirements? {
            switch kind {
            case "certificate":
                .certificate
            case "password":
                SignInRequirements(clientCertificate: true, userNameAndPassword: true)
            case "password-only":
                SignInRequirements(userNameAndPassword: true)
            case "no-save":
                SignInRequirements(clientCertificate: true, userNameAndPassword: true, allowsPasswordSave: false)
            case "fixed-user":
                SignInRequirements(clientCertificate: true, userNameAndPassword: true, lockedUserName: "alice")
            case "code":
                SignInRequirements(clientCertificate: true, userNameAndPassword: true,
                                   staticChallenge: StaticChallenge(text: "Enter the code from your authenticator app",
                                                                    echo: true))
            case "hidden-code":
                SignInRequirements(clientCertificate: true, userNameAndPassword: true,
                                   staticChallenge: StaticChallenge(text: "One-time code", echo: false))
            case "key-password":
                SignInRequirements(clientCertificate: true, privateKeyPassword: true)
            case "both-passwords":
                SignInRequirements(clientCertificate: true, userNameAndPassword: true, privateKeyPassword: true)
            case "in-profile":
                SignInRequirements(clientCertificate: true, embeddedCredentials: true)
            default:
                nil
            }
        }
    }

    init?(arguments: [String]) {
        guard arguments.contains("--test-mode") else { return nil }
        func values(after flag: String) -> [String] {
            arguments.indices.compactMap { index in
                arguments[index] == flag && index + 1 < arguments.count ? arguments[index + 1] : nil
            }
        }
        profiles = values(after: "--test-profile").compactMap(SeededProfile.init)
        let stepDelay = values(after: "--test-step-delay").last.flatMap(Int.init) ?? 200
        let stopDelay = values(after: "--test-stop-delay").last.flatMap(Int.init) ?? 100
        failSave = arguments.contains("--test-fail-save")
        failRemove = arguments.contains("--test-fail-remove")
        failLoad = arguments.contains("--test-fail-load")
        startOutsideAfter = values(after: "--test-start-outside-after").last.flatMap(Int.init)
        let reconnectAfter = values(after: "--test-reconnect-after").last.flatMap(Int.init)
        let reconnectFor = values(after: "--test-reconnect-for").last.flatMap(Int.init) ?? 2000
        let extraLogLines = values(after: "--test-log-lines").last.flatMap(Int.init) ?? 0
        if arguments.contains("--test-import-no-address") {
            importListening = .loopbackOnlyAfterFailure(.noNetworkAddress)
        } else if arguments.contains("--test-import-cannot-listen") {
            importListening = .loopbackOnlyAfterFailure(.couldNotListen)
        } else {
            importListening = .loopbackOnly
        }
        importShownAddress = values(after: "--test-import-shown-address").last
        switch values(after: "--test-appearance").last {
        case "light": colorScheme = .light
        case "dark": colorScheme = .dark
        default: colorScheme = nil
        }

        let suite = "TestMode"
        UserDefaults().removePersistentDomain(forName: suite)
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        let snapshotURL = URL.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
            .appending(path: "LastSessionLog.plist", directoryHint: .notDirectory)
        secretStore = InMemorySecretStore()
        backend = StandInVPNBackend(defaults: defaults, snapshotURL: snapshotURL, secretStore: secretStore,
                                    timing: .automatic(step: .milliseconds(stepDelay), stop: .milliseconds(stopDelay)))
        if let reconnectAfter {
            backend.automaticReconnect = .init(after: .milliseconds(reconnectAfter), duration: .milliseconds(reconnectFor))
        }
        backend.extraLogLines = max(0, extraLogLines)
        models = AppModels(backend: backend, secretStore: secretStore, defaults: defaults,
                           snapshotURL: snapshotURL, pollInterval: .milliseconds(250))
    }

    /// Stores the profiles and their credentials, as if added on consecutive days up to
    /// today, then arms the failures and the start from outside asked for.
    func seed() async {
        let now = Date()
        var firstHandle: VPNConfigurationHandle?
        for (index, entry) in profiles.enumerated() {
            let added = now.addingTimeInterval(-Double(profiles.count - 1 - index) * 86_400)
            let profile = Profile(name: entry.name, serverHost: entry.host, serverPort: 1194,
                                  transportProtocol: "UDP", added: added, signIn: entry.signIn,
                                  certificateValidity: entry.certificateValidity)
            try? secretStore.setData(Data("client\n".utf8), for: profile.secretKey)
            if let credentials = entry.credentials, let data = try? credentials.encoded() {
                try? secretStore.setData(data, for: profile.credentialsKey)
            }
            let handle = try? await backend.save(profile, handle: nil)
            if firstHandle == nil { firstHandle = handle }
        }
        if failSave { backend.nextSaveError = InjectedFailure() }
        if failRemove { backend.nextRemoveError = InjectedFailure() }
        if failLoad { backend.nextLoadError = InjectedFailure() }
        if let startOutsideAfter, let firstHandle {
            Task { [backend] in
                try? await Task.sleep(for: .milliseconds(max(0, startOutsideAfter)))
                try? await backend.start(firstHandle, signIn: nil)
            }
        }
    }
}

#endif

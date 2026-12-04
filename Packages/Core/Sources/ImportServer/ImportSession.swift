// One import session, as long as the Add Profile screen is open: the listener, the page,
// and the round's key pair and code. The screen calls start() when it appears and stop()
// when it goes, and shows whatever `state` says.
//
// The address shown is the device's IPv4 address in the local network or, on a network
// without IPv4, its IPv6 address (see `LocalAddress.choose(from:)`). While it runs, the
// session follows the network: a new address in the local network, also one of the other
// family, becomes a new invitation with the same key pair and code (an address change is
// none of the reasons to replace them), and the page keeps answering at the old address
// while it is still the device's. Without an address the session fails and starts again
// by itself when one returns, with a new key pair and code; a page loaded before is then
// told to reload when it sends. A listener that fails after it was ready fails the
// session. A profile under review is kept through all of this; the next round starts
// afresh.
//
// When an accepted profile asks for something the page can usefully take (see
// `SignInRequirements.asksOnImportPage`), the round's key pair and code stay alive for one
// more upload: the sign-in details the user types on the page. While they are expected,
// `expectsCredentials` is true; when they arrive, the candidate in `.received` is replaced
// by one that carries them. The key pair and the code are discarded after that upload,
// after five failed decryptions in the round (both uploads count towards the same five),
// with stopExpectingCredentials(), on a new round and when the session stops or its
// listener ends.
//
// A round that five failed decryptions end is followed at once by a new key pair and code,
// but the session then refuses every upload for a pause, without trying to open it and
// without counting it: 2 seconds after the first such round, doubling with each further one
// in a row up to 32 seconds, then 60 seconds for every further one. The count of such
// rounds goes back to zero when a profile is accepted and when the session stops. Without
// the pause, anyone in the network could fetch the page and guess five codes per round for
// as long as the screen is open.

import AppCore
import Foundation
import Observation
import Shared

@MainActor
@Observable
public final class ImportSession {
    public enum State: Equatable, Sendable {
        /// Not started, or stopped. Nothing listens.
        case stopped
        /// Finding the address and opening the listener.
        case starting
        /// Waiting for a profile. A new invitation replaces the old one after five failed
        /// uploads, and after startNewRound(). After five failed uploads, uploads are
        /// refused for a pause before the new invitation takes any.
        case waiting(Invitation)
        /// A profile arrived and passed the check. No further profile is taken until
        /// startNewRound(); stop() ends the session. While `expectsCredentials` is true, the
        /// page may still send the sign-in details, and the candidate is then replaced by
        /// one that carries them.
        case received(ProfileCandidate)
        case failed(Failure)
    }

    /// What the screen shows for the phone or laptop.
    public struct Invitation: Equatable, Sendable {
        /// The address to type, for example "http://192.0.2.23:8080", or with an IPv6
        /// address in brackets, "http://[2001:db8::23]:8080".
        public let address: String
        /// Six digits.
        public let code: String

        /// The code in two groups of three, for example "482 913".
        public var spacedCode: String {
            "\(code.prefix(3)) \(code.dropFirst(3))"
        }

        /// The text for the QR code: the address, "#" and the code. A browser keeps the part
        /// after "#" to itself.
        public var qrText: String {
            "\(address)#\(code)"
        }

        /// `address` in two lines for a screen too narrow for it in one, broken after a colon
        /// between two groups of the IPv6 address in brackets, where the longer line is
        /// shortest; the first line keeps the colon. Nil for an address without such a colon,
        /// such as one with an IPv4 address.
        public static func lines(of address: String) -> (first: String, second: String)? {
            let characters = Array(address)
            guard let open = characters.firstIndex(of: "["),
                  let close = characters[open...].firstIndex(of: "]") else { return nil }
            var best: (index: Int, length: Int)?
            for index in (open + 2)..<max(open + 2, close - 1) where characters[index] == ":"
                && characters[index - 1] != ":" && characters[index + 1] != ":" {
                let length = max(index + 1, characters.count - index - 1)
                if best == nil || length < best!.length { best = (index, length) }
            }
            guard let best else { return nil }
            return (String(characters[...best.index]), String(characters[(best.index + 1)...]))
        }
    }

    public enum Failure: Error, Equatable, Sendable {
        /// The device has no address in a local network that another device could reach:
        /// neither a usable IPv4 address nor a unique local or global IPv6 address.
        case noNetworkAddress
        /// The listener could not be opened or failed, or the page's resources are missing.
        case couldNotListen
    }

    /// Where the page listens. Everything but `localNetwork` is for tests and the
    /// simulator's test mode.
    public enum Listening: Equatable, Sendable {
        /// On every interface, showing the device's address in the local network.
        case localNetwork
        #if targetEnvironment(simulator) || os(macOS)
        /// On 127.0.0.1 only, showing that address, so that nothing in the network can reach
        /// the page. Exists only in simulator and Mac builds, never on a device.
        case loopbackOnly
        /// As `loopbackOnly`, but the session's first start fails with `failure`; Try Again
        /// then succeeds. Exists only in simulator and Mac builds, never on a device.
        case loopbackOnlyAfterFailure(Failure)
        /// On ::1 only, showing that address, so that the page is reached over IPv6 without
        /// opening a port in the network. Exists only in simulator and Mac builds, never on a
        /// device.
        case loopbackIPv6Only
        #endif
    }

    public let appName: String
    public let deviceName: String
    public private(set) var state: State = .stopped
    /// The profile under review may still get its sign-in details from the page. False in
    /// every state but `.received`.
    public private(set) var expectsCredentials = false

    /// For tests: where the address comes from and what tells the session to ask again, how
    /// the server listens, and a tap on its bytes.
    struct Options {
        var address: @Sendable () -> NetworkAddress? = { LocalAddress.primaryAddress() }
        /// Starts observing the network path; nil observes nothing.
        var observePath: (@MainActor (@escaping @MainActor () -> Void) -> any PathObserving)? = {
            NetworkPathObserver(onChange: $0)
        }
        /// Asked once per start: true makes that start's listener fail.
        var listenerFails: @Sendable () -> Bool = { false }
        var code: @Sendable () -> String = { UploadReceiver.randomCode() }
        /// The time that the pause after failed attempts is measured with.
        var now: @Sendable () -> ContinuousClock.Instant = { .now }
        var server = HTTPServer.Configuration()
        var tap: HTTPServer.Tap?
    }

    @ObservationIgnored private let options: Options
    @ObservationIgnored private(set) var server: HTTPServer?
    @ObservationIgnored private var site: ImportSite?
    @ObservationIgnored private var receiver: UploadReceiver?
    @ObservationIgnored private var address: NetworkAddress?
    /// Addresses shown earlier for the current listener; a page loaded from one of them
    /// still works while it can reach the device.
    @ObservationIgnored private var earlierAddresses: Set<NetworkAddress> = []
    @ObservationIgnored private var port: UInt16?
    @ObservationIgnored private var pathObserver: (any PathObserving)?
    /// Counts the observers started, so that a late report of an ended one is dropped.
    @ObservationIgnored private var pathObservations = 0
    /// Changes on every start and stop, so that a late result of an earlier start is dropped.
    @ObservationIgnored private var generation = 0
    /// Rounds ended by failed attempts since a profile was last accepted or the session started.
    @ObservationIgnored private var exhaustedRounds = 0
    /// Until when uploads are refused after the last round ended by failed attempts.
    @ObservationIgnored private var pauseEnd: ContinuousClock.Instant?

    /// - Parameter listening: where the page listens; anything but the default is for tests
    ///   and the simulator's test mode.
    public convenience init(appName: String, deviceName: String, listening: Listening = .localNetwork) {
        var options = Options()
        switch listening {
        case .localNetwork:
            break
        #if targetEnvironment(simulator) || os(macOS)
        case .loopbackOnly:
            options.listenOnLoopbackOnly(.ipv4)
        case .loopbackOnlyAfterFailure(let failure):
            options.listenOnLoopbackOnly(.ipv4)
            let first = FirstTime()
            switch failure {
            case .noNetworkAddress: options.address = { first.check() ? nil : .loopbackIPv4 }
            case .couldNotListen: options.listenerFails = { first.check() }
            }
        case .loopbackIPv6Only:
            options.listenOnLoopbackOnly(.ipv6)
        #endif
        }
        self.init(appName: appName, deviceName: deviceName, options: options)
    }

    init(appName: String, deviceName: String, options: Options) {
        self.appName = appName
        self.deviceName = deviceName
        self.options = options
    }

    /// Starts listening and following the network, and makes the first key pair and code.
    /// Does nothing while the session runs; after a failure it tries again.
    public func start() {
        switch state {
        case .stopped, .failed: break
        case .starting, .waiting, .received: return
        }
        if pathObserver == nil, let observePath = options.observePath {
            pathObservations += 1
            let observation = pathObservations
            pathObserver = observePath { [weak self] in
                // A report still queued after stop() belongs to an observer that has ended.
                guard let self, self.pathObservations == observation, self.pathObserver != nil else { return }
                self.pathChanged()
            }
        }
        begin()
    }

    /// Stops listening and following the network, and discards the key pair and the code.
    public func stop() {
        generation += 1
        pathObserver?.cancel()
        pathObserver = nil
        tearDown()
        exhaustedRounds = 0
        pauseEnd = nil
        state = .stopped
    }

    /// Takes no sign-in details for the profile under review any more and discards the key
    /// pair and the code: call it before the profile is added, so that the candidate cannot
    /// change after it was read. A page that sends later is told that the Apple TV did not
    /// take them. Does nothing when none are expected.
    public func stopExpectingCredentials() {
        guard expectsCredentials else { return }
        receiver = nil
        expectsCredentials = false
    }

    /// A new key pair and code, and uploads are taken again: after the user cancelled on the
    /// review screen, or to try again. Starts the session if it is stopped or failed, and
    /// again if its listener ended while a profile was under review.
    public func startNewRound() {
        switch state {
        case .stopped, .failed: start()
        case .starting: break
        case .waiting, .received: server == nil ? begin() : newRound()
        }
    }

    private func begin() {
        tearDown()
        generation += 1
        let generation = generation
        state = .starting

        guard let address = options.address() else {
            state = .failed(.noNetworkAddress)
            return
        }
        let site: ImportSite
        do {
            site = try ImportSite.load(appName: appName, deviceName: deviceName)
        } catch {
            state = .failed(.couldNotListen)
            return
        }
        var configuration = options.server
        if options.listenerFails() {
            configuration.preferredPorts = []
            configuration.fallsBackToAnyPort = false
        }
        let server = HTTPServer(configuration: configuration, tap: options.tap, onFailure: { [weak self] in
            Task { @MainActor in self?.listenerFailed(generation: generation) }
        }, handler: { [weak self] request in
            await self?.respond(to: request) ?? .bare(status: 503)
        })
        self.server = server
        self.site = site
        self.address = address
        Task { [weak self] in
            let port = try? await server.start()
            guard let self, self.generation == generation else {
                server.stop()
                return
            }
            guard let port else {
                self.tearDown()
                self.state = .failed(.couldNotListen)
                return
            }
            self.port = port
            self.newRound()
        }
    }

    /// Ends the listener and the round after a failure. A profile under review stays, and
    /// the next round starts the listener again.
    private func fail(_ failure: Failure) {
        generation += 1
        tearDown()
        if case .received = state { return }
        state = .failed(failure)
    }

    private func listenerFailed(generation: Int) {
        guard generation == self.generation else { return }
        fail(.couldNotListen)
    }

    /// Looks at the address again after the network path changed.
    private func pathChanged() {
        let current = options.address()
        switch state {
        case .stopped:
            return
        case .failed(.noNetworkAddress):
            if current != nil { begin() }
        case .failed(.couldNotListen):
            // Trying again is up to the user, unless there is no address at all.
            if current == nil { state = .failed(.noNetworkAddress) }
        case .starting, .waiting, .received:
            guard let current else {
                if case .received = state, server == nil { return }
                fail(.noNetworkAddress)
                return
            }
            guard let address, current != address else { return }
            earlierAddresses.insert(address)
            earlierAddresses.remove(current)
            self.address = current
            if case .waiting = state, let receiver, let port {
                state = .waiting(Invitation(address: current, port: port, code: receiver.code))
            }
        }
    }

    private func tearDown() {
        server?.stop()
        server = nil
        site = nil
        receiver = nil
        expectsCredentials = false
        address = nil
        earlierAddresses = []
        port = nil
    }

    private func newRound() {
        guard let address, let port else { return }
        let receiver = UploadReceiver(code: options.code())
        self.receiver = receiver
        expectsCredentials = false
        state = .waiting(Invitation(address: address, port: port, code: receiver.code))
    }

    // MARK: Pause after failed attempts

    /// The pause after the given number of rounds in a row that failed attempts ended:
    /// 2, 4, 8, 16 and 32 seconds, then 60 seconds.
    static func pause(afterExhaustedRounds rounds: Int) -> Duration {
        rounds >= 6 ? .seconds(60) : .seconds(1 << max(rounds, 1))
    }

    /// Starts the pause after a round that failed attempts ended.
    private func roundEndedByFailedAttempts() {
        exhaustedRounds += 1
        pauseEnd = options.now() + Self.pause(afterExhaustedRounds: exhaustedRounds)
    }

    private func profileAccepted() {
        exhaustedRounds = 0
        pauseEnd = nil
    }

    private var isPaused: Bool {
        guard let pauseEnd else { return false }
        return options.now() < pauseEnd
    }

    // MARK: Requests

    /// The Host values accepted: the invitation's address and the ones it replaced, each
    /// with the port; in simulator and Mac builds, where the page may listen on loopback
    /// only, also the loopback addresses and name.
    var allowedHosts: ImportSite.AllowedHosts {
        guard let address, let port else { return .none }
        var hosts = ImportSite.AllowedHosts(port: port, addresses: earlierAddresses.union([address]))
        #if targetEnvironment(simulator) || os(macOS)
        hosts.addresses.formUnion([.loopbackIPv4, .loopbackIPv6])
        hosts.names = ["localhost"]
        #endif
        return hosts
    }

    func respond(to request: HTTPRequest) -> HTTPResponse {
        guard let site else { return .bare(status: 503) }
        switch site.route(request, hosts: allowedHosts) {
        case .response(let response): return response
        case .file(let file): return site.fileResponse(file)
        case .page:
            // During a review the key pair is only for the page that sent the profile.
            guard case .waiting = state else { return site.page(publicKey: nil) }
            return site.page(publicKey: receiver?.publicKey)
        case .upload(let body):
            switch UploadReceiver.kind(of: body) {
            case .credentials: return receiveCredentials(body, site: site)
            case .profile, nil: return receive(body, site: site)
            }
        }
    }

    private func receive(_ body: Data, site: ImportSite) -> HTTPResponse {
        let policy = site.contentSecurityPolicy
        guard case .waiting = state, var receiver else {
            return ImportSite.errorResponse(status: 409, reason: "already-received", policy: policy)
        }
        if isPaused {
            // Not opened and not counted. A page loaded before the round changed is told to
            // reload, as at any other time.
            if Self.namesKey(body), !receiver.isSealedToThisKey(body) {
                return ImportSite.errorResponse(status: 410, reason: "code-expired", policy: policy)
            }
            return ImportSite.errorResponse(status: 429, reason: "too-many-attempts", policy: policy)
        }
        let result = receiver.open(body)
        self.receiver = receiver
        let opened: UploadReceiver.Opened
        switch result {
        case .failure(.malformed):
            return ImportSite.errorResponse(status: 400, reason: "bad-request", policy: policy)
        case .failure(.staleKey):
            return ImportSite.errorResponse(status: 410, reason: "code-expired", policy: policy)
        case .failure(.decryption):
            guard receiver.isExhausted else {
                return ImportSite.errorResponse(status: 403, reason: "wrong-code", policy: policy)
            }
            newRound()
            roundEndedByFailedAttempts()
            return ImportSite.errorResponse(status: 410, reason: "code-expired", policy: policy)
        case .success(let value):
            opened = value
        }

        let message = opened.message
        let answer: UploadAnswer
        let candidate: ProfileCandidate?
        switch ProfileCheck.check(message.file, fileName: message.fileName, typedName: message.typedName) {
        case .success(let accepted):
            answer = .acceptedProfile(accepted.signIn)
            candidate = accepted
        case .failure(let refusal):
            answer = .refused(refusal)
            candidate = nil
        }
        guard let sealed = try? UploadReceiver.sealAnswer(answer.json(), with: opened.answerKey) else {
            return ImportSite.errorResponse(status: 400, reason: "bad-request", policy: policy)
        }
        if let candidate {
            // The key pair and the code stay for the sign-in details if the page asks for
            // them, with the round's count of failed decryptions; otherwise they are spent.
            // The next round makes new ones.
            let expects = candidate.signIn.asksOnImportPage
            self.receiver = expects ? receiver : nil
            expectsCredentials = expects
            profileAccepted()
            state = .received(candidate)
        }
        return sealedResponse(sealed, site: site)
    }

    /// The second upload: the sign-in details for the profile under review. Taken once.
    private func receiveCredentials(_ body: Data, site: ImportSite) -> HTTPResponse {
        let policy = site.contentSecurityPolicy
        // A page loaded before a new round sealed its upload to an earlier key. A body too
        // short to name a key is left to the checks below.
        if Self.namesKey(body), let receiver, !receiver.isSealedToThisKey(body) {
            return ImportSite.errorResponse(status: 410, reason: "code-expired", policy: policy)
        }
        guard expectsCredentials, case .received(var candidate) = state, var receiver else {
            return ImportSite.errorResponse(status: 409, reason: "sign-in-not-expected", policy: policy)
        }
        let result = receiver.openCredentials(body)
        self.receiver = receiver
        let opened: UploadReceiver.OpenedCredentials
        switch result {
        case .failure(.malformed):
            return ImportSite.errorResponse(status: 400, reason: "bad-request", policy: policy)
        case .failure(.staleKey):
            return ImportSite.errorResponse(status: 410, reason: "code-expired", policy: policy)
        case .failure(.decryption):
            guard receiver.isExhausted else {
                return ImportSite.errorResponse(status: 403, reason: "wrong-code", policy: policy)
            }
            stopExpectingCredentials()
            roundEndedByFailedAttempts()
            return ImportSite.errorResponse(status: 410, reason: "code-expired", policy: policy)
        case .success(let value):
            opened = value
        }

        let acceptable = opened.message.isAcceptable
        let answer: UploadAnswer = acceptable ? .accepted : .refusedCredentials
        guard let sealed = try? UploadReceiver.sealAnswer(answer.json(), with: opened.answerKey) else {
            return ImportSite.errorResponse(status: 400, reason: "bad-request", policy: policy)
        }
        if acceptable {
            candidate.credentials = opened.message.credentials(for: candidate.signIn)
            stopExpectingCredentials()
            state = .received(candidate)
        }
        return sealedResponse(sealed, site: site)
    }

    /// Whether `body` is long enough to name the key it was sealed to.
    private static func namesKey(_ body: Data) -> Bool {
        body.count >= UploadProtocol.headerLength + UploadProtocol.tagLength
    }

    private func sealedResponse(_ sealed: Data, site: ImportSite) -> HTTPResponse {
        let json = Data("{\"sealed\":\"\(sealed.base64EncodedString())\"}".utf8)
        return site.response(status: 200, contentType: "application/json", body: json)
    }
}

extension SignInRequirements {
    /// The import page has a second step for this profile: it asks for a user name that the
    /// profile does not fix, or allows saving and asks for a password of either kind. The
    /// answer to a static challenge, and a password that may not be saved, are asked on the
    /// Apple TV at each connect and never on the page. Page/page.js applies the same rule.
    var asksOnImportPage: Bool {
        (userNameAndPassword && lockedUserName == nil) || canSavePasswords
    }
}

#if targetEnvironment(simulator) || os(macOS)
/// True on the first call only. Thread-safe, for the options' closures.
private final class FirstTime: @unchecked Sendable {
    private let lock = NSLock()
    private var called = false

    func check() -> Bool {
        lock.withLock {
            defer { called = true }
            return !called
        }
    }
}
#endif

extension ImportSession.Invitation {
    /// The invitation for `address` and `port`; an IPv6 address stands in brackets.
    init(address: NetworkAddress, port: UInt16, code: String) {
        self.init(address: "http://\(address.urlHost):\(port)", code: code)
    }
}

extension ImportSession.Options {
    /// The loopback address of `family` only, 127.0.0.1 or ::1, as address and as
    /// listener, without following the network.
    mutating func listenOnLoopbackOnly(_ family: NetworkAddress.Family) {
        let loopback: NetworkAddress = family == .ipv4 ? .loopbackIPv4 : .loopbackIPv6
        address = { loopback }
        observePath = nil
        server.loopbackOnly = family
    }
}

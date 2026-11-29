// The seams of the session engine: what it needs from the packet tunnel provider, from the
// VPN client and from the network path. Real implementations live here too; tests use
// fakes.

import Bridge
import Foundation
import Network
import NetworkExtension
import Shared

// MARK: - Host

/// What the engine needs from the packet tunnel provider. The engine calls these on its
/// queue; completions may be called on any thread.
public protocol TunnelHost: AnyObject {
    /// setTunnelNetworkSettings(_:completionHandler:)
    func applyNetworkSettings(_ settings: NEPacketTunnelNetworkSettings?,
                              completion: @escaping @Sendable ((any Error)?) -> Void)
    /// packetFlow.readPackets(completionHandler:)
    func readPackets(completion: @escaping @Sendable ([Data], [NSNumber]) -> Void)
    /// packetFlow.writePackets(_:withProtocols:)
    func writePackets(_ packets: [Data], protocols: [NSNumber])
    /// The provider's `reasserting` property.
    func setReasserting(_ reasserting: Bool)
    /// cancelTunnelWithError(_:)
    func cancelTunnel(with error: (any Error)?)
}

// MARK: - Client

/// Transport statistics as plain values.
public struct SessionStatistics: Equatable, Sendable {
    public var bytesIn: Int64
    public var bytesOut: Int64

    public init(bytesIn: Int64 = 0, bytesOut: Int64 = 0) {
        self.bytesIn = bytesIn
        self.bytesOut = bytesOut
    }
}

/// Connection information as plain values; empty strings mean "not known".
public struct SessionConnectionInfo: Equatable, Sendable {
    public var serverHost: String
    public var serverPort: String
    public var serverProtocol: String
    public var tunnelAddressIPv4: String
    public var tunnelAddressIPv6: String

    public init(serverHost: String = "", serverPort: String = "", serverProtocol: String = "",
                tunnelAddressIPv4: String = "", tunnelAddressIPv6: String = "") {
        self.serverHost = serverHost
        self.serverPort = serverPort
        self.serverProtocol = serverProtocol
        self.tunnelAddressIPv4 = tunnelAddressIPv4
        self.tunnelAddressIPv6 = tunnelAddressIPv6
    }
}

/// How the session ended.
public struct SessionEnd: Equatable, Sendable {
    public var isError: Bool
    /// The core's error label, such as "NETWORK_UNAVAILABLE"; may be empty.
    public var label: String
    public var message: String

    public init(isError: Bool, label: String = "", message: String = "") {
        self.isError = isError
        self.label = label
        self.message = message
    }
}

/// A VPN session as the engine sees it. Methods may be called from any thread.
public protocol SessionClient: AnyObject, Sendable {
    func connect()
    func stop()
    func pause(reason: String)
    func resume()
    func reconnect(afterSeconds seconds: Int)
    func writePackets(_ packets: [Data], protocols: [NSNumber])
    var statistics: SessionStatistics { get }
    var connectionInfo: SessionConnectionInfo? { get }
}

/// Receives what a SessionClient reports, on the queue given to the factory.
public protocol SessionClientDelegate: AnyObject {
    func sessionClient(didReceive event: CoreEvent)
    /// Call `completion` exactly once, from any thread.
    func sessionClient(establishWith configuration: TunnelNetworkConfiguration,
                       completion: @escaping @Sendable (Bool) -> Void)
    func sessionClient(didReceivePackets packets: [Data], protocols: [NSNumber])
    func sessionClient(didLog message: String)
    func sessionClient(didTearDownDisconnecting disconnecting: Bool)
    /// Called once, last.
    func sessionClient(didFinishWith end: SessionEnd)
}

/// Creates the client for one session. The delegate is held weakly and called on `queue`.
public typealias SessionClientFactory = @Sendable (TunnelConfiguration, any SessionClientDelegate, DispatchQueue) -> any SessionClient

/// SessionClient on top of Bridge's TunnelClient.
final class BridgeSessionClient: NSObject, SessionClient, TunnelClientDelegate, @unchecked Sendable {
    // `client` is set once in init; `delegate` is touched only on the delegate queue.
    private var client: TunnelClient!
    private weak var delegate: (any SessionClientDelegate)?

    init(configuration: TunnelConfiguration, delegate: any SessionClientDelegate, queue: DispatchQueue) {
        self.delegate = delegate
        super.init()
        client = TunnelClient(configuration: configuration, delegate: self, delegateQueue: queue)
    }

    static let factory: SessionClientFactory = { configuration, delegate, queue in
        BridgeSessionClient(configuration: configuration, delegate: delegate, queue: queue)
    }

    func connect() { client.connect() }
    func stop() { client.stop() }
    func pause(reason: String) { client.pause(reason: reason) }
    func resume() { client.resume() }
    func reconnect(afterSeconds seconds: Int) { client.reconnect(afterSeconds: seconds) }
    func writePackets(_ packets: [Data], protocols: [NSNumber]) { client.writePackets(packets, withProtocols: protocols) }

    var statistics: SessionStatistics {
        let statistics = client.transportStatistics
        return SessionStatistics(bytesIn: statistics.bytesIn, bytesOut: statistics.bytesOut)
    }

    var connectionInfo: SessionConnectionInfo? {
        client.connectionInfo.map {
            SessionConnectionInfo(serverHost: $0.serverHost, serverPort: $0.serverPort, serverProtocol: $0.serverProtocol,
                                  tunnelAddressIPv4: $0.tunnelAddressIPv4, tunnelAddressIPv6: $0.tunnelAddressIPv6)
        }
    }

    // MARK: TunnelClientDelegate (on the delegate queue)

    func tunnelClient(_ client: TunnelClient, didReceive event: TunnelEvent) {
        delegate?.sessionClient(didReceive: CoreEvent(name: event.name, info: event.info,
                                                      isError: event.isError, isFatal: event.isFatal))
    }

    func tunnelClient(_ client: TunnelClient, establishTunnelWith settings: TunnelSettings,
                      completionHandler: @escaping @Sendable (Bool) -> Void) {
        guard let delegate else {
            completionHandler(false)
            return
        }
        delegate.sessionClient(establishWith: TunnelNetworkConfiguration(settings), completion: completionHandler)
    }

    func tunnelClient(_ client: TunnelClient, didReceivePackets packets: [Data], protocols: [NSNumber]) {
        delegate?.sessionClient(didReceivePackets: packets, protocols: protocols)
    }

    func tunnelClient(_ client: TunnelClient, didFinishWith status: TunnelSessionStatus) {
        delegate?.sessionClient(didFinishWith: SessionEnd(isError: status.isError, label: status.status, message: status.message))
    }

    func tunnelClient(_ client: TunnelClient, didLogMessage message: String) {
        delegate?.sessionClient(didLog: message)
    }

    func tunnelClient(_ client: TunnelClient, didTearDownTunnelDisconnecting disconnecting: Bool) {
        delegate?.sessionClient(didTearDownDisconnecting: disconnecting)
    }
}

// MARK: - Profile check

/// What a profile needs from the user to sign in, as far as the session is concerned.
public struct SignInNeeds: Equatable, Sendable {
    /// A user name and password are asked for (the core's "not autologin").
    public var userNameAndPassword: Bool
    /// The user name the profile fixes, if any; then only the password is asked.
    public var lockedUserName: String?
    /// The profile has a static challenge, answered together with the password.
    public var staticChallenge: Bool
    /// The private key is protected by a password.
    public var privateKeyPassword: Bool

    public init(userNameAndPassword: Bool = false, lockedUserName: String? = nil, staticChallenge: Bool = false,
                privateKeyPassword: Bool = false) {
        self.userNameAndPassword = userNameAndPassword
        self.lockedUserName = lockedUserName
        self.staticChallenge = staticChallenge
        self.privateKeyPassword = privateKeyPassword
    }

    /// Nothing to ask: a client certificate, or user name and password in the profile.
    public static let nothing = SignInNeeds()
}

/// The result of reading a profile before connecting.
public enum ProfileCheck: Equatable, Sendable {
    /// The core can use the profile once it has what the profile needs.
    case usable(SignInNeeds)
    /// The core cannot read the profile; the message says why.
    case invalid(String)
}

public typealias ProfileChecker = @Sendable (String) -> ProfileCheck

enum BridgeProfileChecker {
    /// Reads the text the session hands the core, so that the directives it ignores do not
    /// count. A profile stored before the import checked for unusable directives may have
    /// some; the session does not start with it.
    static let check: ProfileChecker = { text in
        let directives = ProfileDirectives.scan(text)
        let evaluation = ProfileEvaluation.evaluate(profile: directives.coreText(for: text))
        if evaluation.isError { return .invalid(evaluation.message) }
        if evaluation.externalPKI { return .invalid("no client certificate and key in the profile") }
        if !evaluation.unusableDirectives.isEmpty {
            return .invalid(unusableDirectivesDetail(evaluation.unusableDirectives))
        }
        return .usable(needs(evaluation, directives))
    }

    /// The detail of a start that ends on unusable directives: their names, never arguments.
    static func unusableDirectivesDetail(_ names: [String]) -> String {
        "lines the core refuses: " + names.joined(separator: ", ")
    }

    /// What the profile needs: the core's reading, corrected where the core takes the file
    /// name of `auth-user-pass name` for a locked user name. Then only a `setenv USERNAME`
    /// locks it, as the app sees it at import.
    static func needs(_ evaluation: ProfileEvaluation, _ directives: ProfileDirectives) -> SignInNeeds {
        let userNameAndPassword = !evaluation.isAutologin
        var lockedUserName: String?
        if userNameAndPassword {
            lockedUserName = directives.userPassFromFile ? directives.setenvUserName : evaluation.userLockedUsername
        }
        // The core ignores a static challenge when no user name and password are asked.
        return SignInNeeds(userNameAndPassword: userNameAndPassword,
                           lockedUserName: lockedUserName.flatMap { $0.isEmpty ? nil : $0 },
                           staticChallenge: userNameAndPassword && !evaluation.staticChallenge.isEmpty,
                           privateKeyPassword: evaluation.privateKeyPasswordRequired)
    }
}

// MARK: - Network path

/// The state of the device's network path, without the tunnel's own interface.
public struct NetworkPathState: Equatable, Sendable {
    public var isUsable: Bool
    /// The name of the interface the path uses, such as "en0"; nil when unknown.
    public var interfaceName: String?

    public init(isUsable: Bool, interfaceName: String? = nil) {
        self.isUsable = isUsable
        self.interfaceName = interfaceName
    }
}

/// Reports changes of the network path.
public protocol NetworkPathObserving: AnyObject, Sendable {
    /// Starts reporting on `queue`; the first report is the current state.
    func start(queue: DispatchQueue, handler: @escaping @Sendable (NetworkPathState) -> Void)
    func stop()
}

/// NetworkPathObserving on NWPathMonitor. Interfaces of type "other" (the tunnel's own
/// utun interface among them) are left out, so the tunnel coming up is not a change.
public final class SystemPathObserver: NetworkPathObserving, @unchecked Sendable {
    private let monitor = NWPathMonitor(prohibitedInterfaceTypes: [.other, .loopback])

    public init() {}

    public func start(queue: DispatchQueue, handler: @escaping @Sendable (NetworkPathState) -> Void) {
        monitor.pathUpdateHandler = { path in
            let interface = path.availableInterfaces.first { !$0.name.hasPrefix("utun") && !$0.name.hasPrefix("ipsec") }
            handler(NetworkPathState(isUsable: path.status == .satisfied && interface != nil, interfaceName: interface?.name))
        }
        monitor.start(queue: queue)
    }

    public func stop() {
        monitor.cancel()
    }
}

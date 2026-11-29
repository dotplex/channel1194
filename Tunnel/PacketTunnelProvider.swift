// The packet tunnel provider. It forwards everything to TunnelEngine and gives the engine
// access to the provider's NetworkExtension calls through TunnelHost.

import Foundation
import NetworkExtension
import Shared
import TunnelCore

final class PacketTunnelProvider: NEPacketTunnelProvider, TunnelHost {
    private let container: SharedContainer
    private var engine: TunnelEngine!

    override init() {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "AppGroupIdentifier") as? String else {
            fatalError("AppGroupIdentifier is missing from Info.plist")
        }
        container = SharedContainer(appGroupIdentifier: group)
        super.init()
        engine = TunnelEngine(host: self)
    }

    private var guiVersion: String? {
        let info = Bundle.main.infoDictionary
        guard let name = info?["CFBundleDisplayName"] as? String,
              let version = info?["CFBundleShortVersionString"] as? String else { return nil }
        return "\(name) \(version)"
    }

    // MARK: - NEPacketTunnelProvider

    override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        let completion = Unchecked(completionHandler)
        // The app's sign-in values for this connect; nil for a start from outside the app.
        engine.start(providerConfiguration: (protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration,
                     secretStore: container.secretStore,
                     signIn: SessionSignIn(startOptions: options),
                     guiVersion: guiVersion,
                     logSnapshotURL: container.logSnapshotURL) { completion.value($0) }
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        let completion = Unchecked(completionHandler)
        engine.stop { completion.value() }
    }

    override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)?) {
        let completion = Unchecked(completionHandler)
        engine.handleAppMessage(messageData) { completion.value?($0) }
    }

    override func sleep(completionHandler: @escaping () -> Void) {
        let completion = Unchecked(completionHandler)
        engine.sleep { completion.value() }
    }

    override func wake() {
        engine.wake()
    }

    // MARK: - TunnelHost

    func applyNetworkSettings(_ settings: NEPacketTunnelNetworkSettings?,
                              completion: @escaping @Sendable ((any Error)?) -> Void) {
        setTunnelNetworkSettings(settings, completionHandler: completion)
    }

    func readPackets(completion: @escaping @Sendable ([Data], [NSNumber]) -> Void) {
        packetFlow.readPackets(completionHandler: completion)
    }

    func writePackets(_ packets: [Data], protocols: [NSNumber]) {
        packetFlow.writePackets(packets, withProtocols: protocols)
    }

    func setReasserting(_ reasserting: Bool) {
        self.reasserting = reasserting
    }

    func cancelTunnel(with error: (any Error)?) {
        cancelTunnelWithError(error)
    }
}

/// Carries NetworkExtension's completion handlers, which are not marked Sendable, into the
/// engine's Sendable ones. The system allows them to be called from any thread.
private struct Unchecked<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

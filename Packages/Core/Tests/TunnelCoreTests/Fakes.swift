import Bridge
import Foundation
import NetworkExtension
import os

@testable import Shared
@testable import TunnelCore

/// A value shared between a test and callbacks on other threads.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }

    func mutate(_ body: (inout Value) -> Void) {
        lock.withLock { body(&stored) }
    }
}

/// Records what the engine asks of the provider.
final class FakeHost: TunnelHost, @unchecked Sendable {
    let applied = Locked<[NEPacketTunnelNetworkSettings?]>([])
    let reasserting = Locked<[Bool]>([])
    let cancelled = Locked<[(any Error)?]>([])
    let written = Locked<[(packets: [Data], protocols: [NSNumber])]>([])
    let pendingReads = Locked<[@Sendable ([Data], [NSNumber]) -> Void]>([])
    let readRequests = Locked(0)
    /// The error the next applyNetworkSettings reports.
    let applyError = Locked<(any Error)?>(nil)
    /// Called when the tunnel is cancelled, before it is recorded.
    let onCancel = Locked<(@Sendable () -> Void)?>(nil)

    func applyNetworkSettings(_ settings: NEPacketTunnelNetworkSettings?, completion: @escaping @Sendable ((any Error)?) -> Void) {
        applied.mutate { $0.append(settings) }
        let error = applyError.value
        DispatchQueue.global().async { completion(error) }
    }

    func readPackets(completion: @escaping @Sendable ([Data], [NSNumber]) -> Void) {
        readRequests.mutate { $0 += 1 }
        pendingReads.mutate { $0.append(completion) }
    }

    func writePackets(_ packets: [Data], protocols: [NSNumber]) {
        written.mutate { $0.append((packets, protocols)) }
    }

    func setReasserting(_ value: Bool) {
        reasserting.mutate { $0.append(value) }
    }

    func cancelTunnel(with error: (any Error)?) {
        onCancel.value?()
        cancelled.mutate { $0.append(error) }
    }

    /// Delivers packets to the oldest pending read; false if none is pending.
    @discardableResult
    func deliver(_ packets: [Data], protocols: [NSNumber]) -> Bool {
        var completion: (@Sendable ([Data], [NSNumber]) -> Void)?
        pendingReads.mutate { if !$0.isEmpty { completion = $0.removeFirst() } }
        completion?(packets, protocols)
        return completion != nil
    }
}

/// Records what the engine asks of the client.
final class FakeClient: SessionClient, @unchecked Sendable {
    enum Call: Equatable {
        case connect, stop, pause(String), resume, reconnect(Int)
    }

    let configuration: TunnelConfiguration
    let calls = Locked<[Call]>([])
    let written = Locked<[(packets: [Data], protocols: [NSNumber])]>([])
    let info = Locked<SessionConnectionInfo?>(nil)
    let stats = Locked(SessionStatistics())
    /// Whether stop() ends the session by itself, as the real client does.
    let finishesOnStop = Locked(true)
    private weak var delegate: (any SessionClientDelegate)?
    private let queue: DispatchQueue

    init(configuration: TunnelConfiguration, delegate: any SessionClientDelegate, queue: DispatchQueue) {
        self.configuration = configuration
        self.delegate = delegate
        self.queue = queue
    }

    func connect() { calls.mutate { $0.append(.connect) } }
    func pause(reason: String) { calls.mutate { $0.append(.pause(reason)) } }
    func resume() { calls.mutate { $0.append(.resume) } }
    func reconnect(afterSeconds seconds: Int) { calls.mutate { $0.append(.reconnect(seconds)) } }

    func stop() {
        calls.mutate { $0.append(.stop) }
        guard finishesOnStop.value else { return }
        queue.async { [self] in
            delegate?.sessionClient(didReceive: CoreEvent(name: "DISCONNECTED"))
            delegate?.sessionClient(didFinishWith: SessionEnd(isError: false))
        }
    }

    func writePackets(_ packets: [Data], protocols: [NSNumber]) {
        written.mutate { $0.append((packets, protocols)) }
    }

    var statistics: SessionStatistics { stats.value }
    var connectionInfo: SessionConnectionInfo? { info.value }
}

/// Reports whatever the test asks it to.
final class FakePathObserver: NetworkPathObserving, @unchecked Sendable {
    private let handler = Locked<(@Sendable (NetworkPathState) -> Void)?>(nil)
    private let queue = Locked<DispatchQueue?>(nil)
    let stopped = Locked(false)

    func start(queue: DispatchQueue, handler: @escaping @Sendable (NetworkPathState) -> Void) {
        self.queue.value = queue
        self.handler.value = handler
    }

    func stop() { stopped.value = true }

    func report(_ state: NetworkPathState) {
        guard let queue = queue.value, let handler = handler.value else { return }
        queue.async { handler(state) }
    }
}

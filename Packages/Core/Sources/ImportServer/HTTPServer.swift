// The TCP listener and its connections on Network.framework. Each connection carries one
// request: it is read with HTTPRequestParser, handed to the handler, answered and closed.
// Limits: a deadline per connection, a cap on simultaneous connections, and the parser's
// limits on size. Nothing that arrives is logged or kept after the connection closes.

import Foundation
import Network

final class HTTPServer: @unchecked Sendable {
    // Unchecked: all mutable state, here and in Connection, is touched only on `queue`.

    struct Configuration: Sendable {
        /// Ports tried in order; if none is free, the system picks one.
        var preferredPorts: [UInt16] = [8080, 8081, 8082, 8083, 8084, 8085]
        /// Whether the system may pick a port when no preferred one is free. Off only in
        /// tests, to make the start fail.
        var fallsBackToAnyPort = true
        /// Listen on the loopback address of this family only, 127.0.0.1 or ::1 (tests and
        /// the simulator's test mode); nil listens on every interface, for IPv4 and IPv6.
        var loopbackOnly: NetworkAddress.Family?
        var limits = HTTPLimits(maximumBodyBytes: UploadProtocol.maximumBodyLength + 1024)
        /// From the connection's arrival to its response.
        var connectionTimeout: Duration = .seconds(20)
        var maximumConnections = 8
    }

    enum Direction: Sendable {
        case received
        case sent
    }

    typealias Handler = @Sendable (HTTPRequest) async -> HTTPResponse
    /// Sees every byte received and sent, for tests.
    typealias Tap = @Sendable (Direction, Data) -> Void
    /// Called on the server's queue when the listener fails after it was ready.
    typealias FailureHandler = @Sendable () -> Void

    struct StartFailure: Error {}

    let configuration: Configuration
    private let handler: Handler
    private let tap: Tap?
    private let onFailure: FailureHandler?
    private let queue = DispatchQueue(label: "import-server")
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: Connection] = [:]
    private var stopped = false

    init(configuration: Configuration, tap: Tap? = nil, onFailure: FailureHandler? = nil,
         handler: @escaping Handler) {
        self.configuration = configuration
        self.tap = tap
        self.onFailure = onFailure
        self.handler = handler
    }

    deinit {
        listener?.cancel()
        for connection in connections.values { connection.connection.cancel() }
    }

    /// Starts listening and returns the port. Tries the preferred ports, then any port.
    /// A failure of the listener after this returned goes to the failure handler.
    func start() async throws -> UInt16 {
        let candidates: [NWEndpoint.Port] = configuration.preferredPorts.compactMap { NWEndpoint.Port(rawValue: $0) }
            + (configuration.fallsBackToAnyPort ? [.any] : [])
        for port in candidates {
            if let ready = await listen(on: port) { return ready }
            if isStopped { break }
        }
        throw StartFailure()
    }

    /// Stops listening and closes every connection.
    func stop() {
        queue.sync {
            stopped = true
            listener?.cancel()
            listener = nil
            for connection in connections.values { connection.close() }
            connections.removeAll()
        }
    }

    private var isStopped: Bool {
        queue.sync { stopped }
    }

    /// Cancels the listener as if the system had ended it, which counts as a failure. For
    /// tests.
    func cancelListenerForTesting() {
        queue.sync { listener?.cancel() }
    }

    private func listen(on port: NWEndpoint.Port) async -> UInt16? {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = false
        let listener: NWListener
        do {
            if let family = configuration.loopbackOnly {
                let host: NWEndpoint.Host = family == .ipv4 ? .ipv4(.loopback) : .ipv6(.loopback)
                parameters.requiredLocalEndpoint = .hostPort(host: host, port: port)
                listener = try NWListener(using: parameters)
            } else {
                listener = try NWListener(using: parameters, on: port)
            }
        } catch {
            return nil
        }
        return await withCheckedContinuation { (continuation: CheckedContinuation<UInt16?, Never>) in
            let once = Once(continuation)
            queue.async { [self, listener] in
                guard !stopped else {
                    once.resume(nil)
                    return
                }
                // Held here until it is ready or has failed.
                self.listener = listener
                listener.stateUpdateHandler = { [weak self, weak listener] state in
                    guard let self, let listener else {
                        once.resume(nil)
                        return
                    }
                    switch state {
                    case .ready:
                        guard !self.stopped, let port = listener.port?.rawValue, port != 0 else {
                            self.discard(listener)
                            once.resume(nil)
                            return
                        }
                        once.resume(port)
                    case .failed, .waiting, .cancelled:
                        // Once ready, this listener was the server's; losing it is a failure
                        // unless the server was stopped.
                        let wasReady = once.isDone
                        self.discard(listener)
                        once.resume(nil)
                        if wasReady, !self.stopped { self.onFailure?() }
                    default:
                        break
                    }
                }
                listener.newConnectionHandler = { [weak self] connection in
                    self?.accept(connection)
                }
                listener.start(queue: queue)
            }
        }
    }

    private func discard(_ listener: NWListener) {
        listener.stateUpdateHandler = nil
        listener.newConnectionHandler = nil
        listener.cancel()
        if self.listener === listener { self.listener = nil }
    }

    /// Resumes a continuation once; later calls do nothing. Used only on `queue`.
    private final class Once: @unchecked Sendable {
        private var continuation: CheckedContinuation<UInt16?, Never>?

        var isDone: Bool { continuation == nil }

        init(_ continuation: CheckedContinuation<UInt16?, Never>) {
            self.continuation = continuation
        }

        func resume(_ port: UInt16?) {
            continuation?.resume(returning: port)
            continuation = nil
        }
    }

    private func accept(_ nwConnection: NWConnection) {
        guard !stopped, connections.count < configuration.maximumConnections else {
            nwConnection.cancel()
            return
        }
        let connection = Connection(connection: nwConnection, server: self, queue: queue)
        connections[ObjectIdentifier(connection)] = connection
        connection.start()
    }

    fileprivate func remove(_ connection: Connection) {
        connections[ObjectIdentifier(connection)] = nil
    }

    // MARK: - Connection

    fileprivate final class Connection: @unchecked Sendable {
        let connection: NWConnection
        private weak var server: HTTPServer?
        private let queue: DispatchQueue
        private let timeout: Duration
        private let handler: Handler
        private let tap: Tap?
        private var parser: HTTPRequestParser
        private var deadline: DispatchWorkItem?
        private var closed = false
        private var responding = false

        init(connection: NWConnection, server: HTTPServer, queue: DispatchQueue) {
            self.connection = connection
            self.server = server
            self.queue = queue
            timeout = server.configuration.connectionTimeout
            handler = server.handler
            tap = server.tap
            parser = HTTPRequestParser(limits: server.configuration.limits)
        }

        func start() {
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .failed, .cancelled: self?.close()
                default: break
                }
            }
            let deadline = DispatchWorkItem { [weak self] in self?.close() }
            self.deadline = deadline
            queue.asyncAfter(deadline: .now() + timeout.timeInterval, execute: deadline)
            connection.start(queue: queue)
            receive()
        }

        private func receive() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
                self?.received(data, isComplete: isComplete || error != nil)
            }
        }

        private func received(_ data: Data?, isComplete: Bool) {
            guard !closed, !responding else { return }
            if let data, !data.isEmpty {
                tap?(.received, data)
                do {
                    if let request = try parser.feed(data) {
                        respond(to: request)
                        return
                    }
                } catch {
                    if let status = error.status {
                        send(.bare(status: status))
                    } else {
                        close()
                    }
                    return
                }
            }
            if isComplete {
                close()
            } else {
                receive()
            }
        }

        private func respond(to request: HTTPRequest) {
            responding = true
            let handler = handler
            Task { [weak self] in
                let response = await handler(request)
                guard let self else { return }
                self.queue.async { self.send(response) }
            }
        }

        private func send(_ response: HTTPResponse) {
            guard !closed else { return }
            responding = true
            let data = response.serialized()
            tap?(.sent, data)
            connection.send(content: data, contentContext: .finalMessage, isComplete: true,
                            completion: .contentProcessed { [weak self] _ in self?.close() })
        }

        func close() {
            guard !closed else { return }
            closed = true
            deadline?.cancel()
            deadline = nil
            connection.stateUpdateHandler = nil
            connection.cancel()
            server?.remove(self)
        }
    }
}

extension Duration {
    var timeInterval: TimeInterval {
        let (seconds, attoseconds) = components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }
}

// One probe run: connect, print what the server pushes, optionally ping, disconnect.

import Bridge
import Darwin
import Foundation

final class ProbeSession: NSObject, TunnelClientDelegate, @unchecked Sendable {
    /// Seconds to wait for an echo reply.
    static let pingTimeout: TimeInterval = 5

    private struct PendingPing {
        let target: IPAddress
        let identifier: UInt16
        let sequence: UInt16
        let sent: DispatchTime
    }

    // Everything below is touched only on `queue`.
    private let queue: DispatchQueue
    private let options: Options
    private let done = DispatchSemaphore(value: 0)
    var client: TunnelClient?
    private var settings: TunnelSettings?
    private var pending: [PendingPing] = []
    private var failure: String?
    private var stopping = false
    private var finished = false
    private var connectedFootprint: UInt64?
    private var lastStatistics: TransportStatistics?

    init(options: Options, queue: DispatchQueue) {
        self.options = options
        self.queue = queue
    }

    /// Waits until the session has ended and returns the failure, if any.
    func waitForEnd() -> String? {
        let grace = DispatchTime.now() + .seconds(options.timeout + 15)
        if done.wait(timeout: grace) == .timedOut {
            return "the session did not end after stop"
        }
        return queue.sync { failure }
    }

    func startTimeout() {
        queue.asyncAfter(deadline: .now() + .seconds(options.timeout)) { [self] in
            if !stopping { fail("timed out after \(options.timeout) s") }
        }
    }

    // MARK: TunnelClientDelegate

    func tunnelClient(_ client: TunnelClient, didReceive event: TunnelEvent) {
        print("event: \(event.name)\(event.info.isEmpty ? "" : " \(event.info)")")
        if event.isFatal {
            fail("fatal event \(event.name)\(event.info.isEmpty ? "" : ": \(event.info)")")
            return
        }
        if event.name == "CONNECTED" && !stopping {
            connectedFootprint = memoryFootprint()?.current
            if let info = client.connectionInfo { print(Report.connection(info)) }
            if options.ping { startPing(client) } else { succeed() }
        }
    }

    func tunnelClient(_ client: TunnelClient, establishTunnelWith settings: TunnelSettings,
                      completionHandler: @escaping @Sendable (Bool) -> Void) {
        print(Report.settings(settings))
        self.settings = settings
        completionHandler(true)
    }

    func tunnelClient(_ client: TunnelClient, didReceivePackets packets: [Data], protocols: [NSNumber]) {
        for packet in packets {
            guard let reply = ICMP.parseEchoReply([UInt8](packet)) else { continue }
            guard let index = pending.firstIndex(where: {
                $0.target == reply.source && $0.identifier == reply.identifier && $0.sequence == reply.sequence
            }) else { continue }
            let ping = pending.remove(at: index)
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - ping.sent.uptimeNanoseconds) / 1_000_000
            print(String(format: "echo reply from %@: %.1f ms", ping.target.description, elapsed))
            if pending.isEmpty && !stopping { succeed() }
        }
    }

    func tunnelClient(_ client: TunnelClient, didFinishWith status: TunnelSessionStatus) {
        finished = true
        if status.isError {
            let label = status.status.isEmpty ? "" : "\(status.status): "
            print("session ended with an error: \(label)\(status.message)")
            if failure == nil { failure = "session ended: \(label)\(status.message)" }
        } else {
            print("session ended")
        }
        if !stopping && failure == nil { failure = "the session ended before the probe was done" }
        print(Report.statistics(lastStatistics ?? client.transportStatistics))
        if let footprint = memoryFootprint() {
            let connected = connectedFootprint.map(Report.megabytes) ?? "-"
            print("memory footprint: \(connected) when connected, \(Report.megabytes(footprint.peak)) peak")
        }
        done.signal()
    }

    func tunnelClient(_ client: TunnelClient, didLogMessage message: String) {
        if options.verbose { print("log: \(message)") }
    }

    func tunnelClient(_ client: TunnelClient, didTearDownTunnelDisconnecting disconnecting: Bool) {
        if options.verbose { print("tunnel torn down\(disconnecting ? " (disconnecting)" : "")") }
    }

    // MARK: Ping

    private func startPing(_ client: TunnelClient) {
        var pairs: [(source: IPAddress, target: IPAddress)] = []
        let info = client.connectionInfo
        let v4 = IPAddress(info?.tunnelAddressIPv4 ?? "") ?? tunnelAddress(ipv6: false)
        let v6 = IPAddress(info?.tunnelAddressIPv6 ?? "") ?? tunnelAddress(ipv6: true)
        if let target = options.pingTarget {
            guard let source = target.isIPv6 ? v6 : v4 else {
                fail("no tunnel \(target.isIPv6 ? "IPv6" : "IPv4") address to ping \(target) from")
                return
            }
            pairs.append((source, target))
        } else {
            guard let source = v4, let gateway = IPAddress(info?.gatewayIPv4 ?? "") else {
                fail("no tunnel IPv4 address and gateway to ping")
                return
            }
            pairs.append((source, gateway))
            if let source6 = v6, let gateway6 = IPAddress(info?.gatewayIPv6 ?? "") {
                pairs.append((source6, gateway6))
            }
        }

        let identifier = UInt16(truncatingIfNeeded: getpid())
        let payload = Array("core probe echo".utf8)
        for (number, pair) in pairs.enumerated() {
            let sequence = UInt16(number + 1)
            let packet = ICMP.echoRequest(from: pair.source, to: pair.target,
                                          identifier: identifier, sequence: sequence, payload: payload)
            pending.append(PendingPing(target: pair.target, identifier: identifier, sequence: sequence, sent: .now()))
            print("echo request to \(pair.target)")
            client.writePackets([Data(packet)], withProtocols: [NSNumber(value: pair.target.isIPv6 ? AF_INET6 : AF_INET)])
        }
        queue.asyncAfter(deadline: .now() + Self.pingTimeout) { [self] in
            if let missing = pending.first, !stopping {
                fail("no echo reply from \(missing.target) within \(Int(Self.pingTimeout)) s")
            }
        }
    }

    private func tunnelAddress(ipv6: Bool) -> IPAddress? {
        settings?.addresses.first { $0.isIPv6 == ipv6 }.flatMap { IPAddress($0.address) }
    }

    // MARK: Ending

    private func succeed() {
        stop()
    }

    private func fail(_ message: String) {
        if failure == nil { failure = message }
        stop()
    }

    private func stop() {
        guard !stopping else { return }
        stopping = true
        lastStatistics = client?.transportStatistics
        print("disconnecting")
        client?.stop()
    }
}

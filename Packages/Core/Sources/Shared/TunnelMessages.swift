// Messages between the app and the extension, carried as Data by the tunnel provider
// session's provider messages. Every message is versioned; decoding anything unknown,
// truncated or garbled returns nil.

import Foundation

/// The version of the message format written by this code.
public let tunnelMessageVersion = 1

// MARK: - Requests

/// What the app asks the extension.
public enum TunnelRequest: Equatable, Sendable {
    /// The current TunnelStatus.
    case status
    /// A LogPage with the entries after the given sequence number (0 for the first page).
    case log(after: UInt64)
}

/// A request as the extension reads it.
public enum DecodedTunnelRequest: Equatable, Sendable {
    case request(TunnelRequest)
    /// A request of a newer format; answer with TunnelReply.unsupported.
    case unsupported(version: Int)
}

extension TunnelRequest {
    private struct Body: Codable {
        var kind: String
        var after: UInt64?
    }

    public func encoded() -> Data {
        let body: Body
        switch self {
        case .status: body = Body(kind: "status")
        case .log(let after): body = Body(kind: "log", after: after)
        }
        return (try? VersionedCoding.encode(body, version: tunnelMessageVersion)) ?? Data()
    }

    /// Reads a request. Nil when `data` is damaged or names an unknown request of the
    /// current version.
    public static func decode(_ data: Data) -> DecodedTunnelRequest? {
        guard let version = VersionedCoding.version(of: data), version >= 1 else { return nil }
        if version > tunnelMessageVersion { return .unsupported(version: version) }
        guard let body = VersionedCoding.decode(Body.self, from: data, version: version) else { return nil }
        switch body.kind {
        case "status":
            return .request(.status)
        case "log":
            guard let after = body.after else { return nil }
            return .request(.log(after: after))
        default:
            return nil
        }
    }
}

// MARK: - Replies

/// What the extension answers.
public enum TunnelReply: Equatable, Sendable {
    case status(TunnelStatus)
    case log(LogPage)
    /// The request was of a newer format than the extension reads.
    case unsupported(supportedVersion: Int)
}

extension TunnelReply {
    private struct Body: Codable {
        var kind: String
        var status: TunnelStatus?
        var log: LogPage?
        var supportedVersion: Int?
    }

    public func encoded() -> Data {
        let body: Body
        switch self {
        case .status(let status): body = Body(kind: "status", status: status)
        case .log(let page): body = Body(kind: "log", log: page)
        case .unsupported(let version): body = Body(kind: "unsupported", supportedVersion: version)
        }
        return (try? VersionedCoding.encode(body, version: tunnelMessageVersion)) ?? Data()
    }

    /// Reads a reply; nil when `data` is damaged, of another version or of an unknown kind.
    public static func decode(_ data: Data) -> TunnelReply? {
        guard let body = VersionedCoding.decode(Body.self, from: data, version: tunnelMessageVersion) else { return nil }
        switch body.kind {
        case "status": return body.status.map { .status($0) }
        case "log": return body.log.map { .log($0) }
        case "unsupported": return body.supportedVersion.map { .unsupported(supportedVersion: $0) }
        default: return nil
        }
    }
}

// MARK: - Status

/// The state of the tunnel as the extension sees it.
public struct TunnelStatus: Codable, Equatable, Sendable {
    /// Where the session is in its life.
    public enum Phase: String, Codable, Sendable {
        /// Started, the start not yet completed.
        case starting
        /// The start completed; the tunnel is up or re-establishing.
        case running
        /// Stopping.
        case stopping
        /// The session has ended.
        case ended
    }

    /// The step of connecting, from the core's events.
    public enum ConnectStep: String, Codable, Sendable {
        case preparing
        case resolving
        case contacting
        /// Signing in and getting the configuration from the server.
        case authenticating
        case connected
        case reconnecting
        case paused
        case disconnected
    }

    public var phase: Phase
    public var step: ConnectStep
    public var connectedSince: Date?
    public var serverHost: String?
    public var tunnelAddressIPv4: String?
    public var tunnelAddressIPv6: String?
    /// Bytes on the transport to the server, encrypted.
    public var bytesReceived: Int64
    public var bytesSent: Int64
    public var lastFailure: TunnelFailure?

    public init(phase: Phase,
                step: ConnectStep,
                connectedSince: Date? = nil,
                serverHost: String? = nil,
                tunnelAddressIPv4: String? = nil,
                tunnelAddressIPv6: String? = nil,
                bytesReceived: Int64 = 0,
                bytesSent: Int64 = 0,
                lastFailure: TunnelFailure? = nil) {
        self.phase = phase
        self.step = step
        self.connectedSince = connectedSince
        self.serverHost = serverHost
        self.tunnelAddressIPv4 = tunnelAddressIPv4
        self.tunnelAddressIPv6 = tunnelAddressIPv6
        self.bytesReceived = bytesReceived
        self.bytesSent = bytesSent
        self.lastFailure = lastFailure
    }
}

// MARK: - Log page

/// Part of the extension's log. Ask for the next page with `.log(after: nextAfter)` while
/// `hasMore` is true. A `sessionID` different from the last page's means a new session
/// has begun: start again with `.log(after: 0)`.
public struct LogPage: Codable, Equatable, Sendable {
    /// The most entries one page holds.
    public static let maximumEntries = 200

    public var sessionID: UUID
    public var sessionStart: Date
    public var entries: [LogEntry]
    /// Entries after this page are waiting.
    public var hasMore: Bool
    /// The sequence number to ask after for the next page.
    public var nextAfter: UInt64
    /// The oldest sequence number the extension still holds, 0 if none. Above the asked
    /// `after + 1`, older entries were dropped in between.
    public var oldestSequence: UInt64

    public init(sessionID: UUID, sessionStart: Date, entries: [LogEntry], hasMore: Bool,
                nextAfter: UInt64, oldestSequence: UInt64) {
        self.sessionID = sessionID
        self.sessionStart = sessionStart
        self.entries = entries
        self.hasMore = hasMore
        self.nextAfter = nextAfter
        self.oldestSequence = oldestSequence
    }
}

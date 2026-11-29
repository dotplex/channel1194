// The Log screen: the readable lines of the current session, paged from the extension and
// followed while the screen is visible, or of the last session from its snapshot file when
// none is active.

import Foundation
import Observation
import Shared

@MainActor
@Observable
public final class LogModel {
    /// The most lines kept; the oldest go first.
    public static let maximumLines = 1000

    public struct Header: Sendable, Equatable {
        public var profileName: String
        public var sessionStart: Date

        public init(profileName: String, sessionStart: Date) {
            self.profileName = profileName
            self.sessionStart = sessionStart
        }
    }

    public struct Line: Sendable, Equatable, Identifiable {
        /// The entry's sequence number within its session.
        public var id: UInt64
        public var date: Date
        public var text: String

        public init(id: UInt64, date: Date, text: String) {
            self.id = id
            self.date = date
            self.text = text
        }
    }

    /// Where the lines come from.
    public enum Source: Sendable, Equatable {
        /// No session is active and no snapshot was found.
        case none
        /// The active session, from the extension.
        case live
        /// The last session, from its snapshot.
        case lastSession
    }

    public private(set) var header: Header?
    /// The `event` lines, oldest first.
    public private(set) var lines: [Line] = []
    public private(set) var source = Source.none

    /// Whether the Log screen is visible. While it is, the model follows the active
    /// session's log.
    public var isVisible = false {
        didSet { if isVisible != oldValue { updateFollowing() } }
    }

    @ObservationIgnored private let store: ProfileStore
    @ObservationIgnored private let snapshotURL: URL?
    @ObservationIgnored private let pollInterval: Duration
    @ObservationIgnored private let followSlot = TaskSlot()
    @ObservationIgnored private var followHandle: VPNConfigurationHandle?
    @ObservationIgnored private var sessionID: UUID?
    @ObservationIgnored private var nextAfter: UInt64 = 0

    public init(store: ProfileStore, snapshotURL: URL?, pollInterval: Duration = .seconds(1)) {
        self.store = store
        self.snapshotURL = snapshotURL
        self.pollInterval = pollInterval
        store.addTransitionObserver { [weak self] _ in
            self?.updateFollowing()
        }
    }

    /// The handle of the active session's configuration, while one is active.
    private var activeHandle: VPNConfigurationHandle? {
        store.activeProfileID.flatMap(store.handle(for:))
    }

    /// Loads the lines once: the active session's new lines, or the last session's snapshot.
    public func refresh() async {
        if let handle = activeHandle {
            await fetchPages(handle)
        } else {
            showSnapshot()
        }
    }

    // MARK: - Following

    private func updateFollowing() {
        let target = isVisible ? activeHandle : nil
        if target == nil {
            followHandle = nil
            followSlot.cancel()
            if isVisible { showSnapshot() }
            return
        }
        guard target != followHandle else { return }
        followHandle = target
        let interval = pollInterval
        followSlot.replace(with: Task { [weak self] in
            while !Task.isCancelled {
                guard let target, await self?.follow(target) == true else { return }
                try? await Task.sleep(for: interval)
            }
        })
    }

    private func follow(_ handle: VPNConfigurationHandle) async -> Bool {
        guard followHandle == handle else { return false }
        await fetchPages(handle)
        return !Task.isCancelled && followHandle == handle
    }

    /// Asks for pages until the extension has no more.
    private func fetchPages(_ handle: VPNConfigurationHandle) async {
        let profileName = store.activeProfileID.flatMap(store.profile)?.name ?? ""
        var requests = 0
        while requests < 50 {
            requests += 1
            let after = sessionID == nil || source != .live ? 0 : nextAfter
            guard let data = await store.backend.sendMessage(TunnelRequest.log(after: after).encoded(), to: handle),
                  case .log(let page)? = TunnelReply.decode(data) else { return }
            if page.sessionID != sessionID || source != .live {
                // A new session: start again from its first entry.
                let fromStart = after == 0
                sessionID = page.sessionID
                source = .live
                lines = []
                nextAfter = 0
                header = Header(profileName: profileName, sessionStart: page.sessionStart)
                if !fromStart { continue }
            }
            append(page.entries)
            nextAfter = page.nextAfter
            if !page.hasMore { return }
        }
    }

    private func append(_ entries: [LogEntry]) {
        let new = entries.filter { $0.kind == .event }.map { Line(id: $0.sequence, date: $0.date, text: $0.text) }
        guard !new.isEmpty else { return }
        lines.append(contentsOf: new)
        if lines.count > Self.maximumLines { lines.removeFirst(lines.count - Self.maximumLines) }
    }

    private func showSnapshot() {
        sessionID = nil
        nextAfter = 0
        guard let snapshotURL, let snapshot = LogSnapshot.read(from: snapshotURL) else {
            source = .none
            header = nil
            lines = []
            return
        }
        source = .lastSession
        header = Header(profileName: snapshot.profileName, sessionStart: snapshot.sessionStart)
        lines = []
        append(snapshot.entries)
    }

    // MARK: - Testing

    /// Following is running. For tests.
    var isFollowing: Bool { followHandle != nil }
}

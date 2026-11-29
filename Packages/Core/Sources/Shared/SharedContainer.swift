// Where the app and the tunnel extension keep what they share. Both derive every location
// from the App Group identifier, so they cannot disagree.

import Foundation

public struct SharedContainer: Sendable {
    public let appGroupIdentifier: String

    public init(appGroupIdentifier: String) {
        self.appGroupIdentifier = appGroupIdentifier
    }

    /// The profile texts and the stored credentials. On iOS-family platforms an App Group
    /// the process is entitled to is also one of its keychain access groups, so the
    /// identifier serves as both the service name and the access group.
    public var secretStore: KeychainSecretStore {
        KeychainSecretStore(service: appGroupIdentifier, accessGroup: appGroupIdentifier)
    }

    /// The log snapshot of the last session, in the container's Library/Caches; nil if the
    /// container is unavailable (no App Group entitlement).
    public var logSnapshotURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier)?
            .appending(path: "Library/Caches/LastSessionLog.plist", directoryHint: .notDirectory)
    }
}

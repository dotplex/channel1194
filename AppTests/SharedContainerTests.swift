// Tests that need the app's process: its entitlements decide what the Keychain and the
// App Group container allow.

import Foundation
import Shared
import XCTest

final class SharedContainerTests: XCTestCase {
    private var container: SharedContainer {
        get throws {
            let group = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "AppGroupIdentifier") as? String,
                                      "the host app's Info.plist has no AppGroupIdentifier")
            return SharedContainer(appGroupIdentifier: group)
        }
    }

    // MARK: - Keychain

    /// The store as the app and the extension use it, with the App Group as access group.
    func testKeychainWithSharedAccessGroup() throws {
        try exercise(try container.secretStore)
    }

    /// The same service without an access group, which uses the process's default group.
    func testKeychainWithoutAccessGroup() throws {
        try exercise(KeychainSecretStore(service: try container.secretStore.service))
    }

    /// An access group the process is not entitled to is refused, so the test with the
    /// shared group above shows that the entitlement works rather than being ignored.
    func testKeychainRefusesForeignAccessGroup() throws {
        let store = KeychainSecretStore(service: try container.secretStore.service, accessGroup: "group.invalid.example")
        let key = UUID().uuidString
        defer { try? store.removeData(for: key) }
        XCTAssertThrowsError(try store.setData(Data("x".utf8), for: key)) { error in
            XCTAssertEqual(error as? SecretStoreError, SecretStoreError(status: errSecMissingEntitlement))
        }
    }

    /// Set, read, replace, list and delete, leaving nothing behind.
    private func exercise(_ store: KeychainSecretStore, file: StaticString = #filePath, line: UInt = #line) throws {
        let keys = [UUID().uuidString, UUID().uuidString]
        defer { for key in keys { try? store.removeData(for: key) } }

        XCTAssertNil(try store.data(for: keys[0]), file: file, line: line)

        try store.setData(Data("first".utf8), for: keys[0])
        XCTAssertEqual(try store.data(for: keys[0]), Data("first".utf8), file: file, line: line)

        try store.setData(Data("second".utf8), for: keys[0])
        XCTAssertEqual(try store.data(for: keys[0]), Data("second".utf8), file: file, line: line)

        try store.setData(Data("other".utf8), for: keys[1])
        let listed = try store.allKeys()
        XCTAssertTrue(Set(keys).isSubset(of: listed), "listed: \(listed)", file: file, line: line)

        try store.removeData(for: keys[0])
        XCTAssertNil(try store.data(for: keys[0]), file: file, line: line)
        XCTAssertEqual(try store.data(for: keys[1]), Data("other".utf8), file: file, line: line)
        try store.removeData(for: keys[0])

        try store.removeData(for: keys[1])
        XCTAssertFalse(try store.allKeys().contains { keys.contains($0) }, file: file, line: line)
    }

    // MARK: - Log snapshot

    func testLogSnapshotRoundTrip() throws {
        let url = try XCTUnwrap(try container.logSnapshotURL, "the App Group container is unavailable")
        let existing = try? Data(contentsOf: url)
        defer {
            if let existing { try? existing.write(to: url) } else { try? FileManager.default.removeItem(at: url) }
        }

        let snapshot = LogSnapshot(profileName: "Example",
                                   sessionStart: Date(timeIntervalSince1970: 1_700_000_000),
                                   entries: [LogEntry(sequence: 1, date: Date(timeIntervalSince1970: 1_700_000_001),
                                                      kind: .event, text: "Connected")])
        try snapshot.write(to: url)
        XCTAssertEqual(LogSnapshot.read(from: url), snapshot)
    }
}

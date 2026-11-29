// Storage for profile texts, which contain private keys. One item per key.

import Foundation
import os
import Security

/// A store of secret data by key. Implementations are safe to use from any thread.
public protocol SecretStore: Sendable {
    /// Stores `data` for `key`, replacing what was there.
    func setData(_ data: Data, for key: String) throws
    /// The data stored for `key`, or nil if there is none.
    func data(for key: String) throws -> Data?
    /// Removes the data for `key`. Removing a key that is not there is not an error.
    func removeData(for key: String) throws
    /// All keys that hold data, in no particular order.
    func allKeys() throws -> [String]
}

/// A failure of the Keychain, with its status code.
public struct SecretStoreError: Error, Equatable, Sendable {
    public let status: OSStatus
    public init(status: OSStatus) { self.status = status }
}

// MARK: - Keychain

/// Generic-password items in the Keychain. The tunnel may start before the user has opened
/// the app after a restart, so items are readable after the first unlock, and they never
/// leave the device.
public struct KeychainSecretStore: SecretStore {
    public let service: String
    public let accessGroup: String?

    /// `service` names the items (kSecAttrService). `accessGroup` is the keychain access
    /// group shared by the app and the extension; nil uses the caller's default group.
    public init(service: String, accessGroup: String? = nil) {
        self.service = service
        self.accessGroup = accessGroup
    }

    private func baseQuery() -> [CFString: Any] {
        var query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
        ]
        if let accessGroup { query[kSecAttrAccessGroup] = accessGroup }
        #if os(macOS)
        // Access groups and the accessibility setting need the data protection keychain.
        query[kSecUseDataProtectionKeychain] = true
        #endif
        return query
    }

    public func setData(_ data: Data, for key: String) throws {
        var query = baseQuery()
        query[kSecAttrAccount] = key
        let update: [CFString: Any] = [
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw SecretStoreError(status: status) }
        query.merge(update) { $1 }
        let addStatus = SecItemAdd(query as CFDictionary, nil)
        guard addStatus == errSecSuccess else { throw SecretStoreError(status: addStatus) }
    }

    public func data(for key: String) throws -> Data? {
        var query = baseQuery()
        query[kSecAttrAccount] = key
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw SecretStoreError(status: status) }
        guard let data = result as? Data else { throw SecretStoreError(status: errSecInternalError) }
        return data
    }

    public func removeData(for key: String) throws {
        var query = baseQuery()
        query[kSecAttrAccount] = key
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw SecretStoreError(status: status) }
    }

    public func allKeys() throws -> [String] {
        var query = baseQuery()
        query[kSecReturnAttributes] = true
        query[kSecMatchLimit] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw SecretStoreError(status: status) }
        guard let items = result as? [[String: Any]] else { throw SecretStoreError(status: errSecInternalError) }
        return items.compactMap { $0[kSecAttrAccount as String] as? String }
    }
}

// MARK: - In memory

/// Keeps data in memory only; for tests and the simulator.
public final class InMemorySecretStore: SecretStore {
    private let items: OSAllocatedUnfairLock<[String: Data]>

    public init(_ items: [String: Data] = [:]) {
        self.items = OSAllocatedUnfairLock(initialState: items)
    }

    public func setData(_ data: Data, for key: String) throws {
        items.withLock { $0[key] = data }
    }

    public func data(for key: String) throws -> Data? {
        items.withLock { $0[key] }
    }

    public func removeData(for key: String) throws {
        _ = items.withLock { $0.removeValue(forKey: key) }
    }

    public func allKeys() throws -> [String] {
        items.withLock { Array($0.keys) }
    }
}

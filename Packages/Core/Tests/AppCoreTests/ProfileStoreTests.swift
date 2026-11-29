import Foundation
import Observation
import os
import XCTest

@testable import AppCore
@testable import Shared

@MainActor
final class ProfileStoreTests: XCTestCase {
    private var fixture: Fixture!

    override func setUp() async throws {
        fixture = Fixture()
    }

    override func tearDown() async throws {
        fixture.tearDown()
        fixture = nil
    }

    private var store: ProfileStore { fixture.store }
    private var backend: StandInVPNBackend { fixture.backend }

    private struct Failure: Error {}

    func testEmpty() async throws {
        XCTAssertFalse(store.isLoaded)
        try await store.reload()
        XCTAssertTrue(store.isLoaded)
        XCTAssertEqual(store.profiles, [])
        XCTAssertNil(store.lastUsedID)
        XCTAssertNil(store.activeProfileID)
    }

    /// A failed first load is reported, and the list is not taken as empty; trying again
    /// loads. A later failure keeps the profiles.
    func testFailedFirstLoadThenTryAgain() async throws {
        let home = Profile(name: "Home", serverHost: "vpn.example.net", serverPort: 1194, transportProtocol: "UDP",
                           added: fixture.clock.now)
        _ = try await backend.save(home, handle: nil)
        XCTAssertFalse(store.loadFailed)

        backend.nextLoadError = Failure()
        do {
            try await fixture.models.load()
            XCTFail("the load succeeded")
        } catch {}
        XCTAssertTrue(store.loadFailed)
        XCTAssertFalse(store.isLoaded)
        XCTAssertEqual(store.profiles, [])

        try await fixture.models.load()
        XCTAssertFalse(store.loadFailed)
        XCTAssertTrue(store.isLoaded)
        XCTAssertEqual(store.profiles.map(\.name), ["Home"])

        backend.nextLoadError = Failure()
        try? await store.reload()
        XCTAssertFalse(store.loadFailed)
        XCTAssertEqual(store.profiles.map(\.name), ["Home"])
    }

    func testAddStoresTextAndConfiguration() async throws {
        try await store.reload()
        let profile = try await store.add(ProfileCandidate(name: " Home\u{0007} ", serverHost: "vpn.example.net",
                                                           serverPort: 443, transportProtocol: "TCP", text: "client\n"))
        XCTAssertEqual(profile.name, "Home")
        XCTAssertEqual(store.profiles, [profile])
        XCTAssertEqual(try fixture.secrets.data(for: profile.secretKey), Data("client\n".utf8))
        let configurations = try await backend.loadConfigurations()
        XCTAssertEqual(configurations.map(\.profile), [profile])
        XCTAssertEqual(store.lastUsedID, profile.id)
        XCTAssertEqual(store.status(of: profile.id), .disconnected)

        // A new store reads the same.
        let other = ProfileStore(backend: backend, secretStore: fixture.secrets, defaults: fixture.defaults)
        try await other.reload()
        XCTAssertEqual(other.profiles, [profile])
    }

    func testAddKeepsTheCertificateValidity() async throws {
        try await store.reload()
        let validity = CertificateValidity(notBefore: Date(timeIntervalSince1970: 1_735_689_600),
                                           notAfter: Date(timeIntervalSince1970: 1_740_225_600))
        let profile = try await store.add(ProfileCandidate(name: "Home", serverHost: "vpn.example.net",
                                                           serverPort: 1194, transportProtocol: "UDP", text: "client\n",
                                                           certificateValidity: validity))
        XCTAssertEqual(profile.certificateValidity, validity)
        let configurations = try await backend.loadConfigurations()
        XCTAssertEqual(configurations.map(\.profile?.certificateValidity), [validity])

        // A rename keeps it, and a new store reads it.
        try await store.rename(profile.id, to: "Office")
        let other = ProfileStore(backend: backend, secretStore: fixture.secrets, defaults: fixture.defaults)
        try await other.reload()
        XCTAssertEqual(other.profiles.map(\.certificateValidity), [validity])
    }

    func testAddIsUndoneWhenTheConfigurationFails() async throws {
        try await store.reload()
        backend.nextSaveError = Failure()
        do {
            try await fixture.add("Home")
            XCTFail("added")
        } catch is Failure {}
        XCTAssertEqual(store.profiles, [])
        XCTAssertEqual(try fixture.secrets.allKeys(), [])
        let configurations = try await backend.loadConfigurations()
        XCTAssertTrue(configurations.isEmpty)
    }

    func testBlankNameIsRefused() async throws {
        do {
            try await store.add(ProfileCandidate(name: " \u{0001} ", serverHost: "vpn.example.net", serverPort: 1194,
                                                 transportProtocol: "UDP", text: "client\n"))
            XCTFail("added")
        } catch ProfileStoreError.invalidName {}
        XCTAssertEqual(try fixture.secrets.allKeys(), [])
    }

    func testOrderByDateThenName() async throws {
        let b = try await fixture.add("B")
        let a = try await fixture.add("A")
        XCTAssertEqual(store.profiles.map(\.id), [b.id, a.id])
        try await store.rename(a.id, to: "Zulu")
        try await store.rename(b.id, to: "Alpha")
        XCTAssertEqual(store.profiles.map(\.id), [b.id, a.id])

        // Same date: by name.
        fixture.clock.advance(by: 60)
        let c = try await store.add(ProfileCandidate(name: "Delta", serverHost: "vpn.example.net", serverPort: 1194,
                                                     transportProtocol: "UDP", text: "x"))
        let d = try await store.add(ProfileCandidate(name: "Charlie", serverHost: "vpn.example.net", serverPort: 1194,
                                                     transportProtocol: "UDP", text: "x"))
        XCTAssertEqual(store.profiles.map(\.id), [b.id, a.id, d.id, c.id])
    }

    func testRename() async throws {
        let profile = try await fixture.add("Home")
        try await store.rename(profile.id, to: "  Office  ")
        XCTAssertEqual(store.profiles.first?.name, "Office")
        let configurations = try await backend.loadConfigurations()
        XCTAssertEqual(configurations.first?.profile?.name, "Office")
        XCTAssertEqual(configurations.first?.profile?.deviceIdentifier, profile.deviceIdentifier)

        do {
            try await store.rename(profile.id, to: "\t")
            XCTFail("renamed")
        } catch ProfileStoreError.invalidName {}
        do {
            try await store.rename(UUID(), to: "Other")
            XCTFail("renamed")
        } catch ProfileStoreError.profileNotFound {}
        XCTAssertEqual(store.profiles.first?.name, "Office")
    }

    func testDelete() async throws {
        let home = try await fixture.add("Home")
        let office = try await fixture.add("Office")
        store.markUsed(office.id)
        try await store.delete(office.id)
        XCTAssertEqual(store.profiles, [home])
        XCTAssertNil(try fixture.secrets.data(for: office.secretKey))
        XCTAssertNotNil(try fixture.secrets.data(for: home.secretKey))
        let configurations = try await backend.loadConfigurations()
        XCTAssertEqual(configurations.map(\.profile), [home])
        // The profile used last is gone: the first one takes its place.
        XCTAssertEqual(store.lastUsedID, home.id)
        XCTAssertNil(fixture.defaults.string(forKey: ProfileStore.lastUsedKey))
    }

    func testDeleteKeepsTheTextWhenTheConfigurationStays() async throws {
        let home = try await fixture.add("Home")
        backend.nextRemoveError = Failure()
        do {
            try await store.delete(home.id)
            XCTFail("deleted")
        } catch is Failure {}
        XCTAssertEqual(store.profiles, [home])
        XCTAssertNotNil(try fixture.secrets.data(for: home.secretKey))
    }

    func testDeleteWhileConnectedStopsFirst() async throws {
        fixture.tearDown()
        fixture = Fixture(timing: .automatic(step: .milliseconds(1), stop: .milliseconds(1)))
        let home = try await fixture.add("Home")
        await fixture.connection.connect(home.id)
        await waitUntil("connected") { fixture.store.status(of: home.id) == .connected }

        try await fixture.store.delete(home.id)
        XCTAssertEqual(fixture.store.profiles, [])
        XCTAssertEqual(backend.status(of: VPNConfigurationHandle(home.id.uuidString)), .invalid)
        // The session ended by request: no failure, and its log was written.
        XCTAssertNil(fixture.connection.failure)
        let snapshot = try XCTUnwrap(LogSnapshot.read(from: fixture.snapshotURL))
        XCTAssertTrue(snapshot.entries.contains { $0.text == "Disconnecting" })
    }

    func testOrphanTextsAreRemovedOnLoad() async throws {
        let home = try await fixture.add("Home")
        let orphan = UUID().uuidString
        try fixture.secrets.setData(Data("orphan".utf8), for: orphan)
        try fixture.secrets.setData(Data("other".utf8), for: "not-a-profile")
        try await store.reload()
        XCTAssertEqual(Set(try fixture.secrets.allKeys()), [home.secretKey, "not-a-profile"])
    }

    func testLastUsedFallsBack() async throws {
        fixture.defaults.set(UUID().uuidString, forKey: ProfileStore.lastUsedKey)
        let home = try await fixture.add("Home")
        let office = try await fixture.add("Office")
        try await store.reload()
        XCTAssertEqual(store.lastUsedID, home.id)
        store.markUsed(office.id)
        XCTAssertEqual(store.lastUsedProfile, office)
        XCTAssertEqual(fixture.defaults.string(forKey: ProfileStore.lastUsedKey), office.id.uuidString)
        store.markUsed(UUID())
        XCTAssertEqual(store.lastUsedID, office.id)

        let other = ProfileStore(backend: backend, secretStore: fixture.secrets, defaults: fixture.defaults)
        try await other.reload()
        XCTAssertEqual(other.lastUsedID, office.id)
    }

    func testUndecodableConfigurationsAreKeptButHidden() async throws {
        let newer = UUID()
        let storedSecrets = [newer.uuidString: Data("newer".utf8), UUID().uuidString: Data("orphan".utf8)]
        fixture.tearDown()
        fixture = Fixture(secrets: storedSecrets) { defaults in
            defaults.set([["handle": newer.uuidString,
                           "configuration": ["formatVersion": 99, "id": newer.uuidString],
                           "onDemand": false]], forKey: StandInVPNBackend.storageKey)
        }
        try await fixture.store.reload()
        XCTAssertEqual(fixture.store.profiles, [])
        // Its text stays; a text of no configuration goes.
        XCTAssertEqual(try fixture.secrets.allKeys(), [newer.uuidString])
        let configurations = try await fixture.backend.loadConfigurations()
        XCTAssertEqual(configurations.count, 1)
        XCTAssertNil(configurations.first?.profile)
        XCTAssertEqual(configurations.first?.profileID, newer)
    }

    func testConfigurationWithoutIdKeepsAllTexts() async throws {
        let id = UUID()
        let storedSecrets = [id.uuidString: Data("a".utf8),
                             id.uuidString + Profile.credentialsKeySuffix: Data("b".utf8)]
        fixture.tearDown()
        fixture = Fixture(secrets: storedSecrets) { defaults in
            defaults.set([["handle": "odd", "configuration": ["something": 1], "onDemand": false],
                          ["handle": "emptied", "configuration": [String: Any](), "onDemand": false]],
                         forKey: StandInVPNBackend.storageKey)
        }
        try await fixture.store.reload()
        XCTAssertEqual(fixture.store.profiles, [])
        XCTAssertEqual(Set(try fixture.secrets.allKeys()), Set(storedSecrets.keys))
    }

    /// Makes the stand-in write the date added as a date, a value the system does not store.
    private func writeDates() {
        backend.providerConfigurationForSave = { profile in
            var dictionary = profile.providerConfiguration
            dictionary["added"] = profile.added
            return dictionary
        }
    }

    /// A provider configuration with a value the system does not store comes back empty
    /// from the stand-in, as from tvOS: the add fails, and nothing of the profile is left
    /// behind.
    func testAddFailsWhenTheConfigurationComesBackEmpty() async throws {
        try await store.reload()
        writeDates()
        do {
            _ = try await addWithCredentials(Self.all)
            XCTFail("added")
        } catch {}
        XCTAssertEqual(store.profiles, [])
        XCTAssertEqual(try fixture.secrets.allKeys(), [])
        let configurations = try await backend.loadConfigurations()
        XCTAssertTrue(configurations.isEmpty)
    }

    /// A rename whose configuration comes back empty fails and leaves the configuration
    /// there, without a profile and without a profile id. The next load then cannot tell
    /// whose it is and keeps every text and every credential.
    func testRenameWhoseConfigurationComesBackEmpty() async throws {
        let home = try await fixture.add("Home", signIn: Self.userPass, credentials: Self.all)
        let office = try await fixture.add("Office")
        let handle = fixture.handle(home)
        writeDates()
        do {
            try await store.rename(home.id, to: "Garden")
            XCTFail("renamed")
        } catch {}
        XCTAssertEqual(store.profile(home.id)?.name, "Home")

        let configurations = try await backend.loadConfigurations()
        let emptied = try XCTUnwrap(configurations.first { $0.handle == handle })
        XCTAssertNil(emptied.profile)
        XCTAssertNil(emptied.profileID)
        XCTAssertEqual(configurations.compactMap(\.profile), [office])

        let keys = Set(try fixture.secrets.allKeys())
        XCTAssertTrue(keys.contains(home.secretKey))
        XCTAssertTrue(keys.contains(home.credentialsKey))
        try await store.reload()
        XCTAssertEqual(store.profiles, [office])
        XCTAssertEqual(Set(try fixture.secrets.allKeys()), keys)
    }

    func testDuplicateConfigurationsShowOnce() async throws {
        let profile = Profile(name: "Home", serverHost: "vpn.example.net", serverPort: 1194, transportProtocol: "UDP")
        fixture.tearDown()
        fixture = Fixture { defaults in
            let record: [String: Any] = ["handle": profile.id.uuidString, "configuration": profile.providerConfiguration,
                                         "onDemand": false]
            defaults.set([record, record], forKey: StandInVPNBackend.storageKey)
        }
        try await fixture.store.reload()
        XCTAssertEqual(fixture.store.profiles, [profile])
    }

    // MARK: Credentials

    private static let userPass = SignInRequirements(clientCertificate: true, userNameAndPassword: true)
    private static let all = StoredCredentials(userName: "alice", password: "secret", privateKeyPassword: "key-secret")

    private func addWithCredentials(_ credentials: StoredCredentials?,
                                    signIn: SignInRequirements = ProfileStoreTests.userPass) async throws -> Profile {
        try await store.add(ProfileCandidate(name: "Home", serverHost: "vpn.example.net", serverPort: 1194,
                                             transportProtocol: "UDP", signIn: signIn, text: "client\n",
                                             credentials: credentials))
    }

    private func storedCredentials(_ profile: Profile) throws -> StoredCredentials? {
        try fixture.secrets.data(for: profile.credentialsKey).flatMap(StoredCredentials.decode)
    }

    func testAddStoresCredentials() async throws {
        try await store.reload()
        let both = SignInRequirements(clientCertificate: true, userNameAndPassword: true, privateKeyPassword: true)
        let profile = try await addWithCredentials(Self.all, signIn: both)
        XCTAssertEqual(profile.signIn, both)
        XCTAssertEqual(try storedCredentials(profile), Self.all)
        XCTAssertEqual(store.credentials(for: profile.id), Self.all)
        XCTAssertEqual(store.userName(for: profile.id), "alice")
        XCTAssertTrue(store.hasSavedPassword(profile.id))

        // A new store reads the same.
        let other = ProfileStore(backend: backend, secretStore: fixture.secrets, defaults: fixture.defaults)
        try await other.reload()
        XCTAssertEqual(other.profiles.first?.signIn, both)
        XCTAssertEqual(other.userName(for: profile.id), "alice")
        XCTAssertTrue(other.hasSavedPassword(profile.id))
    }

    func testAddWithoutCredentialsStoresNone() async throws {
        let profile = try await addWithCredentials(nil)
        XCTAssertNil(try fixture.secrets.data(for: profile.credentialsKey))
        XCTAssertNil(store.credentials(for: profile.id))
        XCTAssertNil(store.userName(for: profile.id))
        XCTAssertFalse(store.hasSavedPassword(profile.id))
        // Empty credentials are no credentials.
        let empty = try await addWithCredentials(StoredCredentials(userName: "", password: ""))
        XCTAssertNil(try fixture.secrets.data(for: empty.credentialsKey))
    }

    func testPasswordsAreDroppedWhenSavingIsNotAllowed() async throws {
        var signIn = Self.userPass
        signIn.privateKeyPassword = true
        signIn.allowsPasswordSave = false
        let profile = try await addWithCredentials(Self.all, signIn: signIn)
        XCTAssertEqual(try storedCredentials(profile), StoredCredentials(userName: "alice"))
        XCTAssertEqual(store.userName(for: profile.id), "alice")
        XCTAssertFalse(store.hasSavedPassword(profile.id))

        try store.setCredentials(Self.all, for: profile.id)
        XCTAssertEqual(try storedCredentials(profile), StoredCredentials(userName: "alice"))
        // Passwords alone leave nothing to store.
        try store.setCredentials(StoredCredentials(password: "secret"), for: profile.id)
        XCTAssertNil(try fixture.secrets.data(for: profile.credentialsKey))
    }

    func testPasswordsTheProfileDoesNotAskForAreDropped() async throws {
        let profile = try await addWithCredentials(Self.all)
        XCTAssertEqual(try storedCredentials(profile), StoredCredentials(userName: "alice", password: "secret"))
        let keyOnly = SignInRequirements(clientCertificate: true, privateKeyPassword: true)
        let other = try await addWithCredentials(Self.all, signIn: keyOnly)
        XCTAssertEqual(try storedCredentials(other), StoredCredentials(userName: "alice", privateKeyPassword: "key-secret"))
    }

    func testDeleteRemovesCredentials() async throws {
        let profile = try await addWithCredentials(Self.all)
        try await store.delete(profile.id)
        XCTAssertEqual(try fixture.secrets.allKeys(), [])
        XCTAssertNil(store.userName(for: profile.id))
        XCTAssertFalse(store.hasSavedPassword(profile.id))
    }

    func testCredentialsAreRemovedWhenTheConfigurationFails() async throws {
        try await store.reload()
        backend.nextSaveError = Failure()
        do {
            _ = try await addWithCredentials(Self.all)
            XCTFail("added")
        } catch is Failure {}
        XCTAssertEqual(try fixture.secrets.allKeys(), [])
        XCTAssertEqual(store.profiles, [])
    }

    func testOrphanCredentialsAreRemovedOnLoad() async throws {
        let profile = try await addWithCredentials(Self.all)
        let orphan = Profile(name: "Gone", serverHost: "vpn.example.net", serverPort: 1194, transportProtocol: "UDP")
        try fixture.secrets.setData(try Self.all.encoded(), for: orphan.credentialsKey)
        try fixture.secrets.setData(Data("other".utf8), for: "not-a-profile.credentials")
        try await store.reload()
        XCTAssertEqual(Set(try fixture.secrets.allKeys()),
                       [profile.secretKey, profile.credentialsKey, "not-a-profile.credentials"])
        XCTAssertEqual(store.userName(for: profile.id), "alice")
    }

    func testCredentialsOfAnUndecodableConfigurationAreKept() async throws {
        let newer = UUID()
        let credentialsKey = newer.uuidString + Profile.credentialsKeySuffix
        let storedSecrets = [newer.uuidString: Data("newer".utf8), credentialsKey: try Self.all.encoded()]
        fixture.tearDown()
        fixture = Fixture(secrets: storedSecrets) { defaults in
            defaults.set([["handle": newer.uuidString,
                           "configuration": ["formatVersion": 99, "id": newer.uuidString],
                           "onDemand": false]], forKey: StandInVPNBackend.storageKey)
        }
        try await fixture.store.reload()
        XCTAssertEqual(Set(try fixture.secrets.allKeys()), [newer.uuidString, credentialsKey])
    }

    func testSetCredentials() async throws {
        let profile = try await addWithCredentials(nil)
        try store.setCredentials(StoredCredentials(userName: "bob", password: "pässwörd 🔑"), for: profile.id)
        XCTAssertEqual(store.credentials(for: profile.id), StoredCredentials(userName: "bob", password: "pässwörd 🔑"))
        XCTAssertEqual(store.userName(for: profile.id), "bob")
        XCTAssertTrue(store.hasSavedPassword(profile.id))

        // An empty value removes the item.
        try store.setCredentials(StoredCredentials(userName: "", password: ""), for: profile.id)
        XCTAssertNil(try fixture.secrets.data(for: profile.credentialsKey))
        XCTAssertNil(store.userName(for: profile.id))
        XCTAssertFalse(store.hasSavedPassword(profile.id))

        try store.setCredentials(StoredCredentials(userName: "bob"), for: profile.id)
        try store.setCredentials(nil, for: profile.id)
        XCTAssertNil(try fixture.secrets.data(for: profile.credentialsKey))

        XCTAssertThrowsError(try store.setCredentials(Self.all, for: UUID())) { error in
            XCTAssertEqual(error as? ProfileStoreError, .profileNotFound)
        }
    }

    func testCredentialChangesAreObserved() async throws {
        let profile = try await addWithCredentials(nil)
        /// Whether a change of what `read` reads is reported while `change` runs.
        func observe(_ read: @escaping () -> Void, change: () throws -> Void) rethrows -> Bool {
            let changed = OSAllocatedUnfairLock(initialState: false)
            withObservationTracking(read) { changed.withLock { $0 = true } }
            try change()
            return changed.withLock { $0 }
        }
        XCTAssertTrue(try observe({ _ = self.store.userName(for: profile.id) }) {
            try store.setCredentials(StoredCredentials(userName: "alice"), for: profile.id)
        })
        XCTAssertEqual(store.userName(for: profile.id), "alice")
        XCTAssertTrue(try observe({ _ = self.store.hasSavedPassword(profile.id) }) {
            try store.setCredentials(StoredCredentials(userName: "alice", password: "secret"), for: profile.id)
        })
        XCTAssertTrue(store.hasSavedPassword(profile.id))
        XCTAssertTrue(try observe({ _ = self.store.hasSavedPassword(profile.id) }) {
            try store.setCredentials(nil, for: profile.id)
        })
        XCTAssertFalse(store.hasSavedPassword(profile.id))
    }
}

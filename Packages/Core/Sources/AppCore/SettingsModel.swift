// The app's settings. Connect On Demand is a stored flag; it is applied to the
// configuration of the profile used last and removed from all others, and applied again
// whenever the profile used last changes.
//
// A disconnect asked for in the app turns on-demand off for that configuration (see
// ProfileStore.stop); the flag stays on and the next connect applies it again.
//
// A start by the system carries no sign-in values, so on-demand is left off for a profile
// that cannot start without the user: one that asks at every connect, or one whose needed
// values are not all stored. `onDemandRestriction` says so, and the setting is applied
// again whenever the stored credentials of a profile change. The flag stays as it is.

import Foundation
import Observation
import Shared

@MainActor
@Observable
public final class SettingsModel {
    /// The UserDefaults key of the Connect On Demand flag.
    public static let connectOnDemandKey = "connectOnDemand"

    /// Connect On Demand as the user set it. Setting it stores it and applies it.
    public var connectOnDemand: Bool {
        didSet {
            guard connectOnDemand != oldValue else { return }
            defaults.set(connectOnDemand, forKey: Self.connectOnDemandKey)
            Task { await self.apply() }
        }
    }

    /// The error of the last application that failed, or nil after one that succeeded.
    public private(set) var lastApplyError: (any Error)?

    /// The profile used last cannot be started without the user, so Connect On Demand is
    /// not applied to it (whatever the flag); nil when it can be, or without profiles.
    /// Brought up to date by every application.
    public private(set) var onDemandRestriction: OnDemandRestriction?

    @ObservationIgnored private let store: ProfileStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var applying: Task<Void, Never>?

    public init(store: ProfileStore, defaults: UserDefaults) {
        self.store = store
        self.defaults = defaults
        connectOnDemand = defaults.bool(forKey: Self.connectOnDemandKey)
        store.addLastUsedObserver { [weak self] in
            guard let self else { return }
            Task { await self.apply() }
        }
        store.addCredentialsObserver { [weak self] _ in
            guard let self else { return }
            Task { await self.apply() }
        }
    }

    /// Brings every configuration in line with the flag. Runs after any application still
    /// in progress, so that two never interleave.
    public func apply() async {
        let previous = applying
        let task = Task { [weak self] in
            await previous?.value
            await self?.applyNow()
        }
        applying = task
        await task.value
    }

    private func applyNow() async {
        let lastUsed = store.lastUsedID
        let restriction = lastUsed.flatMap { id in
            store.startWithoutUserRestriction(id).map { OnDemandRestriction(profileID: id, reason: $0) }
        }
        if onDemandRestriction != restriction { onDemandRestriction = restriction }
        let target = connectOnDemand && restriction == nil ? lastUsed : nil
        var failure: (any Error)?
        // Off first, then on: only one configuration can be enabled at a time.
        let changes = store.profiles
            .map { (id: $0.id, enabled: $0.id == target) }
            .filter { store.isOnDemandEnabled($0.id) != $0.enabled }
            .sorted { !$0.enabled && $1.enabled }
        for change in changes {
            do {
                try await store.setOnDemand(change.enabled, for: change.id)
            } catch {
                failure = error
            }
        }
        lastApplyError = failure
    }
}

/// Connect On Demand is not applied to a profile, and why.
public struct OnDemandRestriction: Sendable, Equatable {
    /// The profile concerned: the one used last.
    public var profileID: UUID
    public var reason: StartWithoutUserRestriction

    public init(profileID: UUID, reason: StartWithoutUserRestriction) {
        self.profileID = profileID
        self.reason = reason
    }
}

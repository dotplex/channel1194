// What the screens need for signing in: the Sign In screen's fields (SignInPrompt), what the
// user typed into them (SignInEntry), and what the Sign-in and Password rows of the Review
// Profile and Profile screens are about (SignInSummary). Values only, no sentences: the
// texts live in the app's String Catalog. Nothing here holds a stored password.

import Foundation
import Shared

/// One field of the Sign In screen.
public enum SignInField: String, Sendable, Hashable, CaseIterable {
    case userName
    case password
    case staticChallengeResponse
    case privateKeyPassword
}

// MARK: - Prompt

/// What the Sign In screen shows for one profile. Holds no secret: of a stored password it
/// knows only that one is saved.
public struct SignInPrompt: Sendable, Equatable, Identifiable {
    /// The User Name field.
    public enum UserNameField: Sendable, Equatable {
        /// No user name is asked.
        case none
        /// The user types it; `initial` is the stored user name, the field's start value.
        case editable(initial: String?)
        /// The profile fixes it; shown, not typed.
        case fixed(String)
    }

    /// A password field: the sign-in password or the private key's.
    public struct PasswordField: Sendable, Equatable {
        /// A password is saved for it: the screen shows "Saved" in the empty field, and a
        /// field left empty uses the saved one.
        public var isSaved: Bool

        public init(isSaved: Bool) {
            self.isSaved = isSaved
        }
    }

    /// Why the screen appears, when it is because the last attempt was refused.
    public enum Reason: Sendable, Equatable {
        /// The server rejected the user name, password or challenge answer.
        case credentialsRejected
        /// The private key could not be decrypted with the password given.
        case privateKeyPasswordRejected
    }

    public var profileID: UUID
    public var profileName: String
    public var userName: UserNameField
    /// The Password field; nil when no sign-in password is asked.
    public var password: PasswordField?
    /// The challenge's text and whether its answer may be shown while typed; nil when the
    /// profile has none. The answer is asked at every connect and never saved.
    public var staticChallenge: StaticChallenge?
    /// The private-key password field; nil when the key has no password.
    public var privateKeyPassword: PasswordField?
    /// The Save Password switch is shown: the profile allows saving and a password of
    /// either kind is asked.
    public var showsSavePassword: Bool
    /// The switch's start value: on, unless the user turned it off before (a stored user
    /// name but no stored password, although one could be stored). False when the switch
    /// is not shown.
    public var savePasswordInitially: Bool
    public var reason: Reason?

    public var id: UUID { profileID }

    public init(profileID: UUID, profileName: String, userName: UserNameField, password: PasswordField?,
                staticChallenge: StaticChallenge?, privateKeyPassword: PasswordField?, showsSavePassword: Bool,
                savePasswordInitially: Bool, reason: Reason?) {
        self.profileID = profileID
        self.profileName = profileName
        self.userName = userName
        self.password = password
        self.staticChallenge = staticChallenge
        self.privateKeyPassword = privateKeyPassword
        self.showsSavePassword = showsSavePassword
        self.savePasswordInitially = savePasswordInitially
        self.reason = reason
    }

    /// The entry the screen starts with: the stored user name in its field and the Save
    /// Password switch at its start value; everything else empty.
    public var initialEntry: SignInEntry {
        var entry = SignInEntry(savePassword: savePasswordInitially)
        if case .editable(let initial) = userName { entry.userName = initial }
        return entry
    }

    /// The fields that `entry` leaves empty although the connect needs them: an editable
    /// user name, a password that is not saved, the challenge answer, a private-key
    /// password that is not saved. Connect does nothing until this is empty.
    public func missingFields(in entry: SignInEntry) -> Set<SignInField> {
        var missing: Set<SignInField> = []
        if case .editable = userName, isEmpty(entry.userName) { missing.insert(.userName) }
        if let password, !password.isSaved, isEmpty(entry.password) { missing.insert(.password) }
        if staticChallenge != nil, isEmpty(entry.staticChallengeResponse) { missing.insert(.staticChallengeResponse) }
        if let privateKeyPassword, !privateKeyPassword.isSaved, isEmpty(entry.privateKeyPassword) {
            missing.insert(.privateKeyPassword)
        }
        return missing
    }

    /// `entry` has every value the connect needs.
    public func isComplete(_ entry: SignInEntry) -> Bool {
        missingFields(in: entry).isEmpty
    }

    /// The screen must appear before a connect: a value is needed that the app does not
    /// have stored, or the last attempt was refused.
    var isNeededAtConnect: Bool {
        if reason != nil { return true }
        if case .editable(let initial) = userName, isEmpty(initial) { return true }
        if password?.isSaved == false || privateKeyPassword?.isSaved == false { return true }
        return staticChallenge != nil
    }

    /// The prompt for `profile`, or nil when it asks for nothing.
    /// - Parameters:
    ///   - stored: what is stored for the profile; never a password.
    ///   - refusal: the sign-in failure of the profile's last attempt, if the model
    ///     remembers one. After `credentialsRequired` the stored passwords count as not
    ///     saved, since the session could not use them; after `privateKeyPasswordRejected`
    ///     the stored private-key password does, since it was the one refused.
    static func make(for profile: Profile, stored: StoredState, refusal: TunnelFailure.Reason?) -> SignInPrompt? {
        let requirements = profile.signIn
        guard requirements.asksForAnything else { return nil }
        let storedUsable = refusal != .credentialsRequired
        let userName: UserNameField
        if !requirements.userNameAndPassword {
            userName = .none
        } else if let locked = requirements.lockedUserName, !locked.isEmpty {
            userName = .fixed(locked)
        } else {
            userName = .editable(initial: stored.userName.flatMap { $0.isEmpty ? nil : $0 })
        }
        let password = requirements.userNameAndPassword
            ? PasswordField(isSaved: storedUsable && requirements.allowsPasswordSave && stored.hasPassword)
            : nil
        let keyPassword = requirements.privateKeyPassword
            ? PasswordField(isSaved: storedUsable && refusal != .privateKeyPasswordRejected
                && requirements.allowsPasswordSave && stored.hasPrivateKeyPassword)
            : nil
        let showsSave = requirements.canSavePasswords
        let turnedOffBefore = !isEmptyString(stored.userName) && !stored.hasPassword && !stored.hasPrivateKeyPassword
        let reason: Reason? = switch refusal {
        case .credentialsRejected: .credentialsRejected
        case .privateKeyPasswordRejected: .privateKeyPasswordRejected
        default: nil
        }
        return SignInPrompt(profileID: profile.id, profileName: profile.name, userName: userName, password: password,
                            staticChallenge: requirements.userNameAndPassword ? requirements.staticChallenge : nil,
                            privateKeyPassword: keyPassword, showsSavePassword: showsSave,
                            savePasswordInitially: showsSave && !turnedOffBefore, reason: reason)
    }

    /// What is stored for a profile, as far as a prompt needs it.
    struct StoredState: Equatable {
        var userName: String?
        var hasPassword = false
        var hasPrivateKeyPassword = false
    }

    private func isEmpty(_ value: String?) -> Bool { isEmptyString(value) }
}

private func isEmptyString(_ value: String?) -> Bool {
    value?.isEmpty ?? true
}

// MARK: - Entry

/// What the user typed on the Sign In screen. An empty string counts as a field left
/// empty. The description never shows a value.
public struct SignInEntry: Sendable, Equatable {
    public var userName: String?
    public var password: String?
    public var staticChallengeResponse: String?
    public var privateKeyPassword: String?
    /// The Save Password switch. Ignored when the switch is not shown.
    public var savePassword: Bool

    public init(userName: String? = nil, password: String? = nil, staticChallengeResponse: String? = nil,
                privateKeyPassword: String? = nil, savePassword: Bool = true) {
        self.userName = userName
        self.password = password
        self.staticChallengeResponse = staticChallengeResponse
        self.privateKeyPassword = privateKeyPassword
        self.savePassword = savePassword
    }
}

extension SignInEntry: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        func presence(_ value: String?) -> String { value == nil ? "none" : "set" }
        return "SignInEntry(userName: \(presence(userName)), password: \(presence(password)), "
            + "staticChallengeResponse: \(presence(staticChallengeResponse)), "
            + "privateKeyPassword: \(presence(privateKeyPassword)), savePassword: \(savePassword))"
    }

    public var debugDescription: String { description }

    /// No children, so that dump() and the debugger show the description only.
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

// MARK: - Rows

/// What the Sign-in and Password rows of the Review Profile and Profile screens are about.
public struct SignInSummary: Sendable, Equatable {
    /// The Password row.
    public enum PasswordState: Sendable, Equatable {
        /// No password of either kind is asked; the row is not shown.
        case notAsked
        /// Every password the profile asks for is saved.
        case saved
        /// Asked at each connect, because the profile does not allow saving it.
        case askedAtEachConnect
        /// Not entered yet (or not all of them): the Sign In screen asks at the next
        /// connect.
        case notEntered
    }

    /// The profile signs in with a client certificate.
    public var usesCertificate: Bool
    /// A user name and password are asked.
    public var asksForUserNameAndPassword: Bool
    /// The user name known for the profile: fixed by it, or stored. Nil when none is asked
    /// or none is known yet.
    public var userName: String?
    /// `userName` is fixed by the profile.
    public var isUserNameFixed: Bool
    /// User name and password stand in the profile itself; nothing is asked for them.
    public var credentialsInProfile: Bool
    /// A private-key password is asked.
    public var asksForPrivateKeyPassword: Bool
    public var password: PasswordState
    /// A code (the answer to a static challenge) is asked at each connect.
    public var asksForCodeAtEachConnect: Bool

    /// The summary from what a profile needs and what is stored for it.
    public init(requirements: SignInRequirements, storedUserName: String?, hasSavedSignInPassword: Bool,
                hasSavedPrivateKeyPassword: Bool) {
        usesCertificate = requirements.clientCertificate
        asksForUserNameAndPassword = requirements.userNameAndPassword
        credentialsInProfile = requirements.embeddedCredentials && !requirements.userNameAndPassword
        asksForPrivateKeyPassword = requirements.privateKeyPassword
        asksForCodeAtEachConnect = requirements.userNameAndPassword && requirements.staticChallenge != nil
        if let locked = requirements.lockedUserName, !locked.isEmpty, requirements.userNameAndPassword {
            userName = locked
            isUserNameFixed = true
        } else {
            userName = requirements.userNameAndPassword ? storedUserName.flatMap { $0.isEmpty ? nil : $0 } : nil
            isUserNameFixed = false
        }
        if !requirements.asksForPassword {
            password = .notAsked
        } else if !requirements.allowsPasswordSave {
            password = .askedAtEachConnect
        } else {
            let saved = (!requirements.userNameAndPassword || hasSavedSignInPassword)
                && (!requirements.privateKeyPassword || hasSavedPrivateKeyPassword)
            password = saved ? .saved : .notEntered
        }
    }

    /// The summary of a stored profile, from the store's observed state.
    @MainActor
    public init(profile: Profile, store: ProfileStore) {
        self.init(requirements: profile.signIn, storedUserName: store.userName(for: profile.id),
                  hasSavedSignInPassword: store.hasSavedSignInPassword(profile.id),
                  hasSavedPrivateKeyPassword: store.hasSavedPrivateKeyPassword(profile.id))
    }

    /// The summary of a candidate before it is stored, with the credentials it carries (for
    /// example from the import page) as the store's rule for saving will keep them.
    @MainActor
    public init(candidate: ProfileCandidate) {
        let kept = candidate.credentials.flatMap { ProfileStore.storable($0, for: candidate.signIn) }
        self.init(requirements: candidate.signIn, storedUserName: kept?.userName,
                  hasSavedSignInPassword: !isEmptyString(kept?.password),
                  hasSavedPrivateKeyPassword: !isEmptyString(kept?.privateKeyPassword))
    }
}

// MARK: - Starting without the user

extension ProfileStore {
    /// What is stored for a profile, as a prompt needs it. Observed.
    func storedState(_ id: UUID) -> SignInPrompt.StoredState {
        SignInPrompt.StoredState(userName: userName(for: id), hasPassword: hasSavedSignInPassword(id),
                                 hasPrivateKeyPassword: hasSavedPrivateKeyPassword(id))
    }

    /// Why a profile cannot be started without the user (by the system, on demand), or nil
    /// when it can: everything it asks for is stored, or it asks for nothing. Observed.
    public func startWithoutUserRestriction(_ id: UUID) -> StartWithoutUserRestriction? {
        guard let profile = profile(id) else { return nil }
        let requirements = profile.signIn
        if requirements.needsInputAtEveryConnect { return .inputAtEveryConnect }
        guard requirements.asksForAnything else { return nil }
        var complete = true
        if requirements.userNameAndPassword {
            let locked = !(requirements.lockedUserName?.isEmpty ?? true)
            if !locked && isEmptyString(userName(for: id)) { complete = false }
            if !hasSavedSignInPassword(id) { complete = false }
        }
        if requirements.privateKeyPassword && !hasSavedPrivateKeyPassword(id) { complete = false }
        return complete ? nil : .credentialsNotStored
    }
}

/// Why a profile cannot be started without the user, such as by Connect On Demand.
public enum StartWithoutUserRestriction: Sendable, Equatable {
    /// The profile asks at every connect: for a code, or for a password it does not allow
    /// to be saved.
    case inputAtEveryConnect
    /// A value it needs is not stored.
    case credentialsNotStored
}

// What the Add Profile and Review Profile screens show: one import session while the
// screen is visible, the profile under review, and adding it. The screens only read
// `phase` and `expectsCredentials` and call the actions.
//
// The page may send the sign-in details of the profile under review until it is added.
// When they arrive, the session replaces the candidate, and the review shows the new one.
// A profile held while the app is in the background has lost its page: the session has
// stopped, so the details can only be entered later on the Apple TV.

import AppCore
import CoreGraphics
import ImportServer
import Observation
import Shared
import UIKit

@MainActor
@Observable
final class ImportFlow {
    enum Phase: Equatable {
        case starting
        case waiting(ImportSession.Invitation)
        case failed(ImportSession.Failure)
        case reviewing(ProfileCandidate)
    }

    let session: ImportSession
    /// Storing the profile under review failed; cleared by the next attempt or by Cancel.
    private(set) var addFailed = false
    /// The profile under review, kept while the session is stopped because the app left the
    /// foreground.
    private var heldCandidate: ProfileCandidate?
    @ObservationIgnored private var isAdding = false
    @ObservationIgnored private var qrCode: (text: String, image: CGImage)?
    /// The idle timer's setting before the screen appeared; nil while it is not visible.
    @ObservationIgnored private var savedIdleTimerSetting: Bool?

    init(listening: ImportSession.Listening) {
        session = ImportSession(appName: AppInfo.name, deviceName: UIDevice.current.name, listening: listening)
    }

    var phase: Phase {
        if let heldCandidate { return .reviewing(heldCandidate) }
        switch session.state {
        case .stopped, .starting: return .starting
        case .waiting(let invitation): return .waiting(invitation)
        case .failed(let failure): return .failed(failure)
        case .received(let candidate): return .reviewing(candidate)
        }
    }

    /// The page exists only while the screen is visible and the app is in front. Meanwhile
    /// the Apple TV neither dims nor sleeps, because the user is busy on another device.
    func setVisible(_ visible: Bool) {
        if visible {
            if savedIdleTimerSetting == nil {
                savedIdleTimerSetting = UIApplication.shared.isIdleTimerDisabled
                UIApplication.shared.isIdleTimerDisabled = true
            }
            // A profile under review stays; Cancel starts a new round.
            if heldCandidate == nil { session.start() }
        } else {
            if case .received(let candidate) = session.state { heldCandidate = candidate }
            session.stop()
            if let savedIdleTimerSetting {
                UIApplication.shared.isIdleTimerDisabled = savedIdleTimerSetting
                self.savedIdleTimerSetting = nil
            }
        }
    }

    /// The page on the phone or computer may still send the sign-in details of the profile
    /// under review.
    var expectsCredentials: Bool {
        heldCandidate == nil && session.expectsCredentials
    }

    /// After a failure to start.
    func tryAgain() {
        session.start()
    }

    /// Drops the profile under review without storing it, with a new code.
    func cancelReview() {
        heldCandidate = nil
        addFailed = false
        session.startNewRound()
    }

    /// Stores the profile under review. Returns the stored profile, or nil when nothing was
    /// stored. The page can send no sign-in details after this, so that the candidate cannot
    /// change once it was read.
    func add(to store: ProfileStore) async -> Profile? {
        guard !isAdding else { return nil }
        session.stopExpectingCredentials()
        guard case .reviewing(let candidate) = phase else { return nil }
        isAdding = true
        defer { isAdding = false }
        addFailed = false
        do {
            return try await store.add(candidate)
        } catch {
            addFailed = true
            return nil
        }
    }

    /// The QR code of an invitation, one pixel per module, made once per invitation.
    func qrImage(for invitation: ImportSession.Invitation) -> CGImage? {
        if let qrCode, qrCode.text == invitation.qrText { return qrCode.image }
        guard let image = QRCodeImage.make(for: invitation.qrText, moduleSize: 1) else { return nil }
        qrCode = (invitation.qrText, image)
        return image
    }
}

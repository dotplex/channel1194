// The screens pushed from Main, and the path of the one navigation stack. Back pops one
// screen through the stack itself; the code only pushes and returns to Main.

import Foundation
import Observation
import SwiftUI

enum Route: Hashable {
    case addProfile
    case sendProfile
    case downloadProfile
    case profile(UUID)
    case rename(UUID)
    case signIn(UUID)
    case log
    case settings
    case privacyPolicy
    case licenses
    case license(LicenseEntry.ID)
}

/// Where Main puts the focus when it next gets it back.
enum MainFocus: Equatable {
    /// The main button, as after a connect started elsewhere.
    case primaryAction
    /// The row of a profile, as after the profile was added.
    case profile(UUID)
}

@MainActor
@Observable
final class Navigator {
    var path: [Route] = [] {
        didSet {
            // A screen pushed from Main drops a request Main has not fulfilled, so that it
            // cannot move the focus on a later return.
            if path.count > oldValue.count { focusRequest = nil }
        }
    }
    /// A change that failed after its screen was left, shown in an alert over any screen.
    var failure: LocalizedStringResource?
    /// Main moves the focus here when the focus next lands on Main, then clears this.
    var focusRequest: MainFocus?

    func push(_ route: Route) {
        path.append(route)
    }

    /// Goes back one screen.
    func pop() {
        if !path.isEmpty { path.removeLast() }
    }

    /// Goes back to Main. `focusing` puts the focus there instead of on the row the user
    /// left Main from.
    func popToRoot(focusing request: MainFocus? = nil) {
        focusRequest = request
        path.removeAll()
    }
}

extension View {
    /// The screen for each route. Attached once, to the root of the stack.
    func routeDestinations() -> some View {
        navigationDestination(for: Route.self) { route in
            Group {
                switch route {
                case .addProfile: AddProfileView()
                case .sendProfile: SendProfileView()
                case .downloadProfile: DownloadProfileView()
                case .profile(let id): ProfileView(profileID: id)
                case .rename(let id): RenameView(profileID: id)
                case .signIn(let id): SignInView(profileID: id)
                case .log: LogView()
                case .settings: SettingsView()
                case .privacyPolicy: PrivacyPolicyView()
                case .licenses: LicensesView()
                case .license(let id): LicenseTextView(entryID: id)
                }
            }
            // Safe-area padding, not plain padding: scroll views still reach up to the
            // title and scroll their content under it, but start below the extra space.
            .safeAreaPadding(.top, Route.spaceBelowTitle)
        }
    }
}

extension Route {
    /// Extra space between the large title of a pushed screen and its content. The system
    /// starts the content right below the title, which then nearly touches it.
    static let spaceBelowTitle: CGFloat = 32
}

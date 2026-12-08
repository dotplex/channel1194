// The app's entry point and composition root: builds the models once, loads the profiles
// and hands the models to the screens through the environment.

import AppCore
import Foundation
import ImportServer
import Shared
import SwiftUI

@main
struct TVApp: App {
    @State private var models: AppModels
    @State private var navigator = Navigator()
    @State private var isLoaded = false
    /// Runs before the profiles are loaded; only the simulator's test mode sets it.
    private let prepare: (@MainActor () async -> Void)?
    /// Only the simulator's test mode sets it; otherwise the system's appearance applies.
    private let colorScheme: ColorScheme?
    /// Where the import page listens; only the simulator's test mode changes it.
    private let importListening: ImportSession.Listening
    /// Downloads profiles from typed addresses; only the simulator's test mode replaces it.
    private let profileDownloader: ProfileDownloader
    #if targetEnvironment(simulator)
    /// Only the simulator's test mode sets it.
    private var importShownAddress: String?
    #endif

    init() {
        #if targetEnvironment(simulator)
        if let testMode = TestMode(arguments: ProcessInfo.processInfo.arguments) {
            _models = State(initialValue: testMode.models)
            prepare = { await testMode.seed() }
            colorScheme = testMode.colorScheme
            importListening = testMode.importListening
            importShownAddress = testMode.importShownAddress
            profileDownloader = testMode.profileDownloader
            return
        }
        #endif
        _models = State(initialValue: Self.makeModels())
        prepare = nil
        colorScheme = nil
        importListening = .localNetwork
        profileDownloader = ProfileDownloader(userAgent: AppInfo.userAgent)
    }

    var body: some Scene {
        WindowGroup {
            RootView(isLoaded: isLoaded)
                .environment(models.store)
                .environment(models.connection)
                .environment(models.settings)
                .environment(models.log)
                .environment(navigator)
                .environment(\.importListening, importListening)
                .environment(\.profileDownloader, profileDownloader)
                #if targetEnvironment(simulator)
                .environment(\.importShownAddress, importShownAddress)
                #endif
                .preferredColorScheme(colorScheme)
                .task {
                    guard !isLoaded else { return }
                    await prepare?()
                    // A failure shows on Main, which offers to try again.
                    try? await models.load()
                    isLoaded = true
                }
        }
    }

    /// The models on the system's VPN configurations, or on the stand-in in the simulator.
    @MainActor
    private static func makeModels() -> AppModels {
        let appGroup = infoString("AppGroupIdentifier")
        let container = SharedContainer(appGroupIdentifier: appGroup)
        let snapshotURL = container.logSnapshotURL
            ?? URL.cachesDirectory.appending(path: "LastSessionLog.plist", directoryHint: .notDirectory)
        return AppModels.make(extensionBundleIdentifier: infoString("TunnelBundleIdentifier"),
                              secretStore: container.secretStore,
                              defaults: .standard,
                              snapshotURL: snapshotURL)
    }

    private static func infoString(_ key: String) -> String {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String, !value.isEmpty else {
            fatalError("The app's Info.plist has no \(key).")
        }
        return value
    }
}

/// Main inside the navigation stack, once the profiles are loaded, and the alert for a
/// change that failed.
struct RootView: View {
    let isLoaded: Bool
    @Environment(Navigator.self) private var navigator

    var body: some View {
        @Bindable var navigator = navigator
        NavigationStack(path: $navigator.path) {
            Group {
                if isLoaded {
                    MainView()
                } else {
                    Color.clear
                }
            }
            .routeDestinations()
        }
        .alert(navigator.failure.map { Text($0) } ?? Text(verbatim: ""), isPresented: Binding {
            navigator.failure != nil
        } set: { isPresented in
            if !isPresented { navigator.failure = nil }
        }) {}
    }
}

// Values the screens read from the bundle, and the two addresses shown in Settings.

import Foundation

enum AppInfo {
    /// The app's name as the Home Screen shows it.
    static var name: String { string("CFBundleDisplayName") }
    static var version: String { string("CFBundleShortVersionString") }
    static var build: String { string("CFBundleVersion") }
    /// The app's name and version, such as "Channel 1194 1.0": the `User-Agent` of a
    /// download, in the form the tunnel reports to a VPN server as its GUI version.
    static var userAgent: String { "\(name) \(version)" }

    /// The SF Symbol that stands for the app on its own screens.
    static let symbolName = "network.badge.shield.half.filled"

    /// The address of the source code, in the short form to type in a browser.
    static let sourceCodeAddress = "github.com/dotplex/channel1194"
    /// The address of the support page, in the short form to type in a browser.
    static let supportAddress = "dotplex.com/ie/channel1194"

    private static func string(_ key: String) -> String {
        Bundle.main.object(forInfoDictionaryKey: key) as? String ?? ""
    }
}

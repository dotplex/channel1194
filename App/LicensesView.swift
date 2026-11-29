// The Licenses screen: one entry per bundled component and one for the app itself, each
// opening its full licence text. The texts are the licence files of the vendored sources
// and the repository's own LICENSE, copied into the bundle under Licenses/<entry id>/ at
// build time (see project.yml).

import SwiftUI

struct LicenseEntry: Identifiable, Hashable {
    /// The folder under Licenses/ in the bundle.
    let id: String
    /// Component and licence names are proper names and stay untranslated.
    let name: String
    let licenseName: String
    let files: [String]

    static let all: [LicenseEntry] = [
        // The notice that states the choice of licence, then the licence chosen.
        LicenseEntry(id: "openvpn3", name: "OpenVPN 3 Core", licenseName: "MPL 2.0",
                     files: ["LICENSE.md", "MPL-2.0.txt"]),
        LicenseEntry(id: "openssl", name: "OpenSSL", licenseName: "Apache 2.0", files: ["LICENSE.txt"]),
        LicenseEntry(id: "asio", name: "Asio", licenseName: "BSL 1.0", files: ["LICENSE_1_0.txt"]),
        LicenseEntry(id: "lz4", name: "LZ4", licenseName: "BSD 2-Clause", files: ["LICENSE"]),
        LicenseEntry(id: "noble-curves", name: "noble-curves", licenseName: "MIT", files: ["LICENSE"]),
        LicenseEntry(id: "noble-hashes", name: "noble-hashes", licenseName: "MIT", files: ["LICENSE"]),
        LicenseEntry(id: "noble-ciphers", name: "noble-ciphers", licenseName: "MIT", files: ["LICENSE"]),
        // The app's own code, under the name the Home Screen shows.
        LicenseEntry(id: "app", name: AppInfo.name, licenseName: "MIT", files: ["LICENSE"]),
    ]

    var bundlePaths: [String] { files.map { "Licenses/\(id)/\($0)" } }
}

struct LicensesView: View {
    var body: some View {
        SplitLayout {
            Text("This app contains open-source software. Select an entry to read its license.",
                 comment: "Explanation on the Licenses screen.")
                .multilineTextAlignment(.center)
        } content: {
            List(LicenseEntry.all) { entry in
                NavigationLink(value: Route.license(entry.id)) {
                    LabeledContent {
                        Text(verbatim: entry.licenseName)
                    } label: {
                        Text(verbatim: entry.name)
                    }
                }
                .accessibilityIdentifier("license.\(entry.id)")
            }
        }
        .navigationTitle(Text("Licenses", comment: "Row and screen title: the licenses of the bundled open-source software."))
    }
}

struct LicenseTextView: View {
    let entryID: LicenseEntry.ID
    @State private var document: TextDocument

    init(entryID: LicenseEntry.ID) {
        self.entryID = entryID
        let paths = LicenseEntry.all.first { $0.id == entryID }?.bundlePaths ?? []
        _document = State(initialValue: .bundled(paths))
    }

    private var entry: LicenseEntry? { LicenseEntry.all.first { $0.id == entryID } }

    var body: some View {
        DocumentView(document: document)
            .navigationTitle(Text(verbatim: entry?.name ?? ""))
    }
}

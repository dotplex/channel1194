// Finds what a profile refers to outside itself, and what the core's reading of a profile
// does not report about signing in. The core's reading does not name missing files, so the
// app scans the text for directives that would read them before it asks the core. It also
// does not say whether the profile carries a client certificate it uses, whether user name
// and password stand in the profile, or, for a profile that asks for no user name, whether
// it allows saving passwords; the scan finds those as the core would read them.
//
// The syntax follows the core's configuration format: one directive per line; words are
// separated by white space; single and double quotes group words and are removed; a
// backslash takes the next character as it is; `#` and `;` outside quotes start a comment;
// a line holding only `<tag>` opens an inline block that ends at a line that is exactly
// `</tag>`. Directive and tag names are case-sensitive, as in the core. Where a directive
// appears more than once, the last one counts, as in the core. The content of a
// `<connection>` block is itself a profile and is scanned the same way for files; it does
// not take part in signing in.

import Foundation

/// What the scan of a profile found.
struct ProfileScan: Equatable, Sendable {
    /// How the profile's last `auth-user-pass` gives user name and password.
    enum UserPass: Equatable, Sendable {
        /// `auth-user-pass` without an argument (or with `[inline]` and no block).
        case asked
        /// `auth-user-pass name`: from a file, which the app replaces by asking.
        case file(String)
        /// An inline `<auth-user-pass>` block with this many lines: one line is a user
        /// name, two or more are a user name and password.
        case inline(lines: Int)
    }

    /// Names of files the profile refers to, in the order they first appear.
    var fileReferences: [String] = []
    /// The profile has an inline client certificate: a `<cert>` or `<pkcs12>` block.
    var hasCertificateBlock = false
    /// The client certificate is not turned off by `setenv CLIENT_CERT 0` or
    /// `client-cert-not-required`.
    var clientCertificateEnabled = true
    /// The last `auth-user-pass`, nil without one.
    var userPass: UserPass?
    /// The value of the last `setenv USERNAME`, nil without one.
    var setenvUserName: String?
    /// The last `setenv ALLOW_PASSWORD_SAVE` or `allow-password-save` (which counts over
    /// the setenv), nil without one or with a value other than 0 or 1.
    var allowsPasswordSave: Bool?

    /// The profile carries a client certificate and uses it.
    var usesClientCertificate: Bool {
        hasCertificateBlock && clientCertificateEnabled
    }

    /// User name and password stand in the profile; the core uses them and asks nothing.
    var hasEmbeddedCredentials: Bool {
        if case .inline(let lines) = userPass { return lines >= 2 }
        return false
    }
}

enum ProfileScanner {
    /// Directives whose first argument names a file unless it is `[inline]`.
    static let fileDirectives: Set<String> = [
        "ca", "cert", "key", "extra-certs", "dh", "pkcs12",
        "tls-auth", "tls-crypt", "tls-crypt-v2", "secret", "static-key",
        "crl-verify", "relay-extra-ca", "relay-tls-auth",
        "http-proxy-user-pass",
    ]

    /// Values of the third argument of `http-proxy` that are not file names.
    static let httpProxyAuthKeywords: Set<String> = ["auto", "auto-nct", "stdin"]

    /// Tags of inline blocks that hold a client certificate.
    static let certificateTags: Set<String> = ["cert", "pkcs12"]

    static func scan(_ text: String) -> ProfileScan {
        var result = ProfileScan()
        var state = SignInState()
        scan(text, topLevel: true, into: &result, state: &state)
        var seen = Set<String>()
        result.fileReferences = result.fileReferences.filter { seen.insert($0).inserted }
        result.allowsPasswordSave = state.allowPasswordSaveOption ?? state.allowPasswordSaveSetenv
        return result
    }

    /// What is collected while scanning and resolved at the end.
    private struct SignInState {
        var allowPasswordSaveSetenv: Bool?
        var allowPasswordSaveOption: Bool?
    }

    private static func scan(_ text: String, topLevel: Bool, into result: inout ProfileScan,
                             state: inout SignInState) {
        var openTag: String?
        var block: [String] = []

        for line in lines(of: text) {
            if let tag = openTag {
                if line == "</\(tag)>" {
                    closeBlock(tag, content: block, topLevel: topLevel, into: &result, state: &state)
                    openTag = nil
                    block = []
                } else {
                    block.append(line)
                }
                continue
            }
            if isIgnored(line) { continue }
            let words = words(of: line)
            guard let name = words.first else { continue }
            if let tag = openTagName(name) {
                openTag = tag
                continue
            }
            directive(name, arguments: Array(words.dropFirst()), topLevel: topLevel, into: &result, state: &state)
        }
        // An unclosed block is left to the core, which refuses the profile.
    }

    private static func closeBlock(_ tag: String, content: [String], topLevel: Bool, into result: inout ProfileScan,
                                   state: inout SignInState) {
        if tag == "connection" {
            scan(content.joined(separator: "\n"), topLevel: false, into: &result, state: &state)
            return
        }
        guard topLevel else { return }
        if certificateTags.contains(tag) {
            result.hasCertificateBlock = true
        } else if tag == "auth-user-pass" {
            result.userPass = content.isEmpty ? .asked : .inline(lines: content.count)
        }
    }

    private static func directive(_ name: String, arguments: [String], topLevel: Bool, into result: inout ProfileScan,
                                  state: inout SignInState) {
        switch name {
        case "http-proxy":
            // http-proxy host port [authfile|auto|auto-nct|stdin] [method]
            if arguments.count >= 3, !httpProxyAuthKeywords.contains(arguments[2]), !isInline(arguments[2]) {
                result.fileReferences.append(arguments[2])
            }
        case "auth-user-pass" where topLevel:
            // A file of credentials is no missing file: the app asks for them instead.
            if let file = arguments.first, !isInline(file) {
                result.userPass = .file(file)
            } else {
                result.userPass = .asked
            }
        case "setenv" where topLevel:
            // setenv NAME value; the core compares NAME exactly and takes 0 or 1 for flags.
            guard arguments.count >= 2 else { break }
            switch arguments[0] {
            case "CLIENT_CERT": if let flag = flag(arguments[1]) { result.clientCertificateEnabled = flag }
            case "USERNAME": result.setenvUserName = arguments[1]
            case "ALLOW_PASSWORD_SAVE": if let flag = flag(arguments[1]) { state.allowPasswordSaveSetenv = flag }
            default: break
            }
        case "client-cert-not-required" where topLevel:
            result.clientCertificateEnabled = false
        case "allow-password-save" where topLevel:
            if let value = arguments.first, let flag = flag(value) { state.allowPasswordSaveOption = flag }
        default:
            if fileDirectives.contains(name), let file = arguments.first, !isInline(file) {
                result.fileReferences.append(file)
            }
        }
    }

    // MARK: - Syntax

    private static func isInline(_ argument: String) -> Bool {
        argument.lowercased() == "[inline]"
    }

    /// A flag as the core reads it: "0" or "1", nil for anything else.
    private static func flag(_ value: String) -> Bool? {
        switch value {
        case "0": false
        case "1": true
        default: nil
        }
    }

    /// The tag name of a word such as `<ca>`, or nil if the word is not an opening tag.
    private static func openTagName(_ word: String) -> String? {
        let scalars = Array(word.unicodeScalars)
        guard scalars.count >= 3, scalars.first == "<", scalars[1] != "/", scalars.last == ">" else { return nil }
        var name = String.UnicodeScalarView()
        name.append(contentsOf: scalars[1..<(scalars.count - 1)])
        return String(name)
    }

    /// The lines of `text`, split at line feeds only, each without a trailing carriage return.
    private static func lines(of text: String) -> [String] {
        text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            var view = String.UnicodeScalarView(line)
            if view.last == "\r" { view.removeLast() }
            return String(view)
        }
    }

    private static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
        scalar == " " || scalar == "\t" || scalar == "\r" || scalar == "\n" || scalar == "\u{0B}" || scalar == "\u{0C}"
    }

    private static func isComment(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "#" || scalar == ";"
    }

    /// A line that is blank or whose first character other than white space starts a comment.
    private static func isIgnored(_ line: String) -> Bool {
        guard let first = line.unicodeScalars.first(where: { !isSpace($0) }) else { return true }
        return isComment(first)
    }

    /// The words of a line, with quotes removed, escapes resolved and comments dropped.
    static func words(of line: String) -> [String] {
        var words: [String] = []
        var current = String.UnicodeScalarView()
        var inWord = false
        var inSingle = false
        var inDouble = false
        var escaped = false

        func finish() {
            if inWord { words.append(String(current)) }
            current = String.UnicodeScalarView()
            inWord = false
        }

        for scalar in line.unicodeScalars {
            if escaped {
                current.append(scalar)
                inWord = true
                escaped = false
            } else if scalar == "\\" {
                escaped = true
            } else if scalar == "\"" && !inSingle {
                inDouble.toggle()
                inWord = true
            } else if scalar == "'" && !inDouble {
                inSingle.toggle()
                inWord = true
            } else if inSingle || inDouble {
                current.append(scalar)
            } else if isComment(scalar) {
                break
            } else if isSpace(scalar) {
                finish()
            } else {
                current.append(scalar)
                inWord = true
            }
        }
        finish()
        return words
    }
}

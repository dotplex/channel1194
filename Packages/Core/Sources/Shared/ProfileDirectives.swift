// The few top-level directives of a profile that the session reads itself, and the rule
// for the text handed to the core, which the import check and the session share so that
// what the import accepts is what a connect can use. The core's reading of a profile takes
// the file name of `auth-user-pass name` for a locked user name. The core ends a connect on
// a directive it does not use (the check of unused options in openvpn/client/cliopt.hpp);
// a few such directives only tell a desktop client where to log or how to run, tell Windows
// to register its DNS servers, or ask for the key password on a terminal, which the app
// does itself. The text for the core tells the core to ignore those with its own
// `ignore-unknown-option`.
//
// The syntax follows the core's configuration format: one directive per line; words are
// separated by white space; single and double quotes group words and are removed; a
// backslash takes the next character as it is; `#` and `;` outside quotes start a comment;
// a line holding only `<tag>` opens an inline block that ends at a line that is exactly
// `</tag>`. Directive names are case-sensitive, and the last of a directive counts, as in
// the core. Only directives outside inline blocks are read.

import Foundation

public struct ProfileDirectives: Equatable, Sendable {
    /// The last `auth-user-pass` names a file (not `[inline]`), which the app replaces by
    /// asking.
    public var userPassFromFile = false
    /// The value of the last `setenv USERNAME`, nil without one.
    public var setenvUserName: String?
    /// The directives of `ignoredNames` the profile has, as a line or an inline block, in the
    /// order they first appear, each once.
    public var ignoredDirectives: [String] = []
    /// The last `cipher`, `data-ciphers`, `data-ciphers-fallback` or `ncp-ciphers` names an
    /// AES-CBC cipher, which the core offers only when told to.
    public var namesCBCCipher = false

    /// The directives the core is told to ignore. They mean nothing on this device: where a
    /// desktop client logs or writes its status, how it runs as a process, `register-dns`,
    /// which only concerns Windows, and `askpass`, since the app asks for the key password
    /// itself.
    public static let ignoredNames: Set<String> = [
        "log", "log-append", "status", "status-version", "syslog", "daemon", "writepid", "cd", "chroot",
        "errors-to-stderr", "register-dns", "askpass",
    ]

    public init() {}

    /// The AES-CBC ciphers the core offers besides its preferred ones. Other CBC ciphers
    /// (BF-CBC, DES, Camellia) are not among them.
    private static let cbcCiphers: Set<String> = ["AES-128-CBC", "AES-192-CBC", "AES-256-CBC"]
    /// The cipher directives that take a colon-separated list; `?` marks an optional entry.
    private static let cipherListDirectives: Set<String> = ["data-ciphers", "ncp-ciphers"]
    private static let cipherDirectives: Set<String> = ["cipher", "data-ciphers-fallback"]

    public static func scan(_ text: String) -> ProfileDirectives {
        var result = ProfileDirectives()
        var openTag: String?
        var cipherValues: [String: String] = [:]
        for line in lines(of: text) {
            if let tag = openTag {
                if line == "</\(tag)>" { openTag = nil }
                continue
            }
            let words = words(of: line)
            guard let name = words.first else { continue }
            if let tag = openTagName(name) {
                result.noteIgnored(tag)
                if tag == "auth-user-pass" { result.userPassFromFile = false }
                openTag = tag
                continue
            }
            result.noteIgnored(name)
            let arguments = words.dropFirst()
            switch name {
            case "auth-user-pass":
                if let file = arguments.first, file.lowercased() != "[inline]" {
                    result.userPassFromFile = true
                } else {
                    result.userPassFromFile = false
                }
            case "setenv":
                if arguments.count >= 2, arguments.first == "USERNAME" {
                    result.setenvUserName = arguments[arguments.startIndex + 1]
                }
            case _ where cipherDirectives.contains(name) || cipherListDirectives.contains(name):
                cipherValues[name] = arguments.first ?? ""
            default:
                break
            }
        }
        result.namesCBCCipher = cipherValues.contains { name, value in
            let entries = cipherListDirectives.contains(name)
                ? value.split(separator: ":").map { $0.hasPrefix("?") ? String($0.dropFirst()) : String($0) }
                : [value]
            return entries.contains { cbcCiphers.contains($0.uppercased()) }
        }
        return result
    }

    private mutating func noteIgnored(_ name: String) {
        if Self.ignoredNames.contains(name), !ignoredDirectives.contains(name) { ignoredDirectives.append(name) }
    }

    /// The text handed to the core: the profile as stored, with one line at the end that
    /// makes the core ignore the profile's `ignoredDirectives`, if it has any. Added at the
    /// end, so that a byte-order mark at the start stays in place.
    public static func coreText(for text: String) -> String {
        scan(text).coreText(for: text)
    }

    /// The text handed to the core, for the profile `text` these directives were scanned from.
    public func coreText(for text: String) -> String {
        guard !ignoredDirectives.isEmpty else { return text }
        let separator = text.isEmpty || text.hasSuffix("\n") ? "" : "\n"
        return text + separator + "ignore-unknown-option " + ignoredDirectives.joined(separator: " ") + "\n"
    }

    // MARK: - Syntax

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
            } else if scalar == "#" || scalar == ";" {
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

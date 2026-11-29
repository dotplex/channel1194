// Credentials for the probe, read from files so that they stay out of the shell history.
// Messages never contain a file's content.

import Foundation

struct Credentials: Equatable {
    var username: String
    var password: String
    /// The answer to the profile's static challenge, or nil.
    var staticChallengeResponse: String?

    struct ReadError: Error, Equatable {
        let message: String
    }

    /// Line 1 the user name, line 2 the password, an optional line 3 the answer to a
    /// static challenge. LF or CRLF line ends; a final line end is optional.
    static func parseAuth(_ text: String) throws(ReadError) -> Credentials {
        let lines = Credentials.lines(of: text)
        guard lines.count >= 2 else { throw ReadError(message: "the auth file needs a user name and a password line") }
        guard lines.count <= 3 else { throw ReadError(message: "the auth file has more than three lines") }
        guard !lines[0].isEmpty else { throw ReadError(message: "the auth file's user name is empty") }
        let response = lines.count == 3 && !lines[2].isEmpty ? lines[2] : nil
        return Credentials(username: lines[0], password: lines[1], staticChallengeResponse: response)
    }

    /// The first line is the password of the profile's private key.
    static func parseKeyPassword(_ text: String) throws(ReadError) -> String {
        guard let password = Credentials.lines(of: text).first, !password.isEmpty else {
            throw ReadError(message: "the key password file is empty")
        }
        return password
    }

    static func readAuth(path: String) throws(ReadError) -> Credentials {
        try parseAuth(read(path: path, what: "auth file"))
    }

    static func readKeyPassword(path: String) throws(ReadError) -> String {
        try parseKeyPassword(read(path: path, what: "key password file"))
    }

    private static func read(path: String, what: String) throws(ReadError) -> String {
        do {
            return try String(contentsOfFile: path, encoding: .utf8)
        } catch {
            throw ReadError(message: "cannot read the \(what): \(error.localizedDescription)")
        }
    }

    /// Splits at line ends, drops a stray trailing CR from each line and one final empty line.
    private static func lines(of text: String) -> [String] {
        // Swift treats CRLF as one character, so both line ends are separators.
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }).map { line in
            line.hasSuffix("\r") ? String(line.dropLast()) : String(line)
        }
        if lines.last == "" { lines.removeLast() }
        return lines
    }
}

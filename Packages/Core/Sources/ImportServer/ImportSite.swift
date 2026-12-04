// What the server serves: the page, its script and style, and the JavaScript libraries,
// all read from the bundled resources into memory when a session starts. Paths are looked
// up in an allow-list built from those resources; a request path is never joined to a
// folder. Every response carries the same security headers.

import AppCore
import CryptoKit
import Foundation
import WebLibraries

struct ImportSite: Sendable {
    struct File: Sendable {
        var data: Data
        var contentType: String
    }

    /// The prefix of every file but the page.
    static let assetPrefix = "/assets/"
    static let uploadPath = "/upload"
    static let uploadContentType = "application/octet-stream"

    /// Allowed GET paths other than "/", with their content.
    let files: [String: File]
    let pageTemplate: String
    let contentSecurityPolicy: String
    let title: String
    let heading: String

    struct ResourceMissing: Error {
        var name: String
    }

    /// Reads the page and the libraries from the bundles.
    static func load(appName: String, deviceName: String) throws -> ImportSite {
        let pageBundle = Bundle.module
        guard let pageFolder = pageBundle.url(forResource: "Page", withExtension: nil) else {
            throw ResourceMissing(name: "Page")
        }
        var files: [String: File] = [:]
        for (name, type) in [("page.js", javaScript), ("hpke.js", javaScript), ("page.css", "text/css; charset=utf-8")] {
            files[assetPrefix + name] = File(data: try read(pageFolder.appendingPathComponent(name)), contentType: type)
        }
        for folder in WebLibraries.folders {
            guard let root = WebLibraries.bundle.url(forResource: folder, withExtension: nil) else {
                throw ResourceMissing(name: folder)
            }
            for (relative, url) in try javaScriptFiles(under: root) {
                files[assetPrefix + "noble/" + folder + "/" + relative] = File(data: try read(url), contentType: javaScript)
            }
        }
        let template = String(decoding: try read(pageFolder.appendingPathComponent("index.html")), as: UTF8.self)
        let name = appName.isEmpty ? "Profile import" : appName
        return ImportSite(files: files, pageTemplate: template,
                          contentSecurityPolicy: contentSecurityPolicy(forPage: template),
                          title: name,
                          heading: "\(name) on \"\(deviceName)\"")
    }

    private static let javaScript = "text/javascript; charset=utf-8"

    private static func read(_ url: URL) throws -> Data {
        do {
            return try Data(contentsOf: url)
        } catch {
            throw ResourceMissing(name: url.lastPathComponent)
        }
    }

    /// The .js files below `root`, by path relative to it, without symbolic links.
    private static func javaScriptFiles(under root: URL) throws -> [(String, URL)] {
        let root = root.resolvingSymlinksInPath().standardizedFileURL
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else {
            throw ResourceMissing(name: root.lastPathComponent)
        }
        var result: [(String, URL)] = []
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        for case let url as URL in enumerator where url.pathExtension == "js" {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
            let path = url.resolvingSymlinksInPath().standardizedFileURL.path
            guard values?.isRegularFile == true, path.hasPrefix(rootPath) else { continue }
            result.append((String(path.dropFirst(rootPath.count)), url))
        }
        return result
    }

    /// Only the page's own scripts, styles and upload. The inline scripts (the import map
    /// and the check for old browsers) are allowed by their hashes.
    static func contentSecurityPolicy(forPage page: String) -> String {
        let sources = ["'self'"] + inlineScriptHashes(page).map { "'sha256-\($0)'" }
        return [
            "default-src 'none'",
            "script-src \(sources.joined(separator: " "))",
            "style-src 'self'",
            "connect-src 'self'",
            "img-src 'none'",
            "base-uri 'none'",
            "form-action 'none'",
            "frame-ancestors 'none'",
        ].joined(separator: "; ")
    }

    /// The base64 SHA-256 of the text of each <script> element without a src attribute.
    static func inlineScriptHashes(_ page: String) -> [String] {
        var hashes: [String] = []
        var rest = page[...]
        while let open = rest.range(of: "<script"), let tagEnd = rest.range(of: ">", range: open.upperBound..<rest.endIndex),
              let close = rest.range(of: "</script>", range: tagEnd.upperBound..<rest.endIndex) {
            if !rest[open.upperBound..<tagEnd.lowerBound].contains("src=") {
                let content = rest[tagEnd.upperBound..<close.lowerBound]
                hashes.append(Data(SHA256.hash(data: Data(content.utf8))).base64EncodedString())
            }
            rest = rest[close.upperBound...]
        }
        return hashes
    }

    // MARK: Routing

    enum Route {
        case page
        case file(File)
        case upload(Data)
        case response(HTTPResponse)
    }

    /// The values of the Host header that a request may carry: an address with the port, or
    /// a name with the port.
    struct AllowedHosts: Equatable, Sendable {
        var port: UInt16
        var addresses: Set<NetworkAddress>
        /// Host names, lower case, without the port.
        var names: Set<String> = []

        /// Allows no request.
        static let none = AllowedHosts(port: 0, addresses: [])

        /// Whether `host`, a Host header's value, names one of the addresses or names with
        /// the port. An IPv4 address and a name are compared as text, ignoring case. An IPv6
        /// address stands in brackets and is compared by value, because a browser writes the
        /// literal in its own way; a zone identifier is refused.
        func allows(_ host: String) -> Bool {
            let value = host.lowercased()
            let portSuffix = ":\(port)"
            if value.hasPrefix("[") {
                guard let close = value.firstIndex(of: "]"), value[close...].dropFirst() == portSuffix[...] else {
                    return false
                }
                let literal = String(value[value.index(after: value.startIndex)..<close])
                guard !literal.contains("%"), let address = NetworkAddress(literal), address.family == .ipv6 else {
                    return false
                }
                return addresses.contains(address)
            }
            guard value.hasSuffix(portSuffix) else { return false }
            let name = String(value.dropLast(portSuffix.count))
            return names.contains(name) || addresses.contains { $0.family == .ipv4 && $0.text == name }
        }
    }

    /// Decides what a request gets: a Host header that `hosts` does not allow gets 421.
    func route(_ request: HTTPRequest, hosts: AllowedHosts) -> Route {
        guard let host = request.header("Host"), hosts.allows(host) else {
            return .response(response(status: 421, text: "Misdirected request\n"))
        }
        let path = request.path
        if path == Self.uploadPath {
            guard request.method == "POST" else {
                return .response(response(status: 405, text: "Method not allowed\n", extra: [("Allow", "POST")]))
            }
            let type = request.header("Content-Type")?.lowercased()
            guard type == Self.uploadContentType else {
                return .response(Self.errorResponse(status: 415, reason: "bad-request", policy: contentSecurityPolicy))
            }
            return .upload(request.body)
        }
        guard path == "/" || files[path] != nil else {
            return .response(response(status: 404, text: "Not found\n"))
        }
        guard request.method == "GET" else {
            return .response(response(status: 405, text: "Method not allowed\n", extra: [("Allow", "GET")]))
        }
        return path == "/" ? .page : .file(files[path]!)
    }

    /// The page with the names and the current public key; an empty key tells the page that
    /// no upload is taken at the moment.
    func page(publicKey: Data?) -> HTTPResponse {
        let html = Self.fill(pageTemplate, with: [
            "TITLE": Self.escapeHTML(title),
            "HEADING": Self.escapeHTML(heading),
            "PUBLIC_KEY": publicKey?.base64EncodedString() ?? "",
            "MAX_SIZE": String(ProfileCheck.maximumSize),
        ])
        return response(status: 200, contentType: "text/html; charset=utf-8", body: Data(html.utf8))
    }

    /// Replaces each {{NAME}} in one pass, so that a value is never searched again.
    static func fill(_ template: String, with values: [String: String]) -> String {
        var out = ""
        var rest = template[...]
        while let open = rest.range(of: "{{"), let close = rest.range(of: "}}", range: open.upperBound..<rest.endIndex) {
            out += rest[..<open.lowerBound]
            let name = String(rest[open.upperBound..<close.lowerBound])
            out += values[name] ?? String(rest[open.lowerBound..<close.upperBound])
            rest = rest[close.upperBound...]
        }
        out += rest
        return out
    }

    func fileResponse(_ file: File) -> HTTPResponse {
        response(status: 200, contentType: file.contentType, body: file.data)
    }

    func response(status: Int, contentType: String, body: Data,
                  extra: [(name: String, value: String)] = []) -> HTTPResponse {
        Self.response(status: status, contentType: contentType, body: body, policy: contentSecurityPolicy, extra: extra)
    }

    func response(status: Int, text: String, extra: [(name: String, value: String)] = []) -> HTTPResponse {
        response(status: status, contentType: "text/plain; charset=utf-8", body: Data(text.utf8), extra: extra)
    }

    static func response(status: Int, contentType: String, body: Data, policy: String,
                         extra: [(name: String, value: String)] = []) -> HTTPResponse {
        HTTPResponse(status: status, headers: [
            ("Content-Type", contentType),
            ("Cache-Control", "no-store"),
            ("X-Content-Type-Options", "nosniff"),
            ("Referrer-Policy", "no-referrer"),
            ("Content-Security-Policy", policy),
            ("Cross-Origin-Resource-Policy", "same-origin"),
        ] + extra, body: body)
    }

    /// An answer in the clear, for an upload that could not be opened: {"error": reason}.
    static func errorResponse(status: Int, reason: String, policy: String) -> HTTPResponse {
        response(status: status, contentType: "application/json", body: Data("{\"error\":\"\(reason)\"}".utf8), policy: policy)
    }

    static func escapeHTML(_ text: String) -> String {
        var out = ""
        for character in text {
            switch character {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.append(character)
            }
        }
        return out
    }
}

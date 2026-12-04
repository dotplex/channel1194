import Foundation
import XCTest

@testable import ImportServer

/// The request parser on its own.
final class HTTPParserTests: XCTestCase {
    private let limits = HTTPLimits(maximumHeaderBytes: 1024, maximumHeaderCount: 8, maximumBodyBytes: 100)

    private func parse(_ text: String) throws(HTTPParseError) -> HTTPRequest? {
        var parser = HTTPRequestParser(limits: limits)
        return try parser.feed(Data(text.utf8))
    }

    private func error(_ text: String) -> HTTPParseError? {
        do {
            _ = try parse(text)
            return nil
        } catch {
            return error
        }
    }

    func testSimpleRequest() throws {
        let request = try XCTUnwrap(parse("GET /assets/page.js?x=1 HTTP/1.1\r\nHost: a:1\r\nX-Empty:\r\n\r\n"))
        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(request.target, "/assets/page.js?x=1")
        XCTAssertEqual(request.path, "/assets/page.js")
        XCTAssertEqual(request.header("host"), "a:1")
        XCTAssertEqual(request.header("X-Empty"), "")
        XCTAssertTrue(request.body.isEmpty)
    }

    func testBodyInPieces() throws {
        var parser = HTTPRequestParser(limits: limits)
        let text = "POST /upload HTTP/1.1\r\nHost: a\r\nContent-Length: 5\r\n\r\nhello"
        var request: HTTPRequest?
        for byte in Data(text.utf8) {
            XCTAssertNil(request)
            request = try parser.feed(Data([byte]))
        }
        XCTAssertEqual(request?.body, Data("hello".utf8))
    }

    func testPipelinedBytesAreIgnored() throws {
        let request = try XCTUnwrap(parse("POST /upload HTTP/1.1\r\nHost: a\r\nContent-Length: 2\r\n\r\nokGET / HTTP/1.1\r\n"))
        XCTAssertEqual(request.body, Data("ok".utf8))
    }

    func testErrors() {
        XCTAssertEqual(error("\u{16}\u{03}\u{01}"), .tls)
        XCTAssertEqual(error("get / HTTP/1.1\r\n\r\n"), .malformed)
        XCTAssertEqual(error(" GET / HTTP/1.1\r\n\r\n"), .malformed)
        XCTAssertEqual(error("GET  / HTTP/1.1\r\n\r\n"), .malformed)
        XCTAssertEqual(error("GET http://a/ HTTP/1.1\r\n\r\n"), .malformed)
        XCTAssertEqual(error("GET / HTTP/2.0\r\n\r\n"), .versionNotSupported)
        XCTAssertEqual(error("GET / HTTX/1.1\r\n\r\n"), .malformed)
        XCTAssertEqual(error("GET /\u{7F} HTTP/1.1\r\n\r\n"), .malformed)
        XCTAssertEqual(error("GET / HTTP/1.1\nHost: a\r\n\r\n"), .malformed)
        XCTAssertEqual(error("GET / HTTP/1.1\r\nHost : a\r\n\r\n"), .malformed)
        XCTAssertEqual(error("GET / HTTP/1.1\r\n folded\r\n\r\n"), .malformed)
        XCTAssertEqual(error("GET / HTTP/1.1\r\nNoColon\r\n\r\n"), .malformed)
        XCTAssertEqual(error("GET / HTTP/1.1\r\nA: b\u{0}c\r\n\r\n"), .malformed)
        XCTAssertEqual(error("POST / HTTP/1.1\r\nHost: a\r\n\r\n"), .lengthRequired)
        XCTAssertEqual(error("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n"), .transferEncodingNotSupported)
        XCTAssertEqual(error("POST / HTTP/1.1\r\nContent-Length: 101\r\n\r\n"), .bodyTooLarge)
        XCTAssertEqual(error("POST / HTTP/1.1\r\nContent-Length: -1\r\n\r\n"), .malformed)
        XCTAssertEqual(error("POST / HTTP/1.1\r\nContent-Length: 1, 1\r\n\r\n"), .malformed)
        XCTAssertEqual(error("POST / HTTP/1.1\r\nContent-Length: 1\r\nContent-Length: 2\r\n\r\n"), .malformed)
        XCTAssertEqual(error("POST / HTTP/1.1\r\nContent-Length: 99999999999999999999\r\n\r\n"), .malformed)
        let manyHeaders = (0..<9).map { "H\($0): v\r\n" }.joined()
        XCTAssertEqual(error("GET / HTTP/1.1\r\n\(manyHeaders)\r\n"), .headersTooLarge)
        XCTAssertEqual(error("GET / HTTP/1.1\r\nA: \(String(repeating: "x", count: 1100))"), .headersTooLarge)
        XCTAssertEqual(error("GET / HTTP/1.1\r\nA: \(String(repeating: "x", count: 1100))\r\n\r\n"), .headersTooLarge)
    }

    func testIncompleteNeedsMore() throws {
        XCTAssertNil(try parse("GET / HTTP/1.1\r\nHost: a\r\n"))
        XCTAssertNil(try parse("POST /upload HTTP/1.1\r\nContent-Length: 4\r\n\r\nab"))
    }

    func testRandomInputNeverCrashes() {
        var generator = SeededGenerator(seed: 42)
        let fragments = ["GET ", "POST ", "/", "/upload", " HTTP/1.1", "\r\n", "\r\n\r\n", "Host: a", ":", " ",
                         "Content-Length: ", "7", "\u{0}", "\u{16}", "\n", "\t", "é", "Transfer-Encoding: x"]
        for _ in 0..<20_000 {
            var parser = HTTPRequestParser(limits: limits)
            var input = Data()
            for _ in 0..<Int.random(in: 1...12, using: &generator) {
                if Bool.random(using: &generator) {
                    input += Data(fragments.randomElement(using: &generator)!.utf8)
                } else {
                    input += Data((0..<Int.random(in: 1...8, using: &generator)).map { _ in UInt8.random(in: 0...255, using: &generator) })
                }
            }
            // Fed in random pieces; must return or throw, never trap.
            var offset = 0
            while offset < input.count {
                let size = Int.random(in: 1...max(1, input.count - offset), using: &generator)
                let piece = input.subdata(in: offset..<offset + size)
                offset += size
                guard (try? parser.feed(piece)) != nil else { break }
            }
        }
    }

    func testResponseSerialization() {
        let response = HTTPResponse(status: 404, headers: [("Content-Type", "text/plain")], body: Data("no".utf8))
        XCTAssertEqual(String(decoding: response.serialized(), as: UTF8.self),
                       "HTTP/1.1 404 Not Found\r\nContent-Type: text/plain\r\nContent-Length: 2\r\nConnection: close\r\n\r\nno")
    }
}

/// The server over real TCP connections on 127.0.0.1.
@MainActor
final class HTTPServerTests: XCTestCase {
    private var session: ImportSession!
    private var port: UInt16 = 0
    private var host: String { "127.0.0.1:\(port)" }

    override func tearDown() async throws {
        session?.stop()
        session = nil
    }

    private var ipv6 = false

    private func start(timeout: Duration = .seconds(20), maximumConnections: Int = 8, ipv6: Bool = false) async throws {
        self.ipv6 = ipv6
        (session, port) = try await startedSession(timeout: timeout, maximumConnections: maximumConnections, ipv6: ipv6)
    }

    private func exchange(_ request: Data, timeout: TimeInterval = 5) async -> (response: RawResponse?, end: RawSocket.End?) {
        let result = await RawSocket.exchange(port: port, request, timeout: timeout, ipv6: ipv6)
        return (result.flatMap { RawResponse($0.data) }, result?.end)
    }

    private func response(_ request: Data, _ label: String = "",
                          file: StaticString = #filePath, line: UInt = #line) async throws -> RawResponse {
        let response = await exchange(request).response
        return try XCTUnwrap(response, label, file: file, line: line)
    }

    func testPageAndHeaders() async throws {
        try await start()
        let (response, end) = await exchange(rawRequest(host: host))
        let page = try XCTUnwrap(response)
        XCTAssertEqual(end, .closed)
        XCTAssertEqual(page.status, 200)
        XCTAssertEqual(page.headers["content-type"], "text/html; charset=utf-8")
        XCTAssertEqual(page.headers["cache-control"], "no-store")
        XCTAssertEqual(page.headers["x-content-type-options"], "nosniff")
        XCTAssertEqual(page.headers["referrer-policy"], "no-referrer")
        XCTAssertEqual(page.headers["connection"], "close")
        XCTAssertEqual(page.headers["content-length"], String(page.body.count))
        let policy = try XCTUnwrap(page.headers["content-security-policy"])
        XCTAssertTrue(policy.contains("default-src 'none'"), policy)
        XCTAssertTrue(policy.contains("connect-src 'self'"), policy)
        XCTAssertFalse(policy.contains("unsafe"), policy)
        let html = String(decoding: page.body, as: UTF8.self)
        XCTAssertTrue(html.contains("<h1>Example App on &quot;Living Room&quot;</h1>"), html)
        XCTAssertFalse(html.contains("{{"))
        // The hashes in the policy match the two inline scripts of the page as served.
        let hashes = ImportSite.inlineScriptHashes(html)
        XCTAssertEqual(hashes.count, 2)
        XCTAssertTrue(policy.contains("script-src 'self' " + hashes.map { "'sha256-\($0)'" }.joined(separator: " ") + ";"), policy)
    }

    func testAssetsAndContentTypes() async throws {
        try await start()
        for (path, type) in [("/assets/page.js", "text/javascript; charset=utf-8"),
                             ("/assets/hpke.js", "text/javascript; charset=utf-8"),
                             ("/assets/page.css", "text/css; charset=utf-8"),
                             ("/assets/noble/curves/ed25519.js", "text/javascript; charset=utf-8"),
                             ("/assets/noble/curves/abstract/montgomery.js", "text/javascript; charset=utf-8"),
                             ("/assets/noble/hashes/hkdf.js", "text/javascript; charset=utf-8"),
                             ("/assets/noble/ciphers/chacha.js", "text/javascript; charset=utf-8")] {
            let response = try await response(rawRequest("GET", path, host: host), path)
            XCTAssertEqual(response.status, 200, path)
            XCTAssertEqual(response.headers["content-type"], type, path)
            XCTAssertFalse(response.body.isEmpty, path)
        }
    }

    func testAllowList() async throws {
        try await start()
        // Licence files exist in the bundle but are not served; no path trick reaches a file.
        for path in ["/assets/noble/curves/LICENSE", "/assets/../Page/index.html", "/assets/noble/../page.js",
                     "/assets/%2e%2e/page.js", "/assets//page.js", "/assets/page.js/", "/index.html",
                     "/Page/index.html", "/assets/noble/curves/ed25519.js%00", "/assets/", "/assets/noble/",
                     "/assets/noble/curves", "/favicon.ico", "/upload/", "//upload", "/assets/PAGE.JS",
                     "/assets/noble/WebLibraries.swift", "/assets/noble/curves/./ed25519.js"] {
            let response = try await response(rawRequest("GET", path, host: host), path)
            XCTAssertEqual(response.status, 404, path)
        }
    }

    func testMethods() async throws {
        try await start()
        for (method, path, status) in [("POST", "/", 405), ("PUT", "/assets/page.js", 405), ("HEAD", "/", 405),
                                       ("DELETE", "/upload", 405), ("GET", "/upload", 405), ("OPTIONS", "/upload", 405),
                                       ("POST", "/elsewhere", 404)] {
            let response = try await response(rawRequest(method, path, host: host,
                                                         body: method == "PUT" ? Data("x".utf8) : Data()),
                                              "\(method) \(path)")
            XCTAssertEqual(response.status, status, "\(method) \(path)")
        }
        let upload = try await response(rawRequest("POST", "/upload", host: host,
                                                   headers: ["Content-Type: text/plain"], body: Data("x".utf8)))
        XCTAssertEqual(upload.status, 415)
    }

    func testHostCheck() async throws {
        try await start()
        for good in ["127.0.0.1:\(port)", "localhost:\(port)", "LOCALHOST:\(port)", "[::1]:\(port)"] {
            let response = try await response(rawRequest(host: good), good)
            XCTAssertEqual(response.status, 200, good)
        }
        for bad in ["127.0.0.1", "127.0.0.1:\(port &+ 1)", "evil.example.net:\(port)", "192.0.2.1:\(port)", ""] {
            let response = try await response(rawRequest(host: bad), bad)
            XCTAssertEqual(response.status, 421, bad)
        }
        let noHost = try await response(Data("GET / HTTP/1.1\r\n\r\n".utf8))
        XCTAssertEqual(noHost.status, 421)
    }

    /// The page and an asset over the IPv6 loopback, with the address in brackets.
    func testPageAndAssetOverIPv6() async throws {
        try await start(ipv6: true)
        XCTAssertEqual(session.invitation?.address, "http://[::1]:\(port)")
        let host = "[::1]:\(port)"
        let page = try await response(rawRequest(host: host))
        XCTAssertEqual(page.status, 200)
        XCTAssertEqual(page.headers["content-type"], "text/html; charset=utf-8")
        XCTAssertTrue(String(decoding: page.body, as: UTF8.self).contains("data-key=\""))
        let asset = try await response(rawRequest("GET", "/assets/page.js", host: host))
        XCTAssertEqual(asset.status, 200)
        XCTAssertEqual(asset.headers["content-type"], "text/javascript; charset=utf-8")
        XCTAssertFalse(asset.body.isEmpty)
        // The same address written out in full is the same host; anything else is not.
        for good in ["[0:0:0:0:0:0:0:1]:\(port)", "[0000::0001]:\(port)", "localhost:\(port)"] {
            let response = try await response(rawRequest(host: good), good)
            XCTAssertEqual(response.status, 200, good)
        }
        for bad in ["[::2]:\(port)", "[::1]:\(port &+ 1)", "[::1]", "[::1%lo0]:\(port)", "::1:\(port)",
                    "[::1]:\(port)x", "[[::1]]:\(port)"] {
            let response = try await response(rawRequest(host: bad), bad)
            XCTAssertEqual(response.status, 421, bad)
        }
    }

    func testTLSIsClosedAtOnce() async throws {
        try await start()
        let started = ContinuousClock.now
        let result = await RawSocket.exchange(port: port, Data([0x16, 0x03, 0x01, 0x02, 0x00, 0x01, 0x00, 0x01, 0xFC]))
        XCTAssertEqual(result?.end, .closed)
        XCTAssertEqual(result?.data.isEmpty, true)
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(2))
    }

    func testMalformedGetsAnErrorAndCloses() async throws {
        try await start()
        let cases: [(Data, Int?)] = [
            (Data("GET / HTTP/1.1\nHost: x\n\n".utf8), 400),
            (Data("POST /upload HTTP/1.1\r\nHost: \(host)\r\nTransfer-Encoding: chunked\r\n\r\n".utf8), 501),
            (Data("POST /upload HTTP/1.1\r\nHost: \(host)\r\n\r\n".utf8), 411),
            (Data("POST /upload HTTP/1.1\r\nHost: \(host)\r\nContent-Length: 999999999\r\n\r\n".utf8), 413),
            (Data("GET / HTTP/1.1\r\nA: \(String(repeating: "x", count: 9000))\r\n\r\n".utf8), 431),
            (Data([0x00, 0x01, 0x02]), 400),
            (Data("\r\n\r\n".utf8), 400),
            (Data("GET / HTTP/1.1\r\nHost: x\u{0}".utf8), 400),
        ]
        for (request, status) in cases {
            let result = await RawSocket.exchange(port: port, request)
            XCTAssertEqual(result?.end, .closed)
            let response = result.flatMap { RawResponse($0.data) }
            XCTAssertEqual(response?.status, status)
            XCTAssertEqual(response?.headers["x-content-type-options"], "nosniff")
            XCTAssertEqual(response?.headers["connection"], "close")
        }
    }

    func testTimeoutClosesSlowConnection() async throws {
        try await start(timeout: .milliseconds(300))
        let started = ContinuousClock.now
        let result = await Task.detached { [port] () -> (Data, RawSocket.End)? in
            guard let socket = RawSocket(port: port, timeout: 5) else { return nil }
            socket.send(Data("GET / HTTP/1.1\r\nHost: 127.0.0.1".utf8))
            return socket.receiveAll()
        }.value
        XCTAssertEqual(result?.1, .closed)
        XCTAssertEqual(result?.0.isEmpty, true)
        let elapsed = ContinuousClock.now - started
        XCTAssertGreaterThanOrEqual(elapsed, .milliseconds(250))
        XCTAssertLessThan(elapsed, .seconds(4))
        // A body that never completes is cut off too.
        let partial = await RawSocket.exchange(port: port, rawRequest("POST", "/upload", host: host,
                                                                      headers: ["Content-Type: application/octet-stream"]).dropLast(4)
                                               + Data("Content-Length: 10\r\n\r\nabc".utf8))
        XCTAssertEqual(partial?.end, .closed)
    }

    func testConnectionCap() async throws {
        try await start(maximumConnections: 3)
        let port = port
        let host = host
        let outcome = await Task.detached { () -> (held: Int, extra: RawSocket.End?, extraData: Int, after: Int?) in
            var held: [RawSocket] = []
            for _ in 0..<3 {
                guard let socket = RawSocket(port: port, timeout: 1) else { continue }
                socket.send(Data("GET".utf8))
                held.append(socket)
            }
            // Let the server accept the three before the fourth arrives.
            usleep(300_000)
            let extra = RawSocket(port: port, timeout: 2)
            let extraResult = extra?.receiveAll()
            held.removeAll()
            usleep(300_000)
            let after = RawSocket(port: port, timeout: 5)
            after?.send(rawRequest(host: host))
            let afterResult = after.flatMap { RawResponse($0.receiveAll().data) }
            return (3, extraResult?.end, extraResult?.data.count ?? -1, afterResult?.status)
        }.value
        XCTAssertEqual(outcome.extra, .closed)
        XCTAssertEqual(outcome.extraData, 0)
        XCTAssertEqual(outcome.after, 200)
    }

    func testRandomInputOverTCP() async throws {
        try await start(timeout: .milliseconds(500))
        var generator = SeededGenerator(seed: 99)
        var inputs: [Data] = []
        for _ in 0..<60 {
            var data = Data((0..<Int.random(in: 1...300, using: &generator)).map { _ in UInt8.random(in: 0...255, using: &generator) })
            if Bool.random(using: &generator) { data = Data("GET / HTTP/1.1\r\n".utf8) + data }
            inputs.append(data)
        }
        let port = port
        let ends = await withTaskGroup(of: RawSocket.End?.self) { group in
            for input in inputs {
                group.addTask { await RawSocket.exchange(port: port, input, timeout: 3)?.end }
            }
            var ends: [RawSocket.End?] = []
            for await end in group { ends.append(end) }
            return ends
        }
        // Every connection is closed by the server (some are refused by the cap), none hangs.
        XCTAssertTrue(ends.allSatisfy { $0 == .closed || $0 == nil }, "\(ends)")
        let page = try await response(rawRequest(host: host))
        XCTAssertEqual(page.status, 200)
    }

    func testStopClosesListener() async throws {
        try await start()
        session.stop()
        XCTAssertEqual(session.state, .stopped)
        let socket = await Task.detached { [port] in RawSocket(port: port, timeout: 1) != nil }.value
        XCTAssertFalse(socket)
    }
}

/// The Host check on its own, with documentation addresses.
final class AllowedHostsTests: XCTestCase {
    private let hosts = ImportSite.AllowedHosts(port: 8080, addresses: [.of("2001:db8:85a3:8d3:1319:8a2e:370:7348"),
                                                                        .of("fd00:db8::23"), .of("192.0.2.23")])

    func testIPv6ByValue() {
        for good in ["[2001:db8:85a3:8d3:1319:8a2e:370:7348]:8080", "[2001:DB8:85A3:8D3:1319:8A2E:370:7348]:8080",
                     "[2001:0db8:85a3:08d3:1319:8a2e:0370:7348]:8080", "[fd00:db8::23]:8080",
                     "[fd00:db8:0:0:0:0:0:23]:8080", "[FD00:0DB8::0023]:8080"] {
            XCTAssertTrue(hosts.allows(good), good)
        }
        for bad in [
            // A different address, a wrong or missing port.
            "[2001:db8:85a3:8d3:1319:8a2e:370:7349]:8080", "[fd00:db8::24]:8080", "[fd00:db8::23]:8081",
            "[fd00:db8::23]:08080", "[fd00:db8::23]", "[fd00:db8::23]:", "[fd00:db8::23]8080",
            // A zone identifier, raw or percent-encoded.
            "[fd00:db8::23%en0]:8080", "[fd00:db8::23%25en0]:8080", "[fe80::1%en0]:8080",
            // Without brackets, or with brackets that do not close or hold something else.
            "fd00:db8::23:8080", "fd00:db8::23", "[fd00:db8::23:8080", "[192.0.2.23]:8080", "[]:8080",
            "[::ffff:192.0.2.23]:8080", "[fd00:db8::23]:8080]", "",
        ] {
            XCTAssertFalse(hosts.allows(bad), bad)
        }
    }

    func testIPv4AndNamesAsText() {
        var hosts = hosts
        hosts.names = ["localhost"]
        for good in ["192.0.2.23:8080", "localhost:8080", "LocalHost:8080"] {
            XCTAssertTrue(hosts.allows(good), good)
        }
        for bad in ["192.0.2.23", "192.0.2.23:8081", "192.0.2.24:8080", "192.0.2.023:8080", "localhost",
                    "evil.example.net:8080", "192.0.2.23:18080"] {
            XCTAssertFalse(hosts.allows(bad), bad)
        }
        XCTAssertFalse(ImportSite.AllowedHosts.none.allows("192.0.2.23:0"))
        XCTAssertFalse(ImportSite.AllowedHosts.none.allows("[::1]:0"))
    }
}

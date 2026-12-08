import Foundation
import XCTest

@testable import AppCore

/// Synthetic profiles. The core's reading accepts placeholder text in the certificate and
/// key blocks; nothing here is a real key.
private enum DownloadProfiles {
    static func make(_ extra: [String] = []) -> String {
        (["client", "dev tun", "proto udp", "remote vpn.example.net 1194", "nobind",
          "peer-fingerprint 00:11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF:"
            + "00:11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF"]
         + extra + ["<cert>", "placeholder", "</cert>", "<key>", "placeholder", "</key>"])
            .joined(separator: "\n") + "\n"
    }

    static let good = make()

    /// The good profile with comment lines added up to exactly `size` bytes.
    static func padded(to size: Int) -> String {
        var text = good
        let line = "#" + String(repeating: "x", count: 98) + "\n"
        while text.utf8.count + line.utf8.count <= size { text += line }
        text += "#" + String(repeating: "x", count: size - text.utf8.count - 2) + "\n"
        return text
    }
}

/// What the stand-in answers to one request.
enum StubAnswer: Sendable {
    /// A status with headers and a body sent in `chunks`.
    case response(status: Int, headers: [String: String], chunks: [Data])
    /// A redirect to `location`, with extra headers on the redirect response.
    case redirect(to: String, status: Int, headers: [String: String])
    /// A transfer error.
    case error(URLError.Code)
    /// No answer at all until the request is cancelled.
    case silence

    static func ok(_ text: String, headers: [String: String] = [:]) -> StubAnswer {
        .response(status: 200, headers: headers, chunks: [Data(text.utf8)])
    }

    static func redirect(to location: String, headers: [String: String] = [:]) -> StubAnswer {
        .redirect(to: location, status: 302, headers: headers)
    }
}

/// A URLProtocol that answers every request from a table set by the test and records the
/// requests it started. Tests in this class run one after another, so one table is enough.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var answers: [String: StubAnswer] = [:]
    nonisolated(unsafe) private static var started: [URLRequest] = []
    nonisolated(unsafe) private static var stopped = 0

    static func reset(_ table: [String: StubAnswer]) {
        lock.lock(); defer { lock.unlock() }
        answers = table
        started = []
        stopped = 0
    }

    static var requests: [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return started
    }

    static var stopCount: Int {
        lock.lock(); defer { lock.unlock() }
        return stopped
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.started.append(request)
        let answer = request.url.flatMap { Self.answers[$0.absoluteString] }
        Self.lock.unlock()
        guard let client, let url = request.url else { return }
        switch answer {
        case .none:
            client.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
        case .error(let code):
            client.urlProtocol(self, didFailWithError: URLError(code))
        case .silence:
            break
        case .redirect(let location, let status, let headers):
            let target = URL(string: location)!
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                           headerFields: headers.merging(["Location": location]) { a, _ in a })!
            client.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
        case .response(let status, let headers, let chunks):
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for chunk in chunks { client.urlProtocol(self, didLoad: chunk) }
            client.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {
        Self.lock.lock()
        Self.stopped += 1
        Self.lock.unlock()
    }
}

final class ProfileAddressTests: XCTestCase {
    private func url(_ typed: String) -> String? {
        try? ProfileAddress.url(from: typed).get().absoluteString
    }

    private func failure(_ typed: String) -> ProfileDownloadFailure? {
        if case .failure(let failure) = ProfileAddress.url(from: typed) { return failure }
        return nil
    }

    func testHTTPSIsTakenAsItIs() {
        XCTAssertEqual(url("https://example.com/home.ovpn"), "https://example.com/home.ovpn")
        XCTAssertEqual(url("HTTPS://example.com/home.ovpn"), "https://example.com/home.ovpn")
        XCTAssertEqual(url("HtTpS://example.com"), "https://example.com")
    }

    func testWithoutSchemeHTTPSIsPutInFront() {
        XCTAssertEqual(url("example.com/home.ovpn"), "https://example.com/home.ovpn")
        XCTAssertEqual(url("example.com:8443/get?token=abc"), "https://example.com:8443/get?token=abc")
        XCTAssertEqual(url("example.com"), "https://example.com")
        XCTAssertEqual(url("localhost:8443"), "https://localhost:8443")
        XCTAssertEqual(url("[2001:db8::1]:8443/home.ovpn"), "https://[2001:db8::1]:8443/home.ovpn")
    }

    func testWhiteSpaceAround() {
        XCTAssertEqual(url("  example.com/home.ovpn \n"), "https://example.com/home.ovpn")
        XCTAssertEqual(url("\thttps://example.com/a\t"), "https://example.com/a")
    }

    func testPortPathAndQueryAreKeptExactly() {
        XCTAssertEqual(url("https://example.com:8443/Profiles/Home.OVPN?Token=AbC&x=1"),
                       "https://example.com:8443/Profiles/Home.OVPN?Token=AbC&x=1")
        XCTAssertEqual(url("example.net/a%20b/Home.ovpn?q=%2F"), "https://example.net/a%20b/Home.ovpn?q=%2F")
    }

    func testFragmentIsDropped() {
        XCTAssertEqual(url("https://example.com/home.ovpn#part"), "https://example.com/home.ovpn")
        XCTAssertEqual(url("example.com/get?token=abc#x"), "https://example.com/get?token=abc")
    }

    func testNotAnAddress() {
        for typed in ["", "   ", "\n", "example.com/my home.ovpn", "example .com", "https://exa\tmple.com",
                      "https://", "https:///home.ovpn", "https:example.com", "https://:8443/x",
                      "https://example.com:0/x", "https://example.com:99999/x", "https://example.com:abc/x"] {
            XCTAssertEqual(failure(typed), .notAnAddress, "\(typed.debugDescription)")
        }
    }

    func testCredentialsAreRefused() {
        for typed in ["user:pw@example.com/home.ovpn", "https://user:pw@example.com/home.ovpn",
                      "https://user@example.com/home.ovpn", "user@example.com", "https://@example.com/x",
                      "https://:pw@example.com/x"] {
            XCTAssertEqual(failure(typed), .notAnAddress, typed)
        }
    }

    func testOtherSchemesAreNotHTTPS() {
        for typed in ["http://example.com/home.ovpn", "HTTP://example.com", "ftp://example.com/home.ovpn",
                      "file:///etc/hosts", "mailto:someone", "data:text/plain,client", "javascript:void(0)"] {
            XCTAssertEqual(failure(typed), .notHTTPS, typed)
        }
    }
}

final class ProfileDownloadTests: XCTestCase {
    private let userAgent = "TestApp/1.2 (3)"

    override func tearDown() {
        StubProtocol.reset([:])
        super.tearDown()
    }

    private func download(_ typed: String, _ table: [String: StubAnswer]) async -> Result<ProfileCandidate, ProfileDownloadFailure> {
        StubProtocol.reset(table)
        let downloader = ProfileDownloader(userAgent: userAgent, protocolClasses: [StubProtocol.self])
        return await downloader.download(from: typed)
    }

    private func failure(_ result: Result<ProfileCandidate, ProfileDownloadFailure>,
                         file: StaticString = #filePath, line: UInt = #line) -> ProfileDownloadFailure? {
        switch result {
        case .success(let candidate):
            XCTFail("downloaded: \(candidate.name)", file: file, line: line)
            return nil
        case .failure(let failure):
            return failure
        }
    }

    private var requestedURLs: [String] { StubProtocol.requests.compactMap { $0.url?.absoluteString } }

    // MARK: Success

    func testProfileComesBackAsCandidate() async throws {
        let candidate = try await download("example.com/files/home.ovpn",
                                           ["https://example.com/files/home.ovpn": .ok(DownloadProfiles.good)]).get()
        XCTAssertEqual(candidate.name, "home")
        XCTAssertEqual(candidate.serverHost, "vpn.example.net")
        XCTAssertEqual(candidate.text, DownloadProfiles.good)
        XCTAssertNil(candidate.credentials)
    }

    func testContentTypeIsNotLookedAt() async throws {
        let candidate = try await download("https://example.com/home.ovpn", [
            "https://example.com/home.ovpn": .ok(DownloadProfiles.good, headers: ["Content-Type": "image/png"]),
        ]).get()
        XCTAssertEqual(candidate.name, "home")
    }

    func testNameComesFromRedirectTarget() async throws {
        let candidate = try await download("https://example.com/get?token=abc", [
            "https://example.com/get?token=abc": .redirect(to: "https://example.net/files/office.ovpn"),
            "https://example.net/files/office.ovpn": .ok(DownloadProfiles.good),
        ]).get()
        XCTAssertEqual(candidate.name, "office")
        XCTAssertEqual(requestedURLs, ["https://example.com/get?token=abc", "https://example.net/files/office.ovpn"])
    }

    func testAddressWithoutFileNameUsesTheProfile() async throws {
        let candidate = try await download("example.com", ["https://example.com": .ok(DownloadProfiles.good)]).get()
        // No file name: the existing naming rule falls back to the server.
        XCTAssertEqual(candidate.name, "vpn.example.net")
    }

    // MARK: Redirects

    private func chain(_ count: Int) -> [String: StubAnswer] {
        var table: [String: StubAnswer] = [:]
        for index in 0..<count {
            table["https://example.com/r\(index)"] = .redirect(to: "https://example.com/r\(index + 1)")
        }
        table["https://example.com/r\(count)"] = .ok(DownloadProfiles.good)
        return table
    }

    func testFiveRedirectsAreFollowed() async throws {
        let candidate = try await download("https://example.com/r0", chain(5)).get()
        XCTAssertEqual(candidate.name, "r5")
        XCTAssertEqual(requestedURLs.count, 6)
    }

    func testSixthRedirectFails() async {
        let result = await download("https://example.com/r0", chain(6))
        XCTAssertEqual(failure(result), .noProfile)
        XCTAssertFalse(requestedURLs.contains("https://example.com/r6"))
    }

    func testRedirectToHTTPFails() async {
        let result = await download("https://example.com/home.ovpn", [
            "https://example.com/home.ovpn": .redirect(to: "http://example.com/home.ovpn"),
            "http://example.com/home.ovpn": .ok(DownloadProfiles.good),
        ])
        XCTAssertEqual(failure(result), .notHTTPS)
        XCTAssertEqual(requestedURLs, ["https://example.com/home.ovpn"])
    }

    // MARK: Size

    func testAnnouncedLengthOverLimit() async {
        let result = await download("https://example.com/home.ovpn", [
            "https://example.com/home.ovpn": .ok(DownloadProfiles.good,
                                                 headers: ["Content-Length": "\(ProfileCheck.maximumSize + 1)"]),
        ])
        XCTAssertEqual(failure(result), .tooLarge(limit: ProfileCheck.maximumSize))
    }

    func testGrowingBodyOverLimit() async {
        let chunk = Data(repeating: UInt8(ascii: "#"), count: 100 * 1024)
        let result = await download("https://example.com/home.ovpn", [
            "https://example.com/home.ovpn": .response(status: 200, headers: [:], chunks: [chunk, chunk, chunk, chunk]),
        ])
        XCTAssertEqual(failure(result), .tooLarge(limit: ProfileCheck.maximumSize))
    }

    func testBodyOfExactlyTheLimit() async {
        let text = DownloadProfiles.padded(to: ProfileCheck.maximumSize)
        XCTAssertEqual(text.utf8.count, ProfileCheck.maximumSize)
        let half = text.utf8.count / 2
        let data = Data(text.utf8)
        let result = await download("https://example.com/big.ovpn", [
            "https://example.com/big.ovpn": .response(status: 200, headers: ["Content-Length": "\(data.count)"],
                                                      chunks: [data.prefix(half), data.dropFirst(half)]),
        ])
        // The whole body reaches the check. The core's reading has a size limit of its own
        // and may refuse a profile this large as unreadable; neither the download nor the
        // app's check refuses it for its size.
        switch result {
        case .success(let candidate):
            XCTAssertEqual(candidate.text.utf8.count, ProfileCheck.maximumSize)
        case .failure(.refused(.unreadable)):
            break
        case .failure(let failure):
            XCTFail("refused for its size: \(failure)")
        }
    }

    // MARK: Status and errors

    func testErrorStatus() async {
        for status in [404, 401, 500] {
            let result = await download("https://example.com/home.ovpn", [
                "https://example.com/home.ovpn": .response(status: status, headers: [:],
                                                           chunks: [Data(DownloadProfiles.good.utf8)]),
            ])
            XCTAssertEqual(failure(result), .status(status))
        }
    }

    func testTransferErrors() async {
        let cases: [(URLError.Code, ProfileDownloadFailure)] = [
            (.notConnectedToInternet, .noConnection),
            (.cannotFindHost, .noAnswer),
            (.timedOut, .noAnswer),
            (.cannotConnectToHost, .noAnswer),
            (.networkConnectionLost, .noAnswer),
            (.secureConnectionFailed, .serverNotVerified),
            (.serverCertificateUntrusted, .serverNotVerified),
            (.serverCertificateHasBadDate, .serverNotVerified),
            (.serverCertificateHasUnknownRoot, .serverNotVerified),
            (.serverCertificateNotYetValid, .serverNotVerified),
            (.clientCertificateRejected, .serverNotVerified),
            (.clientCertificateRequired, .serverNotVerified),
        ]
        for (code, expected) in cases {
            let result = await download("https://example.com/home.ovpn", ["https://example.com/home.ovpn": .error(code)])
            XCTAssertEqual(failure(result), expected, "\(code)")
            XCTAssertEqual(ProfileDownloader.failure(for: URLError(code)), expected, "\(code)")
        }
        XCTAssertEqual(ProfileDownloader.failure(for: URLError(.dnsLookupFailed)), .noAnswer)
        XCTAssertEqual(ProfileDownloader.failure(for: URLError(.httpTooManyRedirects)), .noProfile)
    }

    func testAddressFailuresNeedNoRequest() async {
        let http = await download("http://example.com/home.ovpn", [:])
        XCTAssertEqual(failure(http), .notHTTPS)
        let credentials = await download("user:pw@example.com", [:])
        XCTAssertEqual(failure(credentials), .notAnAddress)
        XCTAssertTrue(requestedURLs.isEmpty)
    }

    // MARK: The request

    func testRequestCarriesOnlyOurUserAgentAndNoCookie() async throws {
        let table: [String: StubAnswer] = [
            "https://example.com/start": .redirect(to: "https://example.com/home.ovpn",
                                                   headers: ["Set-Cookie": "session=abc; Path=/; Secure"]),
            "https://example.com/home.ovpn": .ok(DownloadProfiles.good, headers: ["Set-Cookie": "other=def; Path=/"]),
        ]
        _ = try await download("https://example.com/start", table).get()
        let first = StubProtocol.requests
        // A second download in the same way must not send what the first one was told.
        _ = try await download("https://example.com/start", table).get()
        let requests = first + StubProtocol.requests
        XCTAssertEqual(requests.count, 4)
        for request in requests {
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), userAgent)
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept-Language"), "*")
        }
    }

    // MARK: Refused profiles

    func testProfileReferringToFilesIsRefused() async {
        let text = DownloadProfiles.make(["ca ca.crt", "tls-auth ta.key 1"])
        let result = await download("https://example.com/home.ovpn", ["https://example.com/home.ovpn": .ok(text)])
        XCTAssertEqual(failure(result), .refused(.refersToFiles(["ca.crt", "ta.key"])))
    }

    func testHTMLPageIsRefused() async {
        let page = "<!DOCTYPE html>\n<html><head><title>Sign in</title></head><body><p>Hello</p></body></html>\n"
        let result = await download("https://example.com/home.ovpn", [
            "https://example.com/home.ovpn": .ok(page, headers: ["Content-Type": "text/html"]),
        ])
        guard case .refused(let refusal)? = failure(result) else { return XCTFail("not refused") }
        if case .unreadable = refusal {} else { XCTFail("refusal: \(refusal)") }
    }

    func testEmptyBodyIsRefused() async {
        let result = await download("https://example.com/home.ovpn", [
            "https://example.com/home.ovpn": .response(status: 200, headers: [:], chunks: []),
        ])
        XCTAssertEqual(failure(result), .refused(.empty))
    }

    // MARK: Cancellation

    func testCancellationEndsTheDownload() async {
        StubProtocol.reset(["https://example.com/home.ovpn": .silence])
        let downloader = ProfileDownloader(userAgent: userAgent, protocolClasses: [StubProtocol.self])
        let task = Task { await downloader.download(from: "https://example.com/home.ovpn") }
        let deadline = ContinuousClock.now + .seconds(5)
        while StubProtocol.requests.isEmpty, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertEqual(StubProtocol.requests.count, 1)
        task.cancel()
        let result = await task.value
        XCTAssertEqual(failure(result), .cancelled)
        while StubProtocol.stopCount == 0, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertEqual(StubProtocol.stopCount, 1)
    }

    func testCancelledBeforeStart() async {
        StubProtocol.reset(["https://example.com/home.ovpn": .silence])
        let downloader = ProfileDownloader(userAgent: userAgent, protocolClasses: [StubProtocol.self])
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await downloader.download(from: "https://example.com/home.ovpn")
        }
        let result = await task.value
        XCTAssertEqual(failure(result), .cancelled)
    }

    // MARK: Opt-in

    /// Downloads from a real address. Prints nothing of the file.
    func testDownloadsFromRealAddress() async throws {
        guard let address = ProcessInfo.processInfo.environment["CORE_TEST_DOWNLOAD_ADDRESS"], !address.isEmpty else {
            throw XCTSkip("set CORE_TEST_DOWNLOAD_ADDRESS to an address of a profile to run this test")
        }
        let result = await ProfileDownloader(userAgent: userAgent).download(from: address)
        switch result {
        case .success: break
        case .failure(let failure): XCTFail("no candidate: \(failure.kind)")
        }
    }
}

private extension ProfileDownloadFailure {
    /// The case without its values, so that a failure prints no part of a refused file.
    var kind: String {
        switch self {
        case .refused(let refusal):
            switch refusal {
            case .notText: "refused: not text"
            case .empty: "refused: empty"
            case .tooLarge: "refused: too large"
            case .refersToFiles: "refused: refers to files"
            case .needsExternalCertificate: "refused: needs external certificate"
            case .unreadable: "refused: unreadable"
            case .unusableDirectives: "refused: unusable directives"
            case .certificateExpired: "refused: certificate expired"
            }
        default: "\(self)"
        }
    }
}

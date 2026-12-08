// The second way to add a profile: the user types a web address and the app downloads the
// profile from it over HTTPS. `ProfileAddress` turns the typed text into the address to
// fetch; `ProfileDownloader` fetches it and hands the bytes to `ProfileCheck`, the same
// check an upload goes through.
//
// The download keeps nothing: an ephemeral session without cookies, cache or credential
// storage, and nothing of the address is stored. The rules that make it HTTPS only (every
// redirect target too, at most five redirects), the size limit and the timeouts are
// enforced here, in the session's delegate, and do not depend on App Transport Security.

import Foundation

/// Why a typed address gave no profile. Each case is one sentence on the screen.
public enum ProfileDownloadFailure: Error, Equatable, Sendable {
    /// The text is empty, has white space inside, has a user name or password in it, has no
    /// host or cannot be read as a web address.
    case notAnAddress
    /// The address, or the target of a redirect, uses `http://` or another scheme than HTTPS.
    case notHTTPS
    /// The device has no network connection.
    case noConnection
    /// No answer from the server: unknown host, cannot connect, timeout, connection lost.
    case noAnswer
    /// The server could not be verified: any TLS or certificate failure.
    case serverNotVerified
    /// The server answered with a status outside 200...299.
    case status(Int)
    /// The answer is larger than `limit` bytes.
    case tooLarge(limit: Int)
    /// More redirects than allowed: there is no profile at this address.
    case noProfile
    /// The downloaded file did not pass the profile check.
    case refused(ProfileRefusal)
    /// The task that waited for the download was cancelled. Nothing to show.
    case cancelled
}

/// The rules for an address the user types.
public enum ProfileAddress {
    /// The address to download from, or why `typed` is none. Leading and trailing white
    /// space is dropped; without a scheme, `https://` is put in front; any scheme but HTTPS
    /// is refused. Port, path and query are kept as typed; a fragment is dropped.
    public static func url(from typed: String) -> Result<URL, ProfileDownloadFailure> {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty,
              !text.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) })
        else { return .failure(.notAnAddress) }

        let candidate: String
        if let scheme = leadingScheme(of: text) {
            let rest = text.dropFirst(scheme.count + 1)
            if rest.hasPrefix("//") {
                guard scheme.lowercased() == "https" else { return .failure(.notHTTPS) }
                candidate = text
            } else if scheme.lowercased() == "https" || authority(of: rest).contains("@") {
                // "https:example.com" lacks its slashes; "user:pw@host" is a host with
                // credentials, not a scheme.
                return .failure(.notAnAddress)
            } else if isPort(authority(of: rest)) {
                // "example.com:8443/get" is a host and a port.
                candidate = "https://" + text
            } else {
                // "mailto:", "data:" and the like.
                return .failure(.notHTTPS)
            }
        } else {
            candidate = "https://" + text
        }

        // The part between "//" and the path: credentials in it are refused.
        guard !authority(of: candidate.dropFirst("https://".count)).contains("@"),
              var components = URLComponents(string: candidate),
              components.scheme?.lowercased() == "https",
              components.percentEncodedUser == nil, components.percentEncodedPassword == nil,
              let host = components.host, !host.isEmpty
        else { return .failure(.notAnAddress) }
        if let port = components.port, !(1...65535).contains(port) { return .failure(.notAnAddress) }
        components.scheme = "https"
        components.percentEncodedFragment = nil
        guard let url = components.url else { return .failure(.notAnAddress) }
        return .success(url)
    }

    /// The scheme at the start of `text` (letters, then letters, digits, "+", "-" or ".",
    /// then ":"), without the colon; nil when there is none.
    private static func leadingScheme(of text: String) -> Substring? {
        guard let colon = text.firstIndex(of: ":") else { return nil }
        let scheme = text[..<colon]
        guard let first = scheme.unicodeScalars.first, first.isASCII, first.properties.isAlphabetic else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789+-.")
        guard scheme.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        return scheme
    }

    /// The part of `rest` before the first "/", "?" or "#".
    private static func authority(of rest: Substring) -> Substring {
        rest.prefix { !"/?#".contains($0) }
    }

    /// Whether `text` is the digits of a port, up to the path, query or fragment.
    private static func isPort(_ text: Substring) -> Bool {
        !text.isEmpty && text.allSatisfy { $0.isASCII && $0.isNumber }
    }
}

/// Downloads a profile from a typed address. Each download runs in a session of its own
/// that is discarded when it ends.
public struct ProfileDownloader: Sendable {
    /// The most redirects followed.
    public static let maximumRedirects = 5
    /// Seconds without an answer or without data before the download fails.
    public static let idleTimeout: TimeInterval = 15
    /// Seconds the whole download may take.
    public static let totalTimeout: TimeInterval = 30

    private let userAgent: String
    private let protocolClasses: [URLProtocol.Type]

    /// `userAgent` is the whole `User-Agent` header the server sees, the app's name and
    /// version; it must not be empty.
    public init(userAgent: String) {
        precondition(!userAgent.isEmpty, "the User-Agent must not be empty")
        self.userAgent = userAgent
        self.protocolClasses = []
    }

    #if targetEnvironment(simulator) || os(macOS)
    /// As `init(userAgent:)`, with `protocolClasses` put first in the session's protocols, so
    /// that tests and the simulator's test mode answer requests without a network. Exists
    /// only in simulator and Mac builds, never on a device.
    public init(userAgent: String, protocolClasses: [URLProtocol.Type]) {
        precondition(!userAgent.isEmpty, "the User-Agent must not be empty")
        self.userAgent = userAgent
        self.protocolClasses = protocolClasses
    }
    #endif

    /// Downloads the profile at the address `typed` and checks it. Cancelling the calling
    /// task cancels the transfer and gives `.cancelled`.
    public func download(from typed: String, now: Date = Date()) async -> Result<ProfileCandidate, ProfileDownloadFailure> {
        let url: URL
        switch ProfileAddress.url(from: typed) {
        case .success(let parsed): url = parsed
        case .failure(let failure): return .failure(failure)
        }
        let transfer = Transfer(userAgent: userAgent)
        let session = URLSession(configuration: configuration(), delegate: transfer, delegateQueue: transfer.queue)
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                transfer.start(request(url), in: session, continuation: continuation)
            }
        } onCancel: {
            transfer.cancel()
        }
        switch result {
        case .failure(let failure):
            return .failure(Task.isCancelled ? .cancelled : failure)
        case .success(let (data, finalURL)):
            // `…/home.ovpn` gives the file name "home.ovpn"; an address without a path, none.
            let fileName = finalURL.map(\.lastPathComponent).flatMap { $0.isEmpty || $0 == "/" ? nil : $0 }
            return ProfileCheck.check(data, fileName: fileName, now: now).mapError { .refused($0) }
        }
    }

    private func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = Self.idleTimeout
        configuration.timeoutIntervalForResource = Self.totalTimeout
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCredentialStorage = nil
        configuration.httpAdditionalHeaders = Transfer.headers(userAgent: userAgent)
        if !protocolClasses.isEmpty {
            configuration.protocolClasses = protocolClasses + (configuration.protocolClasses ?? [])
        }
        return configuration
    }

    private func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        Transfer.prepare(&request, userAgent: userAgent)
        return request
    }

    /// Maps a transfer error to the failure the screen shows.
    static func failure(for error: Error) -> ProfileDownloadFailure {
        guard let error = error as? URLError else { return .noAnswer }
        switch error.code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .callIsActive:
            return .noConnection
        case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected,
             .clientCertificateRequired:
            return .serverNotVerified
        case .appTransportSecurityRequiresSecureConnection:
            return .notHTTPS
        case .httpTooManyRedirects, .redirectToNonExistentLocation:
            return .noProfile
        case .cancelled:
            return .cancelled
        default:
            // Unknown host, cannot connect, timed out, connection lost and every other
            // failure of the transfer: the server gave no usable answer.
            return .noAnswer
        }
    }
}

/// One download: the session's delegate, which enforces the rules on redirects, status,
/// size and authentication, and collects the body. Its callbacks run on its own serial
/// queue; `cancel()` may come from any thread, so the state is behind a lock.
private final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    typealias Outcome = Result<(Data, URL?), ProfileDownloadFailure>

    let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        return queue
    }()
    private let userAgent: String
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Outcome, Never>?
    private var task: URLSessionDataTask?
    private var cancelled = false
    /// A failure the delegate decided on; it wins over the error the cancelled task ends with.
    private var failure: ProfileDownloadFailure?
    private var redirects = 0
    private var body = Data()
    private var finalURL: URL?

    init(userAgent: String) {
        self.userAgent = userAgent
    }

    /// The headers every request carries. `Accept-Language` is fixed so that the device's
    /// languages are not sent.
    static func headers(userAgent: String) -> [String: String] {
        ["User-Agent": userAgent, "Accept": "*/*", "Accept-Language": "*"]
    }

    static func prepare(_ request: inout URLRequest, userAgent: String) {
        for (field, value) in headers(userAgent: userAgent) { request.setValue(value, forHTTPHeaderField: field) }
        request.setValue(nil, forHTTPHeaderField: "Cookie")
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.timeoutInterval = ProfileDownloader.idleTimeout
    }

    func start(_ request: URLRequest, in session: URLSession, continuation: CheckedContinuation<Outcome, Never>) {
        let task = session.dataTask(with: request)
        lock.lock()
        self.continuation = continuation
        self.task = task
        let cancelled = self.cancelled
        lock.unlock()
        if cancelled {
            task.cancel()
            session.invalidateAndCancel()
            finish(.failure(.cancelled))
        } else {
            task.resume()
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let task = self.task
        lock.unlock()
        task?.cancel()
    }

    /// Records `failure` and ends the transfer with it.
    private func fail(_ failure: ProfileDownloadFailure, _ task: URLSessionTask) {
        lock.lock()
        if self.failure == nil { self.failure = failure }
        lock.unlock()
        task.cancel()
    }

    private func finish(_ outcome: Outcome) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: outcome)
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        redirects += 1
        guard let url = request.url, url.scheme?.lowercased() == "https", url.host?.isEmpty == false else {
            completionHandler(nil)
            fail(.notHTTPS, task)
            return
        }
        guard redirects <= ProfileDownloader.maximumRedirects else {
            completionHandler(nil)
            fail(.noProfile, task)
            return
        }
        var next = request
        next.httpMethod = "GET"
        next.httpBody = nil
        Transfer.prepare(&next, userAgent: userAgent)
        completionHandler(next)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        // The system's trust evaluation without exceptions; every other challenge goes
        // unanswered, so that the server's 401 or 407 arrives as the answer.
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completionHandler(.performDefaultHandling, nil)
        } else {
            completionHandler(.rejectProtectionSpace, nil)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let response = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            fail(.noAnswer, dataTask)
            return
        }
        guard (200...299).contains(response.statusCode) else {
            completionHandler(.cancel)
            fail(.status(response.statusCode), dataTask)
            return
        }
        // The limit counts the decoded body. An announced length counts only when the body
        // is not encoded, since an encoded length says little about the decoded one.
        let encoding = (response.value(forHTTPHeaderField: "Content-Encoding") ?? "identity")
            .trimmingCharacters(in: .whitespaces).lowercased()
        if encoding == "identity" || encoding.isEmpty, response.expectedContentLength > ProfileCheck.maximumSize {
            completionHandler(.cancel)
            fail(.tooLarge(limit: ProfileCheck.maximumSize), dataTask)
            return
        }
        finalURL = response.url
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard body.count + data.count <= ProfileCheck.maximumSize else {
            body = Data()
            fail(.tooLarge(limit: ProfileCheck.maximumSize), dataTask)
            return
        }
        body.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.finishTasksAndInvalidate()
        lock.lock()
        let decided = failure
        let cancelled = self.cancelled
        lock.unlock()
        if let decided {
            finish(.failure(decided))
        } else if cancelled {
            finish(.failure(.cancelled))
        } else if let error {
            finish(.failure(ProfileDownloader.failure(for: error)))
        } else {
            finish(.success((body, finalURL ?? task.currentRequest?.url)))
        }
    }
}

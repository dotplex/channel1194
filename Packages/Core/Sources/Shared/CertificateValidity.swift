// The validity dates of a profile's client certificate. A server refuses an expired
// certificate without telling the client why, so the app checks the dates itself: at
// import, before a connect, and on the Profile screen. Every check takes the time as a
// parameter.

import Foundation

public struct CertificateValidity: Codable, Sendable, Equatable {
    /// Where a moment lies relative to the validity period.
    public enum Status: Sendable, Equatable {
        case valid
        case expired
        case notYetValid
    }

    public var notBefore: Date
    public var notAfter: Date

    public init(notBefore: Date, notAfter: Date) {
        self.notBefore = notBefore
        self.notAfter = notAfter
    }

    /// The status at `date`. Both ends of the period count as valid, as in X.509.
    public func status(at date: Date) -> Status {
        if date > notAfter { return .expired }
        if date < notBefore { return .notYetValid }
        return .valid
    }

    /// The failure a start at `date` ends with, nil while the certificate is valid.
    public func failureReason(at date: Date) -> TunnelFailure.Reason? {
        switch status(at: date) {
        case .valid: nil
        case .expired: .clientCertificateExpired
        case .notYetValid: .clientCertificateNotYetValid
        }
    }
}

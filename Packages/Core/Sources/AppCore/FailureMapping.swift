// Why a connection attempt failed, from what the system hands back: the extension's
// TunnelFailure where it survives, else the system's own connection error.

import Foundation
import NetworkExtension
import Shared

public enum FailureMapping {
    /// The failure for a session that ended by itself, from the last disconnect error. Nil
    /// when there is nothing to show: no error, or a session that was cancelled.
    public static func failure(fromDisconnectError error: (any Error)?) -> TunnelFailure? {
        guard let error else { return nil }
        let failure = tunnelFailure(in: error as NSError, depth: 0) ?? systemFailure(error as NSError)
        return failure.reason == .cancelled ? nil : failure
    }

    /// The failure for a start the system refused.
    public static func failure(fromStartError error: any Error) -> TunnelFailure {
        let error = error as NSError
        return tunnelFailure(in: error, depth: 0) ?? TunnelFailure(.other, detail: "\(error.domain) \(error.code)")
    }

    /// A TunnelFailure in `error` or in its chain of underlying errors.
    private static func tunnelFailure(in error: NSError, depth: Int) -> TunnelFailure? {
        if let failure = TunnelFailure(error: error) { return failure }
        guard depth < 8, let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError else { return nil }
        return tunnelFailure(in: underlying, depth: depth + 1)
    }

    /// The closest reason for an error of the system's VPN connection error domain.
    private static func systemFailure(_ error: NSError) -> TunnelFailure {
        let detail = "\(error.domain) \(error.code)"
        guard error.domain == NEVPNConnectionErrorDomain, let code = NEVPNConnectionError(rawValue: error.code) else {
            return TunnelFailure(.other, detail: detail)
        }
        let reason: TunnelFailure.Reason
        switch code {
        case .noNetworkAvailable: reason = .networkUnavailable
        case .serverAddressResolutionFailed: reason = .serverNotResolved
        case .serverNotResponding, .serverDead: reason = .serverTimeout
        case .authenticationFailed: reason = .authenticationRejected
        case .clientCertificateInvalid: reason = .clientCertificateRejected
        case .clientCertificateNotYetValid: reason = .clientCertificateNotYetValid
        case .clientCertificateExpired: reason = .clientCertificateExpired
        case .serverCertificateInvalid, .serverCertificateNotYetValid, .serverCertificateExpired:
            reason = .serverCertificateRejected
        case .negotiationFailed: reason = .tlsFailure
        case .serverDisconnected: reason = .serverEndedSession
        default: reason = .other
        }
        return TunnelFailure(reason, detail: detail)
    }
}

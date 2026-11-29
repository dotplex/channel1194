// The Certificate row of the Review Profile and Profile screens: until when the profile's
// client certificate is valid. A server refuses an expired certificate without saying so,
// so the date is shown where the user looks for it.

import Shared
import SwiftUI

/// The Certificate row, inside the `Grid` of an information area; nothing when the dates
/// are unknown. `prefix` begins its accessibility identifier, such as "profile" for
/// "profile.certificate".
struct CertificateRow: View {
    let validity: CertificateValidity?
    let prefix: String

    var body: some View {
        if let validity {
            InfoRow(label: SignInText.certificate, identifier: "\(prefix).certificate") {
                // The time the row is drawn; the screens are not open long enough for it to
                // pass a certificate's end unseen.
                Text(validity.rowValue(at: Date()))
            }
        }
    }
}

extension FormatStyle where Self == Date.FormatStyle {
    /// The day of a profile's dates ("22 February 2027" in British English), as in the
    /// Added row.
    static var profileDay: Date.FormatStyle { .dateTime.day().month(.wide).year() }
}

extension CertificateValidity {
    /// The Certificate row's value at `date`.
    func rowValue(at date: Date) -> LocalizedStringResource {
        switch status(at: date) {
        case .valid:
            LocalizedStringResource("Valid until \(notAfter, format: .profileDay)", comment: "Value of the Certificate row: the profile's client certificate is valid until this date. The placeholder is a date, such as “22 February 2027”.")
        case .expired:
            LocalizedStringResource("Expired on \(notAfter, format: .profileDay)", comment: "Value of the Certificate row: the profile's client certificate expired on this date. The placeholder is a date, such as “22 February 2027”.")
        case .notYetValid:
            LocalizedStringResource("Valid from \(notBefore, format: .profileDay)", comment: "Value of the Certificate row: the profile's client certificate becomes valid on this date. The placeholder is a date, such as “3 March 2027”.")
        }
    }
}

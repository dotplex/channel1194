// Values for the screens' rows, formatted with Foundation's format styles for a locale.

import Foundation

public enum Formatting {
    /// The time from `start` to `end` in hours and minutes ("1 hr 42 min" in English), or
    /// in seconds under a minute ("42 sec"). Negative spans count as zero.
    public static func duration(from start: Date, to end: Date = Date(), locale: Locale) -> String {
        let seconds = max(0, Int(end.timeIntervalSince(start)))
        if seconds < 60 {
            return Duration.seconds(seconds).formatted(
                .units(allowed: [.seconds], width: .condensedAbbreviated).locale(locale))
        }
        return Duration.seconds(seconds - seconds % 60).formatted(
            .units(allowed: [.hours, .minutes], width: .condensedAbbreviated, zeroValueUnits: .hide).locale(locale))
    }

    /// A byte count as a file size ("1.23 GB", "48 MB").
    public static func byteCount(_ bytes: Int64, locale: Locale) -> String {
        ByteCountFormatStyle(style: .file, allowedUnits: .all, spellsOutZero: false,
                             includesActualByteCount: false, locale: locale).format(max(0, bytes))
    }

    /// The port and transport protocol ("1194, UDP"). The port has no grouping separator.
    public static func portAndProtocol(port: Int, transportProtocol: String, locale: Locale) -> String {
        let number = port.formatted(.number.grouping(.never).locale(locale))
        return "\(number), \(transportProtocol)"
    }
}

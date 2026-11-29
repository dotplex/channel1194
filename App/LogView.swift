// The Log screen: the lines of the current connection, or of the last one, opening at the
// newest line.

import AppCore
import SwiftUI

struct LogView: View {
    @Environment(LogModel.self) private var log

    var body: some View {
        Group {
            if log.source == .none {
                ContentUnavailableView {
                    Label {
                        Text("No Log", comment: "Title of the empty Log screen.")
                    } icon: {
                        Image(systemName: "doc.text")
                    }
                } description: {
                    Text("The log of the current or last connection appears here.",
                         comment: "Text of the empty Log screen.")
                }
                .accessibilityIdentifier("log.empty")
            } else {
                VStack(alignment: .trailing, spacing: 0) {
                    if let header = log.header {
                        Text("\(header.profileName), \(Self.sessionStart(header.sessionStart))",
                             comment: "Header of the Log screen: the profile's name, then when the session started, such as “Today at 8:14 PM”.")
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("log.header")
                    }
                    ReadingScroll(items: log.lines, startsAtEnd: true, spacing: 12) { line in
                        LogLineView(line: line)
                    }
                    // The space below the header as safe-area padding, not stack spacing:
                    // the lines fade out within it as they scroll up, instead of being cut
                    // off at the scroll view's edge.
                    .safeAreaPadding(.top, log.header == nil ? 0 : 30)
                }
            }
        }
        .navigationTitle(Text("Log", comment: "Row and screen title: the connection log."))
        .visibility { log.isVisible = $0 }
        .task { await log.refresh() }
    }

    /// The session's start, with "Today" or "Yesterday" where it applies.
    private static func sessionStart(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter.string(from: date)
    }
}

private struct LogLineView: View {
    let line: LogModel.Line

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 40) {
            Text(line.date, format: .dateTime.hour().minute().second())
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Text(verbatim: line.text)
        }
        .accessibilityElement(children: .combine)
    }
}

// The arrangement of the tvOS Settings app: information on the left, a list on the right.

import SwiftUI

struct SplitLayout<Info: View, Content: View>: View {
    var infoAlignment: Alignment = .center
    @ViewBuilder var info: Info
    @ViewBuilder var content: Content

    /// How far the rows of the list stand in from the column's sides. A focused row grows a
    /// few points beyond its bounds, and the list clips what it draws to its own bounds.
    /// Without this, a row fills the column and the left side of its focus highlight is cut
    /// off at the column's edge.
    static var focusRoom: CGFloat { 10 }

    var body: some View {
        HStack(alignment: .top, spacing: 60) {
            info
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: infoAlignment)
            content
                // The grouped style is the one of the Settings app: every row on a rounded
                // background, small headers in capitals, and space above the first row, so
                // that a focused first row is not cut off at the top either.
                .listStyle(.grouped)
                // Safe-area padding, not plain padding: the list keeps the whole column as
                // its bounds and insets only its rows, so the grown highlight still fits.
                .safeAreaPadding(.horizontal, Self.focusRoom)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
}

/// One labelled value in the rows of an information area, inside a `Grid`.
struct InfoRow<Value: View>: View {
    let label: LocalizedStringResource
    let identifier: String
    @ViewBuilder var value: Value

    var body: some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(label)
                .foregroundStyle(.secondary)
                .gridColumnAlignment(.leading)
            value
                .accessibilityIdentifier(identifier)
        }
    }
}

extension InfoRow where Value == Text {
    init(_ label: LocalizedStringResource, value: String, identifier: String) {
        self.init(label: label, identifier: identifier) { Text(verbatim: value) }
    }
}

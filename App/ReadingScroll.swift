// Long text that the remote can scroll: the log, the privacy policy and the licence texts.
//
// Plain text cannot take focus on tvOS, and a scroll view moves only to follow focus. So
// each paragraph or line is focusable on its own, without an effect of its own; moving
// focus down with the remote moves through the text and the scroll view follows. Back
// leaves the screen through the navigation stack as usual.

import SwiftUI

struct ReadingScroll<Item: Identifiable, Row: View>: View {
    let items: [Item]
    /// Opens at the last item, as the log does; otherwise at the first.
    var startsAtEnd = false
    var spacing: CGFloat = 24
    @ViewBuilder let row: (Item) -> Row

    @FocusState private var focused: Item.ID?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: spacing) {
                    ForEach(items) { item in
                        row(item)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .focusable()
                            .focused($focused, equals: item.id)
                            .id(item.id)
                            .accessibilityIdentifier("reading.item")
                    }
                }
            }
            .mask { TopFade() }
            .defaultFocus($focused, startsAtEnd ? items.last?.id : items.first?.id)
            .onAppear {
                // Text shorter than the screen stays at the top.
                if startsAtEnd, let last = items.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }
}

/// The mask of a `ReadingScroll`. The scroll view draws its content into the safe area
/// above it, up to the top of the screen, so scrolled text would run behind the title. The
/// mask fades the text out within the space just above its resting position, at most
/// `Route.spaceBelowTitle`, and hides it above that space; the text at rest stays fully
/// visible. To the sides and below, the mask covers the whole safe area, where the text
/// still runs to the edges of the screen.
private struct TopFade: View {
    var body: some View {
        // The reader keeps to the safe area, so that its insets say how far the scroll view
        // draws beyond it; the mask is then extended by them.
        GeometryReader { geometry in
            let insets = geometry.safeAreaInsets
            let fade = min(insets.top, Route.spaceBelowTitle)
            VStack(spacing: 0) {
                Color.clear.frame(height: insets.top - fade)
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: fade)
                Color.black
            }
            .frame(width: geometry.size.width + insets.leading + insets.trailing,
                   height: geometry.size.height + insets.top + insets.bottom)
            .offset(x: -insets.leading, y: -insets.top)
        }
    }
}

/// A text file split into headings and paragraphs, for `ReadingScroll`.
struct TextDocument {
    struct Block: Identifiable {
        let id: Int
        let text: String
        let isHeading: Bool
        let isMarkdown: Bool
    }

    private(set) var blocks: [Block] = []

    /// Adds a file's text. Paragraphs are separated by blank lines; their lines are joined,
    /// because licence files are wrapped for a narrow terminal, unless all are short. A line of only `=` or `-`
    /// underlines the paragraph above it as a heading. In Markdown, `#` lines are headings,
    /// except a level-one heading, the document's title, which the screen's title replaces.
    mutating func append(_ text: String, isMarkdown: Bool) {
        var paragraph: [String] = []
        func flush(asHeading: Bool = false) {
            guard !paragraph.isEmpty else { return }
            // A paragraph of short lines only, such as a copyright block, keeps its lines.
            let separator = paragraph.allSatisfy { $0.count < 60 } ? "\n" : " "
            blocks.append(Block(id: blocks.count, text: paragraph.joined(separator: separator),
                                isHeading: asHeading, isMarkdown: isMarkdown))
            paragraph = []
        }
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                flush()
            } else if line.count >= 3, line.allSatisfy({ $0 == "=" }) || line.allSatisfy({ $0 == "-" }) {
                flush(asHeading: true)
            } else if isMarkdown, line.hasPrefix("#") {
                flush()
                let level = line.prefix { $0 == "#" }.count
                let title = line.dropFirst(level).trimmingCharacters(in: .whitespaces)
                if level > 1, !title.isEmpty {
                    blocks.append(Block(id: blocks.count, text: title, isHeading: true, isMarkdown: true))
                }
            } else {
                paragraph.append(line)
            }
        }
        flush()
    }

    /// Reads a file from the app's bundle; an empty document if it is missing.
    static func bundled(_ paths: [String]) -> TextDocument {
        var document = TextDocument()
        guard let base = Bundle.main.resourceURL else { return document }
        for path in paths {
            guard let text = try? String(contentsOf: base.appending(path: path), encoding: .utf8) else { continue }
            document.append(text, isMarkdown: path.hasSuffix(".md"))
        }
        return document
    }
}

/// A heading or paragraph of a `TextDocument`.
struct TextBlockView: View {
    let block: TextDocument.Block

    var body: some View {
        if block.isHeading {
            Text(verbatim: block.text)
                .font(.headline)
        } else if block.isMarkdown,
                  let attributed = try? AttributedString(markdown: block.text,
                                                         options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            Text(attributed)
        } else {
            Text(verbatim: block.text)
        }
    }
}

/// The scrolling screen for a `TextDocument`.
struct DocumentView: View {
    let document: TextDocument

    var body: some View {
        ReadingScroll(items: document.blocks) { block in
            TextBlockView(block: block)
        }
    }
}

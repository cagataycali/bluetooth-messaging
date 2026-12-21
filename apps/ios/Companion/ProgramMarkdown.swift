import SwiftUI

/// Parse the visible prefix again as the Markdown arrives. Keep Foundation's inline styles
/// and lay out its block structure natively. No HTML view, remote images or automatic actions.
struct ProgramBlock {
    enum Kind: Equatable { case paragraph, heading(Int), code(String), divider, table }
    var kind: Kind = .paragraph
    var text = AttributedString()
    var quote = false
    var indent = 0
    var marker: String?
    var rows: [[AttributedString]] = []

    static func parse(_ source: String) -> [ProgramBlock] {
        let fallback = [ProgramBlock(text: AttributedString(source))]
        guard let value = try? AttributedString(markdown: source) else { return fallback }
        var blocks: [ProgramBlock] = []
        var table: Int?, lastItem: Int?
        for (intent, range) in value.runs[\.presentationIntent] {
            // A very long list of tiny paragraphs should not create thousands of views.
            guard blocks.count < 256 else { return fallback }
            var text = AttributedString(value[range])
            text.presentationIntent = nil
            text.imageURL = nil
            for (url, run) in text.runs[\.link] where url != nil {
                #if os(watchOS)
                text[run].link = nil
                #else
                if !["https", "http"].contains(url?.scheme?.lowercased() ?? "") || url?.host == nil {
                    text[run].link = nil
                }
                #endif
            }
            var block = ProgramBlock(text: text)
            var item: Int?, ordinal = 0, ordered = false, row = 0, cell = false
            for part in intent?.components ?? [] {
                switch part.kind {
                case .header(let level): block.kind = .heading(level)
                case .codeBlock(let language): block.kind = .code(String((language ?? "").prefix(32)))
                case .blockQuote: block.quote = true
                case .thematicBreak: block.kind = .divider
                case .listItem(let number):
                    if item == nil { item = part.identity; ordinal = number }
                    else { block.indent += 1 }
                case .orderedList where block.indent == 0: ordered = true
                case .tableRow(let index): row = index
                case .table:
                    if part.identity != table {
                        blocks.append(ProgramBlock(kind: .table))
                        table = part.identity
                    }
                    guard row < 128, !blocks.isEmpty else { return fallback }
                    let i = blocks.count - 1
                    if blocks[i].rows.count == row { blocks[i].rows.append([]) }
                    guard blocks[i].rows.indices.contains(row), blocks[i].rows[row].count < 24 else { return fallback }
                    blocks[i].rows[row].append(text)
                    cell = true
                default: break
                }
            }
            if cell { continue }
            if let item, item != lastItem { block.marker = ordered ? "\(ordinal)." : "•" }
            lastItem = item
            blocks.append(block)
        }
        return blocks.isEmpty ? fallback : blocks
    }
}

struct ProgramMarkdown: View, Equatable {
    let source: String

    var body: some View {
        let blocks = ProgramBlock.parse(source)
        VStack(alignment: .leading, spacing: 9) {
            ForEach(blocks.indices, id: \.self) { i in
                let block = blocks[i]
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let marker = block.marker {
                        Text(marker).fontWeight(.semibold).foregroundStyle(.tint).monospacedDigit()
                            #if os(iOS)
                            .textSelection(.disabled)
                            #endif
                            .accessibilityHidden(marker == "•")
                    }
                    content(block)
                }
                .padding(.leading, CGFloat(min(3, block.indent)) * 16 + (block.quote ? 12 : 0))
                .overlay(alignment: .leading) {
                    if block.quote { Capsule().fill(.tint.opacity(0.55)).frame(width: 3) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        #if os(iOS)
        .textSelection(.enabled)
        .modifier(ProgramLinks())
        #endif
    }

    @ViewBuilder private func content(_ block: ProgramBlock) -> some View {
        switch block.kind {
        case .paragraph: Text(block.text).lineSpacing(3)
        case .heading(let level):
            Text(block.text).font(level == 1 ? .title2.bold() : level == 2 ? .title3.bold() : .headline)
                .accessibilityAddTraits(.isHeader)
        case .divider: Divider().padding(.vertical, 4)
        case .code(let language):
            let code = String(block.text.characters)
            VStack(alignment: .leading, spacing: 6) {
                #if os(iOS)
                HStack {
                    Text(language.isEmpty ? "Code" : language).font(.caption.monospaced().bold())
                    Spacer()
                    ProgramCopy(text: code, label: "Copy code")
                }.foregroundStyle(.secondary)
                ScrollView(.horizontal) {
                    Text(verbatim: code.trimmingCharacters(in: .newlines)).font(.subheadline.monospaced()).fixedSize()
                }
                #else
                Text(verbatim: code).font(.caption.monospaced())
                #endif
            }.padding(10).background(.secondary.opacity(0.09), in: .rect(cornerRadius: 12))
        case .table:
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                    ForEach(block.rows.indices, id: \.self) { r in
                        GridRow {
                            ForEach(block.rows[r].indices, id: \.self) { c in
                                Text(block.rows[r][c]).font(.subheadline).fontWeight(r == 0 ? .semibold : .regular)
                                    .frame(maxWidth: 220, alignment: .leading).padding(8)
                            }
                        }.background(.secondary.opacity(r % 2 == 0 ? 0.09 : 0))
                    }
                }.clipShape(.rect(cornerRadius: 10))
            }
        }
    }
}

#if os(iOS)
struct ProgramCopy: View {
    let text: String
    let label: String
    var displayValue: String?
    @State private var copied = false
    var body: some View {
        Button {
            UIPasteboard.general.string = text
            copied = true
        } label: {
            HStack(spacing: 8) {
                if let displayValue {
                    Text(displayValue).font(.subheadline.monospaced()).foregroundStyle(Color.primary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.subheadline)
                    .frame(width: displayValue == nil ? 36 : 20)
            }
            .frame(minHeight: displayValue == nil ? 36 : 48)
            .contentShape(.rect)
        }
        .accessibilityLabel(copied ? "Copied" : label)
        .accessibilityValue(displayValue == nil ? "" : text)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.6))
            copied = false
        }
    }
}

private struct ProgramLinks: ViewModifier {
    @State private var destination: URL?
    @Environment(\.openURL) private var openURL
    func body(content: Content) -> some View {
        content.environment(\.openURL, OpenURLAction { url in destination = url; return .handled })
            .confirmationDialog("Open this link?", isPresented: Binding(get: { destination != nil }, set: { if !$0 { destination = nil } }),
                                titleVisibility: .visible, presenting: destination) { url in
                Button("Open in browser") { openURL(url) }
            } message: { url in Text(url.absoluteString) }
    }
}
#endif

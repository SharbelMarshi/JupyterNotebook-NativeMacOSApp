import SwiftUI

/// What the Markdown renderer needs to know about its surroundings.
struct MarkdownContext {
    var fontSize: CGFloat = 14
    /// The folder which relative image paths start from.
    var baseURL: URL?
    /// The attachments of the cell (pasted images).
    var attachments: JSONValue?
}

private struct MDAlignKey: EnvironmentKey {
    static let defaultValue = MDAlign.natural
}

extension EnvironmentValues {
    /// The alignment an HTML element asked for (`align="center"`, `text-align: right`).
    var markdownAlign: MDAlign {
        get { self[MDAlignKey.self] }
        set { self[MDAlignKey.self] = newValue }
    }
}

extension MDAlign {
    /// Left and right are sides of the page; SwiftUI counts from where the text starts.
    func frameAlignment(in direction: LayoutDirection) -> Alignment {
        switch self {
        case .natural: return .leading
        case .center: return .center
        case .left: return direction == .rightToLeft ? .trailing : .leading
        case .right: return direction == .rightToLeft ? .leading : .trailing
        }
    }

    func textAlignment(in direction: LayoutDirection) -> TextAlignment {
        switch frameAlignment(in: direction) {
        case .center: return .center
        case .trailing: return .trailing
        default: return .leading
        }
    }
}

extension Color {
    /// A colour written the CSS way: a name, `#rrggbb` or `rgb(…)`.
    init?(css: String?) {
        guard let parts = CSS.color(css) else { return nil }
        self.init(.sRGB, red: parts.red, green: parts.green, blue: parts.blue, opacity: parts.alpha)
    }
}

/// Rendered Markdown. Every block is laid out in the direction of its own
/// text, so Hebrew and English can share a cell.
struct MarkdownView: View {
    let blocks: [MDBlock]
    var context = MarkdownContext()

    init(_ source: String, context: MarkdownContext = MarkdownContext()) {
        blocks = MarkdownParser.parse(source)
        self.context = context
    }

    init(blocks: [MDBlock], context: MarkdownContext) {
        self.blocks = blocks
        self.context = context
    }

    var body: some View {
        MDBlockList(blocks: blocks, context: context, inherited: .leftToRight)
    }
}

struct MDBlockList: View {
    let blocks: [MDBlock]
    let context: MarkdownContext
    let inherited: TextDirection
    /// Set inside an HTML element with `dir`: every block takes that direction.
    var forced: TextDirection? = nil
    @Environment(\.markdownAlign) private var align

    /// A block without letters (numbers, a formula) keeps the direction of the block before it.
    private var directions: [TextDirection] {
        var result: [TextDirection] = []
        var current = inherited == .neutral ? TextDirection.leftToRight : inherited
        for block in blocks {
            if block.isDirectionless {
                result.append(.leftToRight)
                continue
            }
            if let forced {
                result.append(forced)
                continue
            }
            let own = block.direction
            if own != .neutral { current = own }
            result.append(current)
        }
        return result
    }

    var body: some View {
        let resolved = directions
        VStack(alignment: .leading, spacing: context.fontSize * 0.75) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                let layout: LayoutDirection = resolved[index] == .rightToLeft ? .rightToLeft : .leftToRight
                MDBlockView(block: block, context: context, direction: resolved[index])
                    .frame(maxWidth: .infinity, alignment: align.frameAlignment(in: layout))
                    .environment(\.layoutDirection, layout)
            }
        }
    }
}

struct MDBlockView: View {
    let block: MDBlock
    let context: MarkdownContext
    let direction: TextDirection

    private var size: CGFloat { context.fontSize }

    var body: some View {
        switch block {
        case .heading(let level, let inlines):
            let scale: [CGFloat] = [1.9, 1.55, 1.3, 1.12, 1.0, 0.92]
            InlineText(inlines: inlines, size: size * scale[min(max(level, 1), 6) - 1], weight: .semibold)
                .padding(.top, level <= 2 ? size * 0.4 : size * 0.15)
        case .paragraph(let inlines):
            paragraph(inlines)
        case .codeBlock(let language, let code):
            Text(StyledText.code(code, language: language, size: size * 0.9))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: Palette.editorBackground)))
                .environment(\.layoutDirection, .leftToRight)
        case .mathBlock(let latex):
            MathBlockView(latex: latex, size: size * 1.15)
                .frame(maxWidth: .infinity, alignment: .center)
                .environment(\.layoutDirection, .leftToRight)
        case .blockquote(let inner):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 2).fill(Color.secondary.opacity(0.4)).frame(width: 3)
                MDBlockList(blocks: inner, context: context, inherited: direction)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .list(let ordered, let start, let items):
            VStack(alignment: .leading, spacing: size * 0.35) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        marker(ordered: ordered, number: start + index, checked: item.checked)
                            .frame(minWidth: size * 1.4, alignment: .trailing)
                        MDBlockList(blocks: item.blocks, context: context, inherited: direction)
                    }
                }
            }
            .padding(.leading, 4)
        case .table(let header, let alignments, let rows):
            MDTableView(header: header, alignments: alignments, rows: rows, size: size)
        case .thematicBreak:
            Divider().padding(.vertical, 4)
        case .html:
            // The parser replaces raw HTML by blocks; nothing is left to draw.
            EmptyView()
        case .container(let style, let inner):
            MDContainerView(style: style, blocks: inner, context: context, direction: direction)
        case .footnotes(let notes):
            VStack(alignment: .leading, spacing: size * 0.4) {
                Divider().frame(maxWidth: 160)
                ForEach(notes, id: \.label) { note in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("\(note.number).").font(.system(size: size * 0.85)).monospacedDigit()
                            .foregroundStyle(.secondary)
                        MDBlockList(blocks: note.blocks, context: smaller, inherited: .leftToRight)
                    }
                }
            }
            .padding(.top, size * 0.3)
            .foregroundStyle(.secondary)
        }
    }

    private var smaller: MarkdownContext {
        var copy = context
        copy.fontSize = context.fontSize * 0.88
        return copy
    }

    @ViewBuilder
    private func marker(ordered: Bool, number: Int, checked: Bool?) -> some View {
        if let checked {
            Image(systemName: checked ? "checkmark.square.fill" : "square")
                .font(.system(size: size * 0.95))
                .foregroundStyle(checked ? Color.accentColor : Color.secondary)
        } else if ordered {
            Text("\(number).").font(.system(size: size)).monospacedDigit().foregroundStyle(.secondary)
        } else {
            Text("•").font(.system(size: size)).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func paragraph(_ inlines: [MDInline]) -> some View {
        let images = inlines.compactMap { item -> (alt: String, url: String, width: Double?)? in
            if case .image(let alt, let url, let width) = item { return (alt, url, width) }
            return nil
        }
        let onlyImages = !images.isEmpty && inlines.allSatisfy { item in
            switch item {
            case .image, .softBreak, .lineBreak: return true
            case .text(let text): return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            default: return false
            }
        }
        if onlyImages {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(images.enumerated()), id: \.offset) { _, image in
                    MDImageView(source: image.url, alt: image.alt, context: context, width: image.width)
                }
            }
        } else {
            InlineText(inlines: inlines, size: size, weight: .regular)
        }
    }
}

/// A run of inline Markdown as one piece of text. Formulas are images inside
/// the text, so they are never reordered by a right-to-left sentence.
struct InlineText: View {
    let inlines: [MDInline]
    let size: CGFloat
    let weight: Font.Weight
    @Environment(\.markdownAlign) private var align
    @Environment(\.layoutDirection) private var layoutDirection

    /// The formula, when the text is one formula and nothing else (a table cell, a line of its own).
    private var loneFormula: MathRenderer.Rendered? {
        var found: MathRenderer.Rendered? = nil
        for item in inlines {
            switch item {
            case .text(let text) where text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty: continue
            case .softBreak, .lineBreak: continue
            case .math(let latex, let display):
                guard found == nil, let math = MathRenderer.render(latex, display: display,
                                                                   fontSize: display ? size * 1.15 : size * 1.05)
                else { return nil }
                found = math
            default: return nil
            }
        }
        return found
    }

    var body: some View {
        if let math = loneFormula {
            // Drawn as a picture of its full size: inside a line of text it could be cut.
            Image(nsImage: math.image)
                .renderingMode(.template)
                .padding(.vertical, 2)
                .environment(\.layoutDirection, .leftToRight)
        } else {
            build(inlines, font: .system(size: size, weight: weight))
                .lineSpacing(size * 0.28)
                .multilineTextAlignment(align.textAlignment(in: layoutDirection))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func build(_ items: [MDInline], font: Font) -> Text {
        // An invisible character in the text font opens the run, so that a
        // line which holds nothing but a formula still has the height of a
        // line of text and the formula is not cut.
        var result = Text("\u{200B}").font(font)
        for item in items {
            result = result + piece(item, font: font)
        }
        return result
    }

    private func piece(_ item: MDInline, font: Font) -> Text {
        switch item {
        case .text(let text):
            return Text(text).font(font)
        case .emphasis(let inner):
            return build(inner, font: font.italic())
        case .strong(let inner):
            return build(inner, font: font.bold())
        case .strike(let inner):
            return build(inner, font: font).strikethrough()
        case .code(let code):
            var part = AttributedString(code)
            part.font = .system(size: size * 0.9, design: .monospaced)
            part.backgroundColor = Color.secondary.opacity(0.14)
            return Text(part)
        case .link(let text, let url):
            var part = AttributedString(MarkdownInline.plainText(text))
            part.font = font
            part.link = URL(string: url) ?? URL(string: url.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")
            return Text(part)
        case .image(let alt, _, _):
            return Text(alt.isEmpty ? "[image]" : "[\(alt)]").font(font).foregroundColor(.secondary)
        case .footnote(_, let number):
            return Text("\(number)").font(.system(size: size * 0.7, weight: .medium))
                .baselineOffset(size * 0.38).foregroundColor(.accentColor)
        case .styled(let style, let inner):
            return styled(style, inner, font: font)
        case .math(let latex, let display):
            if let math = MathRenderer.render(latex, display: display, fontSize: display ? size * 1.15 : size * 1.05) {
                return Text(Image(nsImage: math.image)).baselineOffset(-math.descent)
            }
            var part = AttributedString(display ? "$$\(latex)$$" : "$\(latex)$")
            part.font = .system(size: size * 0.9, design: .monospaced)
            part.foregroundColor = Color(nsColor: Palette.math)
            return Text(part)
        case .lineBreak:
            return Text("\n")
        case .softBreak:
            return Text(" ")
        }
    }
}

extension InlineText {
    /// Text with a look that came from HTML: `<u>`, `<sup>`, `<mark>`, a colour…
    fileprivate func styled(_ style: MDStyle, _ inner: [MDInline], font: Font) -> Text {
        let small = style.superscript || style.subscript
        let scale = CGFloat(min(max(style.scale, 0.5), 4)) * (small ? 0.72 : 1)
        let pieceFont: Font = scale == 1 ? font : .system(size: size * scale, weight: weight)
        if style.keyboard || style.highlight || style.background != nil {
            // A background needs one attributed piece; formatting inside it is dropped.
            var part = AttributedString(MarkdownInline.plainText(inner))
            part.font = style.keyboard ? .system(size: size * 0.86 * scale, design: .monospaced) : pieceFont
            if style.keyboard {
                part.backgroundColor = Color.secondary.opacity(0.18)
            } else if let background = Color(css: style.background) {
                part.backgroundColor = background.opacity(0.55)
            } else {
                part.backgroundColor = Color.yellow.opacity(0.45)
            }
            if let color = Color(css: style.color) { part.foregroundColor = color }
            if style.underline { part.underlineStyle = .single }
            return Text(part)
        }
        var text = Text("")
        for item in inner {
            text = text + piece(item, font: pieceFont)
        }
        if style.superscript { text = text.baselineOffset(size * 0.36) }
        if style.subscript { text = text.baselineOffset(-size * 0.2) }
        if style.underline { text = text.underline() }
        if let color = Color(css: style.color) { text = text.foregroundColor(color) }
        return text
    }
}

/// Blocks inside an HTML element: a direction, an alignment, a colour, or a
/// `<details>` that folds.
struct MDContainerView: View {
    let style: MDBlockStyle
    let blocks: [MDBlock]
    let context: MarkdownContext
    let direction: TextDirection
    @State private var open = false
    @Environment(\.markdownAlign) private var inheritedAlign

    private var content: some View {
        MDBlockList(blocks: blocks, context: context, inherited: style.direction ?? direction, forced: style.direction)
            .environment(\.markdownAlign, style.align == .natural ? inheritedAlign : style.align)
    }

    @ViewBuilder
    private var coloured: some View {
        if let color = Color(css: style.color) {
            content.foregroundStyle(color)
        } else {
            content
        }
    }

    @ViewBuilder
    private var boxed: some View {
        if let background = Color(css: style.background) {
            coloured
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 6).fill(background.opacity(0.35)))
        } else {
            coloured
        }
    }

    var body: some View {
        if style.isDetails {
            VStack(alignment: .leading, spacing: context.fontSize * 0.5) {
                Button {
                    open.toggle()
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: context.fontSize * 0.7, weight: .semibold))
                            .rotationEffect(.degrees(open ? 90 : 0))
                            .foregroundStyle(.secondary)
                        InlineText(inlines: style.summary ?? [.text("Details")], size: context.fontSize, weight: .semibold)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if open {
                    boxed.padding(.leading, context.fontSize * 1.1)
                }
            }
            .onAppear { open = style.open }
        } else {
            boxed
        }
    }
}

struct MathBlockView: View {
    let latex: String
    let size: CGFloat

    var body: some View {
        if let math = MathRenderer.render(latex, display: true, fontSize: size) {
            ScrollView(.horizontal, showsIndicators: false) {
                Image(nsImage: math.image)
                    .renderingMode(.template)
                    .foregroundStyle(.primary)
                    .padding(.vertical, 4)
            }
            .frame(maxWidth: math.image.size.width + 2)
        } else {
            Text(latex)
                .font(.system(size: size * 0.8, design: .monospaced))
                .foregroundStyle(Color(nsColor: Palette.math))
                .textSelection(.enabled)
        }
    }
}

struct MDTableView: View {
    let header: [[MDInline]]
    let alignments: [MDAlign]
    let rows: [[[MDInline]]]
    let size: CGFloat

    private func alignment(_ column: Int) -> Alignment {
        guard alignments.indices.contains(column) else { return .leading }
        switch alignments[column] {
        case .center: return .center
        case .right: return .trailing
        default: return .leading
        }
    }

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 7) {
            if !header.isEmpty {
                GridRow {
                    ForEach(Array(header.enumerated()), id: \.offset) { column, cell in
                        InlineText(inlines: cell, size: size, weight: .semibold)
                            .gridColumnAlignment(alignment(column).horizontal)
                    }
                }
                Divider()
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                GridRow {
                    ForEach(Array(row.enumerated()), id: \.offset) { column, cell in
                        InlineText(inlines: cell, size: size, weight: .regular)
                            .gridColumnAlignment(alignment(column).horizontal)
                    }
                }
                if index < rows.count - 1 {
                    Divider().opacity(0.4)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.25)))
        .fixedSize(horizontal: true, vertical: true)
    }
}

struct MDImageView: View {
    let source: String
    let alt: String
    let context: MarkdownContext
    /// The width HTML asked for, when it did.
    var width: Double? = nil

    private var limit: CGFloat { width.map { CGFloat(min(max($0, 8), 1600)) } ?? 900 }

    private var localImage: NSImage? {
        if source.hasPrefix("attachment:") {
            let name = String(source.dropFirst("attachment:".count))
            guard let bundle = context.attachments?[name]?.objectValue else { return nil }
            for (mime, value) in bundle where mime.hasPrefix("image/") {
                if let text = value.joinedText, let data = Data(base64Encoded: text, options: .ignoreUnknownCharacters) {
                    return NSImage(data: data)
                }
            }
            return nil
        }
        if source.hasPrefix("data:"), let comma = source.firstIndex(of: ",") {
            return Data(base64Encoded: String(source[source.index(after: comma)...]), options: .ignoreUnknownCharacters)
                .flatMap { NSImage(data: $0) }
        }
        if source.hasPrefix("http://") || source.hasPrefix("https://") { return nil }
        let path = source.removingPercentEncoding ?? source
        let url = path.hasPrefix("/") ? URL(fileURLWithPath: path)
            : (context.baseURL ?? URL(fileURLWithPath: "/")).appendingPathComponent(path)
        return NSImage(contentsOf: url)
    }

    var body: some View {
        if let image = localImage {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: width == nil ? min(image.size.width, 900) : limit)
                .accessibilityLabel(alt)
        } else if let url = URL(string: source), source.hasPrefix("http") {
            AsyncImage(url: url) { phase in
                if let image = phase.image {
                    image.resizable().aspectRatio(contentMode: .fit).frame(maxWidth: limit)
                } else if phase.error != nil {
                    Label(alt.isEmpty ? source : alt, systemImage: "photo").foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
        } else {
            Label(alt.isEmpty ? source : alt, systemImage: "photo").foregroundStyle(.secondary)
        }
    }
}

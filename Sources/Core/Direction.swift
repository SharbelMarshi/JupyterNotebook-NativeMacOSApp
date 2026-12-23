import Foundation

public enum TextDirection: Equatable {
    case leftToRight
    case rightToLeft
    /// No letters at all (digits, punctuation, maths).
    case neutral

    /// The direction of the first letter of a text, as the Unicode rules for
    /// paragraphs decide it.
    public static func detect(_ text: String) -> TextDirection {
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x0590...0x08FF).contains(v) || (0xFB1D...0xFDFF).contains(v) || (0xFE70...0xFEFC).contains(v)
                || v == 0x200F || (0x10800...0x10FFF).contains(v) || (0x1E800...0x1EFFF).contains(v) {
                if scalar.properties.isAlphabetic || v == 0x200F { return .rightToLeft }
                continue
            }
            if v == 0x200E { return .leftToRight }
            if scalar.properties.isAlphabetic { return .leftToRight }
        }
        return .neutral
    }
}

extension MDBlock {
    /// The text which decides the direction of the block. Code and maths are
    /// left out: a Hebrew sentence that opens with a formula is still Hebrew.
    public var directionText: String {
        switch self {
        case .heading(_, let inlines), .paragraph(let inlines):
            return MarkdownInline.plainText(inlines, forDirection: true)
        case .blockquote(let blocks):
            return blocks.map { $0.directionText }.joined(separator: " ")
        case .list(_, _, let items):
            return items.map { $0.blocks.map { $0.directionText }.joined(separator: " ") }.joined(separator: " ")
        case .table(let header, _, let rows):
            let head = header.map { MarkdownInline.plainText($0, forDirection: true) }.joined(separator: " ")
            let body = rows.map { $0.map { MarkdownInline.plainText($0, forDirection: true) }.joined(separator: " ") }
            return ([head] + body).joined(separator: " ")
        case .container(_, let blocks):
            return blocks.map { $0.directionText }.joined(separator: " ")
        case .codeBlock, .mathBlock, .thematicBreak, .html, .footnotes:
            return ""
        }
    }

    public var direction: TextDirection { TextDirection.detect(directionText) }

    /// Blocks which are never laid out right to left.
    public var isDirectionless: Bool {
        switch self {
        case .codeBlock, .mathBlock, .thematicBreak, .html, .footnotes: return true
        // An element with `dir` has decided the direction itself.
        case .container(let style, _): return style.direction != nil
        default: return false
        }
    }
}

/// Saving right-to-left Markdown so that it also reads right to left in the
/// Jupyter apps which have no support for it (JupyterLab, Notebook, VS Code).
///
/// The Markdown itself is kept. Around it go three small pieces of HTML:
/// - `<div dir="rtl">` around a run of right-to-left blocks,
/// - a block-level `<span>` inside right-to-left paragraphs, because JupyterLab
///   forces paragraphs to the left,
/// - `<span dir="ltr">` around each formula, so it is not mirrored.
public enum PortableDirection {
    static let divOpen = "<div dir=\"rtl\">"
    static let divClose = "</div>"
    static let blockOpen = "<span dir=\"rtl\" style=\"display: block; text-align: right;\">"
    static let mathOpen = "<span dir=\"ltr\">"
    static let spanClose = "</span>"

    public static func toPortable(_ markdown: String) -> String {
        let lines = MarkdownParser.lines(of: markdown)
        let spans = MarkdownParser.parseLines(lines)
        guard spans.contains(where: { !$0.block.isDirectionless && $0.block.direction == .rightToLeft }) else {
            return markdown
        }
        // Text which already carries a direction written by hand is left alone.
        if markdown.contains("dir=\"rtl\"") || markdown.contains("dir='rtl'") || markdown.contains("dir=rtl") {
            return markdown
        }
        var pieces: [String] = []
        var inside = false
        for span in spans {
            let text = lines[span.startLine..<span.endLine].joined(separator: "\n")
            var direction = span.block.isDirectionless ? TextDirection.leftToRight : span.block.direction
            if direction == .neutral { direction = inside ? .rightToLeft : .leftToRight }
            if direction == .rightToLeft {
                if !inside { pieces.append(divOpen); inside = true }
                pieces.append(transform(span.block, lines: Array(lines[span.startLine..<span.endLine])))
            } else {
                if inside { pieces.append(divClose); inside = false }
                pieces.append(text)
            }
        }
        if inside { pieces.append(divClose) }
        return pieces.joined(separator: "\n\n")
    }

    private static func transform(_ block: MDBlock, lines: [String]) -> String {
        switch block {
        case .paragraph:
            return blockOpen + wrapMath(lines.joined(separator: "\n")) + spanClose
        case .blockquote(let inner):
            // A quote which is one plain paragraph gets the same treatment.
            if inner.count == 1, case .paragraph = inner[0], lines.allSatisfy({ $0.drop(while: { $0 == " " }).hasPrefix(">") }) {
                var out = lines.map(wrapMath)
                let first = out[0]
                let marker = first.prefix(while: { $0 == " " }) + ">" + (first.drop(while: { $0 == " " }).dropFirst().hasPrefix(" ") ? " " : "")
                out[0] = marker + blockOpen + first.dropFirst(marker.count)
                out[out.count - 1] += spanClose
                return out.joined(separator: "\n")
            }
            return lines.map(wrapMath).joined(separator: "\n")
        case .list:
            var out: [String] = []
            for (index, line) in lines.enumerated() {
                guard let marker = MarkdownParser.listMarker(line) else {
                    out.append(wrapMath(line))
                    continue
                }
                let chars = Array(line)
                var column = 0
                var cut = 0
                while cut < chars.count, column < marker.content {
                    column += chars[cut] == "\t" ? 4 : 1
                    cut += 1
                }
                var prefix = String(chars[..<cut])
                var content = String(chars[cut...])
                for box in ["[ ] ", "[x] ", "[X] "] where content.hasPrefix(box) {
                    prefix += box
                    content = String(content.dropFirst(4))
                }
                let next = index + 1 < lines.count ? lines[index + 1] : ""
                let single = MarkdownParser.isBlank(next) || MarkdownParser.listMarker(next) != nil
                let plain = !content.isEmpty && !MarkdownParser.interruptsParagraph(content)
                    && !MarkdownParser.htmlBlockStart(content)
                if single, plain, TextDirection.detect(directionText(of: content)) != .leftToRight {
                    out.append(prefix + blockOpen + wrapMath(content) + spanClose)
                } else {
                    out.append(wrapMath(line))
                }
            }
            return out.joined(separator: "\n")
        default:
            return lines.map(wrapMath).joined(separator: "\n")
        }
    }

    private static func directionText(of markdown: String) -> String {
        MarkdownInline.plainText(MarkdownInline.parse(markdown), forDirection: true)
    }

    /// Put `<span dir="ltr">` around every formula of a text. Code spans are skipped.
    static func wrapMath(_ text: String) -> String {
        let c = Array(text)
        var out = ""
        var i = 0
        while i < c.count {
            if c[i] == "`", let span = InlineScanner.codeSpan(c, at: i) {
                out += String(c[i..<span.end])
                i = span.end
            } else if c[i] == "$" || c[i] == "\\", let m = InlineScanner.math(c, at: i) {
                out += mathOpen + String(c[i..<m.end]) + spanClose
                i = m.end
            } else if c[i] == "\\", i + 1 < c.count {
                out.append(c[i])
                out.append(c[i + 1])
                i += 2
            } else {
                out.append(c[i])
                i += 1
            }
        }
        return out
    }

    /// Take the three pieces of HTML out again.
    public static func fromPortable(_ source: String) -> String {
        guard source.contains(mathOpen) || source.contains(blockOpen) || source.contains(divOpen) else { return source }
        var text = source.replacingOccurrences(of: "\r\n", with: "\n")

        // Formulas.
        var result = ""
        var rest = Substring(text)
        while let open = rest.range(of: mathOpen) {
            let after = rest[open.upperBound...]
            if after.hasPrefix("$") || after.hasPrefix("\\("), let close = after.range(of: spanClose) {
                result += rest[..<open.lowerBound]
                result += after[..<close.lowerBound]
                rest = after[close.upperBound...]
            } else {
                result += rest[..<open.upperBound]
                rest = after
            }
        }
        text = result + rest

        // Paragraphs.
        result = ""
        rest = Substring(text)
        while let open = rest.range(of: blockOpen) {
            result += rest[..<open.lowerBound]
            let after = rest[open.upperBound...]
            if let close = after.range(of: spanClose) {
                result += after[..<close.lowerBound]
                rest = after[close.upperBound...]
            } else {
                rest = after
            }
        }
        text = result + rest

        // Wrappers, each with the blank line that goes with it.
        var lines = text.components(separatedBy: "\n")
        var out: [String] = []
        var depth = 0
        var i = 0
        while i < lines.count {
            let line = lines[i]
            if line == divOpen, i + 1 < lines.count, lines[i + 1].isEmpty {
                depth += 1
                i += 2
                continue
            }
            if line == divClose, depth > 0, out.last?.isEmpty ?? false {
                depth -= 1
                out.removeLast()
                i += 1
                continue
            }
            out.append(line)
            i += 1
        }
        lines = out
        return lines.joined(separator: "\n")
    }
}

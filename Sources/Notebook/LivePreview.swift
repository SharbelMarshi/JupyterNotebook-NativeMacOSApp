import AppKit

/// A piece of Markdown source which the editor shows the way it will look
/// once the cell is rendered.
struct LiveSpan: Equatable {
    enum Kind: Equatable {
        case heading(Int)
        case strong
        case emphasis
        case strongEmphasis
        case strike
        case code
        case link
        case math(latex: String, display: Bool)
        case quote
        case listMarker
        case codeBlock
        /// Characters which stay as they are written, in a quieter colour:
        /// fences, rules and the `>` of a quote.
        case syntax
    }

    var kind: Kind
    /// The whole element, in UTF-16 units.
    var range: NSRange
    /// The Markdown characters around the content. They are hidden while the
    /// cursor is somewhere else.
    var markers: [NSRange] = []

    /// What is left of the element without its markers.
    var content: NSRange {
        var start = range.location
        var end = NSMaxRange(range)
        if let first = markers.first, first.location == range.location { start = NSMaxRange(first) }
        if let last = markers.last, NSMaxRange(last) == end, last.location >= start { end = last.location }
        return NSRange(location: start, length: max(end - start, 0))
    }
}

/// Finds the elements of Markdown source and where their markers are.
enum LiveScanner {
    static func spans(_ text: String) -> [LiveSpan] {
        var pass = LivePass(text)
        pass.run()
        return pass.spans
    }
}

private struct LivePass {
    let c: [Character]
    var offsets: [Int] = []
    var spans: [LiveSpan] = []

    init(_ text: String) {
        c = Array(text)
        offsets.reserveCapacity(c.count + 1)
        var total = 0
        for ch in c {
            offsets.append(total)
            total += ch.utf16.count
        }
        offsets.append(total)
    }

    private func range(_ start: Int, _ end: Int) -> NSRange {
        NSRange(location: offsets[start], length: offsets[end] - offsets[start])
    }

    private mutating func add(_ kind: LiveSpan.Kind, _ start: Int, _ end: Int, markers: [(Int, Int)] = []) {
        guard end > start else { return }
        var ranges: [NSRange] = []
        for marker in markers where marker.1 > marker.0 {
            ranges.append(range(marker.0, marker.1))
        }
        spans.append(LiveSpan(kind: kind, range: range(start, end), markers: ranges))
    }

    private func endOfLine(from start: Int) -> Int {
        var j = start
        while j < c.count, !c[j].isNewline { j += 1 }
        return j
    }

    mutating func run() {
        var i = 0
        var lineStart = true
        var lineEnd = 0
        var inFence = false
        while i < c.count {
            if lineStart {
                lineStart = false
                let j = endOfLine(from: i)
                lineEnd = j
                let line = String(c[i..<j])
                let lead = line.prefix(while: { $0 == " " }).count
                let trimmed = line.dropFirst(lead)
                if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                    add(.syntax, i, j)
                    inFence.toggle()
                    i = j
                    continue
                }
                if inFence {
                    add(.codeBlock, i, j)
                    i = j
                    continue
                }
                if let level = MarkdownParser.headingLevel(line) {
                    var k = i + lead + level
                    while k < j, c[k] == " " || c[k] == "\t" { k += 1 }
                    add(.heading(level), i, j, markers: [(i, k)])
                    i = k
                    continue
                }
                if MarkdownParser.isThematicBreak(line) {
                    add(.syntax, i, j)
                    i = j
                    continue
                }
                if let marker = MarkdownParser.listMarker(line) {
                    let k = min(i + marker.content, j)
                    add(.listMarker, i, k)
                    i = k
                    continue
                }
                if trimmed.hasPrefix(">") {
                    add(.quote, i, j)
                    add(.syntax, i, i + lead + 1)
                    i += lead + 1
                    continue
                }
            }
            if c[i].isNewline {
                lineStart = true
                i += 1
                continue
            }
            i = element(at: i, lineEnd: lineEnd, end: c.count) ?? (i + 1)
            // A formula may run over several lines.
            if i > lineEnd { lineEnd = endOfLine(from: i) }
        }
    }

    /// Everything between `start` and `end`, which lie inside one element.
    private mutating func inline(from start: Int, to end: Int) {
        var i = start
        while i < end {
            i = element(at: i, lineEnd: end, end: end) ?? (i + 1)
        }
    }

    /// The element which starts at `i`, when there is one. Its spans are added
    /// and the index after it is returned. Emphasis and links end before
    /// `lineEnd`, code and formulas before `end`.
    private mutating func element(at i: Int, lineEnd: Int, end: Int) -> Int? {
        switch c[i] {
        case "\\":
            if let math = InlineScanner.math(c, at: i), math.end <= end {
                add(.math(latex: math.latex, display: math.display), i, math.end,
                    markers: [(i, i + 2), (math.end - 2, math.end)])
                return math.end
            }
            // An escaped character is never a marker.
            if i + 1 < end, !c[i + 1].isNewline { return i + 2 }
            return nil
        case "`":
            var n = 0
            while i + n < c.count, c[i + n] == "`" { n += 1 }
            if let span = InlineScanner.codeSpan(c, at: i), span.end <= end, !hasBlankLine(from: i, to: span.end) {
                add(.code, i, span.end, markers: [(i, i + n), (span.end - n, span.end)])
                return span.end
            }
            return min(i + n, end)
        case "$":
            if let math = InlineScanner.math(c, at: i), math.end <= end {
                let width = math.display ? 2 : 1
                add(.math(latex: math.latex, display: math.display), i, math.end,
                    markers: [(i, i + width), (math.end - width, math.end)])
                return math.end
            }
            return nil
        case "*", "_":
            return emphasis(at: i, lineEnd: lineEnd)
        case "~":
            guard i + 1 < lineEnd, c[i + 1] == "~", let close = closingTildes(from: i + 2, to: lineEnd),
                  close > i + 2 else { return nil }
            add(.strike, i, close + 2, markers: [(i, i + 2), (close, close + 2)])
            inline(from: i + 2, to: close)
            return close + 2
        case "!":
            // An image stays as it is written.
            if i + 1 < lineEnd, c[i + 1] == "[", let link = linkParts(at: i + 1, lineEnd: lineEnd) { return link.end }
            return nil
        case "[":
            guard let link = linkParts(at: i, lineEnd: lineEnd), link.close > i + 1 else { return nil }
            add(.link, i, link.end, markers: [(i, i + 1), (link.close, link.end)])
            inline(from: i + 1, to: link.close)
            return link.end
        default:
            return nil
        }
    }

    private mutating func emphasis(at i: Int, lineEnd: Int) -> Int {
        let ch = c[i]
        var n = 0
        while i + n < lineEnd, c[i + n] == ch { n += 1 }
        let before: Character? = i > 0 ? c[i - 1] : nil
        let after: Character? = i + n < lineEnd ? c[i + n] : nil
        var canOpen = false
        if let after, !after.isWhitespace {
            canOpen = true
            if ch == "_", let before, before.isLetter || before.isNumber { canOpen = false }
        }
        let width = min(n, 3)
        guard canOpen, let close = closingRun(of: ch, width: width, from: i + width, to: lineEnd) else { return i + n }
        let kind: LiveSpan.Kind = width == 1 ? .emphasis : (width == 2 ? .strong : .strongEmphasis)
        add(kind, i, close + width, markers: [(i, i + width), (close, close + width)])
        inline(from: i + width, to: close)
        return close + width
    }

    /// The start of a closing run of exactly `width` delimiters, the way the
    /// renderer looks for it.
    private func closingRun(of ch: Character, width: Int, from start: Int, to end: Int) -> Int? {
        var j = start
        while j < end {
            if c[j] == "\\" { j += 2; continue }
            if c[j] == "`", let span = InlineScanner.codeSpan(c, at: j), span.end <= end { j = span.end; continue }
            if c[j] == "$", let math = InlineScanner.math(c, at: j), math.end <= end { j = math.end; continue }
            if c[j] == ch {
                var m = 0
                while j + m < end, c[j + m] == ch { m += 1 }
                var intraword = false
                if ch == "_", j + m < c.count, c[j + m].isLetter || c[j + m].isNumber { intraword = true }
                if m == width, j > start, !c[j - 1].isWhitespace, !intraword { return j }
                if width == 1, m == 2, let inner = closingRun(of: ch, width: 2, from: j + 2, to: end) {
                    j = inner + 2
                    continue
                }
                j += m
                continue
            }
            j += 1
        }
        return nil
    }

    private func closingTildes(from start: Int, to end: Int) -> Int? {
        var j = start
        while j + 1 < end {
            if c[j] == "\\" { j += 2; continue }
            if c[j] == "`", let span = InlineScanner.codeSpan(c, at: j), span.end <= end { j = span.end; continue }
            if c[j] == "$", let math = InlineScanner.math(c, at: j), math.end <= end { j = math.end; continue }
            if c[j] == "~", c[j + 1] == "~" { return j }
            j += 1
        }
        return nil
    }

    /// `[label](url)` starting at the `[` at `i`: the index of the `]` and
    /// the index after the `)`.
    private func linkParts(at i: Int, lineEnd: Int) -> (close: Int, end: Int)? {
        var depth = 0
        var j = i
        var close = -1
        while j < lineEnd {
            if c[j] == "\\" { j += 2; continue }
            if c[j] == "`", let span = InlineScanner.codeSpan(c, at: j), span.end <= lineEnd { j = span.end; continue }
            if c[j] == "[" { depth += 1 }
            if c[j] == "]" {
                depth -= 1
                if depth == 0 { close = j; break }
            }
            j += 1
        }
        guard close > i, close + 1 < lineEnd, c[close + 1] == "(" else { return nil }
        var k = close + 2
        var parens = 1
        while k < lineEnd {
            if c[k] == "(" { parens += 1 }
            if c[k] == ")" {
                parens -= 1
                if parens == 0 { return (close, k + 1) }
            }
            k += 1
        }
        return nil
    }

    private func hasBlankLine(from start: Int, to end: Int) -> Bool {
        var j = start
        while j + 1 < end {
            if c[j].isNewline, c[j + 1].isNewline { return true }
            j += 1
        }
        return false
    }
}

extension NSAttributedString.Key {
    /// The formula drawn at a character whose source is hidden.
    static let liveFormula = NSAttributedString.Key("JupyterNotebook.liveFormula")
}

enum LiveStyle {
    static let codeBackground = Palette.dynamic(light: NSColor.black.withAlphaComponent(0.07),
                                                dark: NSColor.white.withAlphaComponent(0.13))
    /// Markdown characters which are out of sight take no room.
    static let hidden: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 0.01),
                                                        .foregroundColor: NSColor.clear]
}

/// A formula drawn in the editor in the place of its source.
final class LiveFormula: NSObject {
    /// The room left free on both sides of a formula.
    static let padding: CGFloat = 1.5

    let image: NSImage
    let size: NSSize
    let descent: CGFloat
    /// The width before the formula was made to fit the cell.
    let naturalWidth: CGFloat

    private init(image: NSImage, size: NSSize, descent: CGFloat, naturalWidth: CGFloat) {
        self.image = image
        self.size = size
        self.descent = descent
        self.naturalWidth = naturalWidth
        super.init()
    }

    private static let cache = NSCache<NSString, NSImage>()

    /// The formula in the colour of the text, no wider than `limit`. Nil when
    /// the LaTeX cannot be drawn (yet).
    static func make(latex: String, display: Bool, fontSize: CGFloat, limit: CGFloat, dark: Bool) -> LiveFormula? {
        let mathSize = display ? fontSize * 1.15 : fontSize * 1.05
        guard let rendered = MathRenderer.render(latex, display: display, fontSize: mathSize) else { return nil }
        let natural = rendered.image.size
        guard natural.width > 0, natural.height > 0 else { return nil }
        let scale = min(1, limit / natural.width)
        let key = "\(dark ? "d" : "l")\(display ? "D" : "I")\(Int(mathSize * 10))|\(latex)" as NSString
        let image: NSImage
        if let hit = cache.object(forKey: key) {
            image = hit
        } else {
            let source = rendered.image
            let color = dark ? NSColor(white: 1, alpha: 0.87) : NSColor(white: 0, alpha: 0.87)
            image = NSImage(size: natural, flipped: false) { rect in
                source.draw(in: rect)
                color.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            cache.setObject(image, forKey: key)
        }
        return LiveFormula(image: image, size: NSSize(width: natural.width * scale, height: natural.height * scale),
                           descent: rendered.descent * scale, naturalWidth: natural.width)
    }
}

/// Makes a line tall enough for the formulas drawn on it.
final class FormulaLineSizer: NSObject, NSLayoutManagerDelegate {
    /// Set while the text holds at least one drawn formula.
    var isActive = false

    func layoutManager(_ layoutManager: NSLayoutManager,
                       shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
                       lineFragmentUsedRect: UnsafeMutablePointer<NSRect>,
                       baselineOffset: UnsafeMutablePointer<CGFloat>,
                       in textContainer: NSTextContainer,
                       forGlyphRange glyphRange: NSRange) -> Bool {
        guard isActive, let storage = layoutManager.textStorage else { return false }
        let characters = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        guard characters.length > 0, NSMaxRange(characters) <= storage.length else { return false }
        var above: CGFloat = 0
        var below: CGFloat = 0
        var found = false
        storage.enumerateAttribute(.liveFormula, in: characters, options: []) { value, _, _ in
            guard let formula = value as? LiveFormula else { return }
            found = true
            above = max(above, formula.size.height - formula.descent)
            below = max(below, formula.descent)
        }
        guard found else { return false }
        let ascent = baselineOffset.pointee
        let descent = lineFragmentRect.pointee.height - ascent
        let extraTop = max(above + 2 - ascent, 0)
        let extraBottom = max(below + 2 - descent, 0)
        guard extraTop > 0 || extraBottom > 0 else { return false }
        lineFragmentRect.pointee.size.height += extraTop + extraBottom
        lineFragmentUsedRect.pointee.size.height += extraTop + extraBottom
        baselineOffset.pointee += extraTop
        return true
    }
}

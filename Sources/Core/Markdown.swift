import Foundation

// MARK: - Model

public indirect enum MDInline: Equatable {
    case text(String)
    case emphasis([MDInline])
    case strong([MDInline])
    case strike([MDInline])
    case code(String)
    case link(text: [MDInline], url: String)
    /// `width` is set when HTML asked for one (`<img width="300">`).
    case image(alt: String, url: String, width: Double?)
    case math(String, display: Bool)
    case lineBreak
    case softBreak
    /// Text with a look Markdown has no mark for: underline, colour, superscript…
    case styled(MDStyle, [MDInline])
    /// A reference to a footnote, with the number it is shown with.
    case footnote(label: String, number: Int)
}

/// The look of a piece of inline text that came from HTML.
public struct MDStyle: Equatable {
    public var underline = false
    public var superscript = false
    public var `subscript` = false
    public var highlight = false
    public var keyboard = false
    public var scale: Double = 1
    /// CSS colours, as written.
    public var color: String?
    public var background: String?

    public init() {}

    public var isPlain: Bool { self == MDStyle() }
}

/// What an HTML element around blocks asks for.
public struct MDBlockStyle: Equatable {
    /// Set when the element has `dir`; nil lets every block follow its own text.
    public var direction: TextDirection?
    public var align: MDAlign = .natural
    public var color: String?
    public var background: String?
    public var hidden = false
    /// `<details>`: the blocks are folded under a title.
    public var isDetails = false
    public var open = false
    public var summary: [MDInline]?
    public var isSummary = false

    public init() {}

    public var isPlain: Bool { self == MDBlockStyle() }
}

public struct MDFootnote: Equatable {
    public var label: String
    public var number: Int
    public var blocks: [MDBlock]
}

/// The link and footnote definitions of the text being parsed.
public final class MDReferences {
    public var links: [String: String] = [:]
    public var footnotes: [String: String] = [:]
    /// Footnote labels in the order the text first mentions them.
    public private(set) var order: [String] = []

    public init() {}

    public func number(for label: String) -> Int {
        if let index = order.firstIndex(of: label) { return index + 1 }
        order.append(label)
        return order.count
    }

    public static func normalize(_ label: String) -> String {
        label.lowercased().split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).joined(separator: " ")
    }

    private static let key = "JupyterNative.MDReferences"

    /// The definitions in force on this thread while a text is parsed.
    public static var current: MDReferences? {
        get { Thread.current.threadDictionary[key] as? MDReferences }
        set { Thread.current.threadDictionary[key] = newValue }
    }
}

public enum MDAlign: Equatable {
    case natural, left, center, right
}

public struct MDListItem: Equatable {
    public var blocks: [MDBlock]
    /// nil for an ordinary item, otherwise the state of its check box.
    public var checked: Bool?
}

public indirect enum MDBlock: Equatable {
    case heading(level: Int, inlines: [MDInline])
    case paragraph([MDInline])
    case codeBlock(language: String, code: String)
    case mathBlock(String)
    case blockquote([MDBlock])
    case list(ordered: Bool, start: Int, items: [MDListItem])
    case table(header: [[MDInline]], alignments: [MDAlign], rows: [[[MDInline]]])
    case thematicBreak
    /// Raw HTML as the first pass finds it. `MarkdownParser.parse` replaces it by what it shows.
    case html(String)
    /// Blocks inside an HTML element which changes how they look.
    case container(MDBlockStyle, [MDBlock])
    case footnotes([MDFootnote])
}

/// A top-level block with the lines of the source it came from.
public struct MDBlockSpan: Equatable {
    public var block: MDBlock
    public var startLine: Int
    public var endLine: Int
}

// MARK: - Inline scanning shared by the parser and the direction code

enum InlineScanner {
    /// The end (exclusive) of a code span starting at `i`, and its content.
    static func codeSpan(_ c: [Character], at i: Int) -> (end: Int, content: String)? {
        var n = 0
        while i + n < c.count, c[i + n] == "`" { n += 1 }
        var j = i + n
        while j < c.count {
            if c[j] == "`" {
                var m = 0
                while j + m < c.count, c[j + m] == "`" { m += 1 }
                if m == n {
                    var content = String(c[(i + n)..<j]).replacingOccurrences(of: "\n", with: " ")
                    if content.count >= 2, content.hasPrefix(" "), content.hasSuffix(" "),
                       content.contains(where: { $0 != " " }) {
                        content = String(content.dropFirst().dropLast())
                    }
                    return (j + m, content)
                }
                j += m
            } else {
                j += 1
            }
        }
        return nil
    }

    /// Maths starting at `i`: `$…$`, `$$…$$`, `\(…\)` or `\[…\]`.
    static func math(_ c: [Character], at i: Int) -> (end: Int, latex: String, display: Bool)? {
        if c[i] == "\\", i + 1 < c.count, c[i + 1] == "(" || c[i + 1] == "[" {
            let close: Character = c[i + 1] == "(" ? ")" : "]"
            var j = i + 2
            while j + 1 < c.count {
                if c[j] == "\\", c[j + 1] == close {
                    return (j + 2, String(c[(i + 2)..<j]), close == "]")
                }
                j += 1
            }
            return nil
        }
        guard c[i] == "$" else { return nil }
        if i + 1 < c.count, c[i + 1] == "$" {
            var j = i + 2
            while j + 1 < c.count {
                if c[j] == "\\" { j += 2; continue }
                if c[j] == "$", c[j + 1] == "$" {
                    let latex = String(c[(i + 2)..<j])
                    return latex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : (j + 2, latex, true)
                }
                j += 1
            }
            return nil
        }
        guard i + 1 < c.count, !c[i + 1].isWhitespace else { return nil }
        var j = i + 1
        while j < c.count {
            if c[j] == "\\" { j += 2; continue }
            if c[j] == "\n", j + 1 < c.count, c[j + 1] == "\n" { return nil }
            if c[j] == "$" {
                if c[j - 1].isWhitespace { j += 1; continue }
                if j + 1 < c.count, c[j + 1].isNumber { j += 1; continue }
                return (j + 1, String(c[(i + 1)..<j]), false)
            }
            j += 1
        }
        return nil
    }
}

// MARK: - Inline parser

public enum MarkdownInline {
    /// `mathOnly` is for text that came from HTML: only formulas are looked for.
    public static func parse(_ text: String, mathOnly: Bool = false) -> [MDInline] {
        var parser = Parser(Array(text))
        parser.mathOnly = mathOnly
        return parser.run()
    }

    /// The text of inline content without formatting; maths and code are left out
    /// when `forDirection` is set, since they never decide the direction.
    public static func plainText(_ inlines: [MDInline], forDirection: Bool = false) -> String {
        var out = ""
        for item in inlines {
            switch item {
            case .text(let s): out += s
            case .emphasis(let c), .strong(let c), .strike(let c): out += plainText(c, forDirection: forDirection)
            case .code(let s): out += forDirection ? " " : s
            case .link(let t, _): out += plainText(t, forDirection: forDirection)
            case .image(let alt, _, _): out += forDirection ? " " : alt
            case .math(let s, _): out += forDirection ? " " : s
            case .lineBreak, .softBreak: out += " "
            case .styled(_, let c): out += plainText(c, forDirection: forDirection)
            case .footnote: break
            }
        }
        return out
    }

    private struct Parser {
        let c: [Character]
        var out: [MDInline] = []
        var buffer = ""
        var mathOnly = false

        init(_ chars: [Character]) { c = chars }

        mutating func flush() {
            if !buffer.isEmpty {
                out.append(.text(buffer))
                buffer = ""
            }
        }

        static let punctuation = Set("!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~")
        static let entities: [String: String] = [
            "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&nbsp;": "\u{00A0}", "&#39;": "'",
        ]

        mutating func run() -> [MDInline] {
            var i = 0
            while i < c.count {
                let ch = c[i]
                if mathOnly {
                    if ch == "$" || ch == "\\", let m = InlineScanner.math(c, at: i) {
                        flush(); out.append(.math(m.latex, display: m.display)); i = m.end
                    } else if ch == "\\", i + 1 < c.count, c[i + 1] == "$" {
                        buffer.append("$"); i += 2
                    } else {
                        buffer.append(ch == "\n" ? " " : ch); i += 1
                    }
                    continue
                }
                switch ch {
                case "\\":
                    if let m = InlineScanner.math(c, at: i) {
                        flush(); out.append(.math(m.latex, display: m.display)); i = m.end
                    } else if i + 1 < c.count, c[i + 1] == "\n" {
                        flush(); out.append(.lineBreak); i += 2
                    } else if i + 1 < c.count, Parser.punctuation.contains(c[i + 1]) {
                        buffer.append(c[i + 1]); i += 2
                    } else {
                        buffer.append(ch); i += 1
                    }
                case "`":
                    if let span = InlineScanner.codeSpan(c, at: i) {
                        flush(); out.append(.code(span.content)); i = span.end
                    } else {
                        while i < c.count, c[i] == "`" { buffer.append("`"); i += 1 }
                    }
                case "$":
                    if let m = InlineScanner.math(c, at: i) {
                        flush(); out.append(.math(m.latex, display: m.display)); i = m.end
                    } else {
                        buffer.append(ch); i += 1
                    }
                case "!":
                    if i + 1 < c.count, c[i + 1] == "[", let link = linkParts(at: i + 1) {
                        flush(); out.append(.image(alt: link.label, url: link.url, width: nil)); i = link.end
                    } else if i + 1 < c.count, c[i + 1] == "[", let link = referenceParts(at: i + 1) {
                        flush(); out.append(.image(alt: link.label, url: link.url, width: nil)); i = link.end
                    } else {
                        buffer.append(ch); i += 1
                    }
                case "[":
                    if let link = linkParts(at: i) {
                        flush()
                        out.append(.link(text: MarkdownInline.parse(link.label), url: link.url))
                        i = link.end
                    } else if let note = footnoteParts(at: i) {
                        flush()
                        out.append(.footnote(label: note.label, number: note.number))
                        i = note.end
                    } else if let link = referenceParts(at: i) {
                        flush()
                        out.append(.link(text: MarkdownInline.parse(link.label), url: link.url))
                        i = link.end
                    } else {
                        buffer.append(ch); i += 1
                    }
                case "<":
                    i = parseAngle(at: i)
                case "*", "_":
                    i = parseEmphasis(at: i)
                case "~":
                    if i + 1 < c.count, c[i + 1] == "~", let close = find("~~", from: i + 2), close > i + 2 {
                        flush()
                        out.append(.strike(MarkdownInline.parse(String(c[(i + 2)..<close]))))
                        i = close + 2
                    } else {
                        buffer.append(ch); i += 1
                    }
                case "&":
                    var matched = false
                    for (entity, value) in Parser.entities where starts(with: entity, at: i) {
                        buffer += value; i += entity.count; matched = true
                        break
                    }
                    if !matched { buffer.append(ch); i += 1 }
                case "\n":
                    var spaces = 0
                    while buffer.hasSuffix(" ") { buffer.removeLast(); spaces += 1 }
                    flush()
                    out.append(spaces >= 2 ? .lineBreak : .softBreak)
                    i += 1
                    while i < c.count, c[i] == " " { i += 1 }
                case "h":
                    if (i == 0 || !c[i - 1].isLetter), starts(with: "http://", at: i) || starts(with: "https://", at: i) {
                        var j = i
                        while j < c.count, !c[j].isWhitespace, c[j] != "<" { j += 1 }
                        while j > i, ".,;:!?)'\"".contains(c[j - 1]) { j -= 1 }
                        let url = String(c[i..<j])
                        flush(); out.append(.link(text: [.text(url)], url: url)); i = j
                    } else {
                        buffer.append(ch); i += 1
                    }
                default:
                    buffer.append(ch); i += 1
                }
            }
            flush()
            return out
        }

        func starts(with s: String, at i: Int) -> Bool {
            let chars = Array(s)
            guard i + chars.count <= c.count else { return false }
            for k in 0..<chars.count where c[i + k] != chars[k] { return false }
            return true
        }

        /// Find `needle` from `start`, skipping code spans and maths.
        func find(_ needle: String, from start: Int) -> Int? {
            var j = start
            while j < c.count {
                if c[j] == "\\" { j += 2; continue }
                if c[j] == "`", let span = InlineScanner.codeSpan(c, at: j) { j = span.end; continue }
                if c[j] == "$", let m = InlineScanner.math(c, at: j) { j = m.end; continue }
                if starts(with: needle, at: j) { return j }
                j += 1
            }
            return nil
        }

        /// `[label](url "title")` starting at the `[` at `i`.
        func linkParts(at i: Int) -> (label: String, url: String, end: Int)? {
            var depth = 0
            var j = i
            var close = -1
            while j < c.count {
                if c[j] == "\\" { j += 2; continue }
                if c[j] == "`", let span = InlineScanner.codeSpan(c, at: j) { j = span.end; continue }
                if c[j] == "[" { depth += 1 }
                if c[j] == "]" {
                    depth -= 1
                    if depth == 0 { close = j; break }
                }
                j += 1
            }
            guard close > 0, close + 1 < c.count, c[close + 1] == "(" else { return nil }
            var k = close + 2
            var parens = 1
            var url = ""
            while k < c.count {
                if c[k] == "(" { parens += 1 }
                if c[k] == ")" {
                    parens -= 1
                    if parens == 0 { break }
                }
                if c[k] == "\n" { return nil }
                url.append(c[k])
                k += 1
            }
            guard k < c.count else { return nil }
            url = url.trimmingCharacters(in: .whitespaces)
            if let quote = url.firstIndex(where: { $0 == "\"" || $0 == "'" }),
               let space = url[..<quote].lastIndex(of: " ") {
                url = String(url[..<space])
            }
            if url.hasPrefix("<"), url.hasSuffix(">") { url = String(url.dropFirst().dropLast()) }
            return (String(c[(i + 1)..<close]), url, k + 1)
        }

        /// The `]` which closes the `[` at `i`.
        func closingBracket(from i: Int) -> Int? {
            var depth = 0
            var j = i
            while j < c.count {
                if c[j] == "\\" { j += 2; continue }
                if c[j] == "`", let span = InlineScanner.codeSpan(c, at: j) { j = span.end; continue }
                if c[j] == "[" { depth += 1 }
                if c[j] == "]" {
                    depth -= 1
                    if depth == 0 { return j }
                }
                j += 1
            }
            return nil
        }

        /// `[^label]`, when the text defines that footnote.
        func footnoteParts(at i: Int) -> (label: String, number: Int, end: Int)? {
            guard let references = MDReferences.current, i + 2 < c.count, c[i + 1] == "^",
                  let close = closingBracket(from: i), close > i + 2 else { return nil }
            let label = String(c[(i + 2)..<close])
            guard !label.contains(where: { $0.isWhitespace || $0 == "[" }) else { return nil }
            let key = MDReferences.normalize(label)
            guard references.footnotes[key] != nil else { return nil }
            return (key, references.number(for: key), close + 1)
        }

        /// `[text][label]`, `[label][]` or `[label]`, when the text defines that link.
        func referenceParts(at i: Int) -> (label: String, url: String, end: Int)? {
            guard let references = MDReferences.current, !references.links.isEmpty,
                  let close = closingBracket(from: i), close > i + 1 else { return nil }
            let text = String(c[(i + 1)..<close])
            if close + 1 < c.count, c[close + 1] == "[", let second = closingBracket(from: close + 1) {
                let label = String(c[(close + 2)..<second])
                let key = MDReferences.normalize(label.isEmpty ? text : label)
                guard let url = references.links[key] else { return nil }
                return (text, url, second + 1)
            }
            guard let url = references.links[MDReferences.normalize(text)] else { return nil }
            return (text, url, close + 1)
        }

        static let inlineTags: Set<String> = [
            "b", "strong", "i", "em", "u", "ins", "s", "del", "strike", "code", "tt", "kbd", "sup", "sub", "mark",
            "small", "big", "span", "font", "a", "abbr", "cite", "q", "var", "samp", "dfn",
        ]

        /// The closing tag which matches an element opened just before `start`.
        func matchingClose(_ name: String, from start: Int) -> (start: Int, after: Int)? {
            let opening = Array("<" + name)
            let closing = Array("</" + name)
            func matches(_ pattern: [Character], at j: Int) -> Bool {
                guard j + pattern.count <= c.count else { return false }
                for k in 0..<pattern.count where String(c[j + k]).lowercased() != String(pattern[k]) { return false }
                let next: Character = j + pattern.count < c.count ? c[j + pattern.count] : ">"
                return !(next.isLetter || next.isNumber)
            }
            var depth = 1
            var j = start
            while j < c.count {
                if c[j] == "`", let span = InlineScanner.codeSpan(c, at: j) { j = span.end; continue }
                if c[j] == "<" {
                    if matches(closing, at: j) {
                        depth -= 1
                        if depth == 0 {
                            guard let end = c[j...].firstIndex(of: ">") else { return nil }
                            return (j, end + 1)
                        }
                    } else if matches(opening, at: j) {
                        depth += 1
                    }
                }
                j += 1
            }
            return nil
        }

        /// An autolink or an HTML tag starting at `<`.
        mutating func parseAngle(at i: Int) -> Int {
            guard let close = c[i...].firstIndex(of: ">"), close - i < 2000 else {
                buffer.append("<")
                return i + 1
            }
            let inner = String(c[(i + 1)..<close])
            if starts(with: "<!--", at: i) {
                if let end = find("-->", from: i + 4) { return end + 3 }
                return c.count
            }
            if inner.hasPrefix("http://") || inner.hasPrefix("https://") || inner.hasPrefix("mailto:") {
                flush()
                out.append(.link(text: [.text(inner)], url: inner))
                return close + 1
            }
            let name = inner.drop(while: { $0 == "/" }).prefix(while: { $0.isLetter || $0.isNumber }).lowercased()
            guard !name.isEmpty, inner.first.map({ $0.isLetter || $0 == "/" }) == true else {
                buffer.append("<")
                return i + 1
            }
            if name == "br" {
                flush()
                out.append(.lineBreak)
            } else if name == "img" {
                let attributes = HTMLParser.attributes(of: inner)
                if let src = attributes["src"], !src.isEmpty {
                    flush()
                    out.append(.image(alt: attributes["alt"] ?? "", url: src, width: HTMLConverter.imageWidth(attributes)))
                }
            } else if !inner.hasPrefix("/"), !inner.hasSuffix("/"), Parser.inlineTags.contains(name),
                      let end = matchingClose(name, from: close + 1) {
                // An element around a piece of the sentence: the Markdown inside still counts.
                flush()
                let content = MarkdownInline.parse(String(c[(close + 1)..<end.start]))
                out.append(contentsOf: HTMLConverter.inlineElement(name, HTMLParser.attributes(of: inner), content))
                return end.after
            }
            // Any other tag is dropped; the text between the tags stays.
            return close + 1
        }

        mutating func parseEmphasis(at i: Int) -> Int {
            let ch = c[i]
            var n = 0
            while i + n < c.count, c[i + n] == ch { n += 1 }
            let before: Character? = i > 0 ? c[i - 1] : nil
            let after: Character? = i + n < c.count ? c[i + n] : nil
            let canOpen = after != nil && !after!.isWhitespace
                && !(ch == "_" && before != nil && (before!.isLetter || before!.isNumber))
            guard canOpen else {
                buffer += String(repeating: ch, count: n)
                return i + n
            }
            let width = min(n, 3)
            if let close = closingRun(of: ch, width: width, from: i + width) {
                let inner = MarkdownInline.parse(String(c[(i + width)..<close]))
                flush()
                switch width {
                case 1: out.append(.emphasis(inner))
                case 2: out.append(.strong(inner))
                default: out.append(.strong([.emphasis(inner)]))
                }
                return close + width
            }
            buffer += String(repeating: ch, count: n)
            return i + n
        }

        /// The start of a closing run of exactly `width` delimiters.
        func closingRun(of ch: Character, width: Int, from start: Int) -> Int? {
            var j = start
            while j < c.count {
                if c[j] == "\\" { j += 2; continue }
                if c[j] == "`", let span = InlineScanner.codeSpan(c, at: j) { j = span.end; continue }
                if c[j] == "$", let m = InlineScanner.math(c, at: j) { j = m.end; continue }
                if c[j] == ch {
                    var m = 0
                    while j + m < c.count, c[j + m] == ch { m += 1 }
                    let prev = c[j - 1]
                    let next: Character? = j + m < c.count ? c[j + m] : nil
                    let intraword = ch == "_" && next != nil && (next!.isLetter || next!.isNumber)
                    if m == width, !prev.isWhitespace, !intraword, j > start { return j }
                    if width == 1, m == 2, let inner = closingRun(of: ch, width: 2, from: j + 2) {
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
    }
}

enum HTMLAttribute {
    /// The value of an attribute inside the text of a tag.
    static func value(_ name: String, in tag: String) -> String? {
        let lower = tag.lowercased()
        var searchFrom = lower.startIndex
        while let r = lower.range(of: name + "=", range: searchFrom..<lower.endIndex) {
            let precededOK = r.lowerBound == lower.startIndex || lower[lower.index(before: r.lowerBound)].isWhitespace
            if precededOK {
                let rest = tag[r.upperBound...]
                if let quote = rest.first, quote == "\"" || quote == "'" {
                    let body = rest.dropFirst()
                    if let end = body.firstIndex(of: quote) { return String(body[..<end]) }
                }
                return String(rest.prefix(while: { !$0.isWhitespace && $0 != ">" }))
            }
            searchFrom = r.upperBound
        }
        return nil
    }
}

// MARK: - Block parser

public enum MarkdownParser {
    /// Everything a cell shows: Markdown, the HTML written in it, reference
    /// links and footnotes.
    public static func parse(_ text: String) -> [MDBlock] {
        var source = lines(of: text)
        let references = MDReferences()
        extractDefinitions(&source, into: references)
        let outer = MDReferences.current
        MDReferences.current = references
        defer { MDReferences.current = outer }

        var blocks = HTMLConverter.resolve(parseLines(source).map { $0.block })
        // Footnotes, numbered in the order the text mentions them; a footnote
        // may mention another one.
        var notes: [MDFootnote] = []
        var done = Set<String>()
        var index = 0
        while index < references.order.count {
            let label = references.order[index]
            index += 1
            guard let body = references.footnotes[label], done.insert(label).inserted else { continue }
            let content = HTMLConverter.resolve(parseLines(lines(of: body)).map { $0.block })
            notes.append(MDFootnote(label: label, number: index, blocks: content))
        }
        for label in references.footnotes.keys.sorted() where !done.contains(label) {
            guard let body = references.footnotes[label] else { continue }
            let number = references.number(for: label)
            notes.append(MDFootnote(label: label, number: number,
                                    blocks: HTMLConverter.resolve(parseLines(lines(of: body)).map { $0.block })))
        }
        if !notes.isEmpty { blocks.append(.footnotes(notes.sorted { $0.number < $1.number })) }
        return blocks
    }

    /// Take `[label]: url` and `[^label]: text` lines out of the text (they
    /// become empty lines) and remember what they define.
    static func extractDefinitions(_ lines: inout [String], into references: MDReferences) {
        var inFence: (char: Character, count: Int)? = nil
        var previousBlank = true
        var i = 0
        while i < lines.count {
            let line = lines[i]
            if let open = inFence {
                if let closing = fence(line), closing.char == open.char, closing.count >= open.count, closing.info.isEmpty {
                    inFence = nil
                }
                previousBlank = false
                i += 1
                continue
            }
            if let f = fence(line) {
                inFence = (f.char, f.count)
                previousBlank = false
                i += 1
                continue
            }
            guard indent(of: line) <= 3 else {
                previousBlank = false
                i += 1
                continue
            }
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("[^"), let close = t.range(of: "]:") {
                let label = String(t[t.index(t.startIndex, offsetBy: 2)..<close.lowerBound])
                if !label.isEmpty, !label.contains(where: { $0.isWhitespace || $0 == "[" || $0 == "]" }) {
                    var body = [String(t[close.upperBound...]).trimmingCharacters(in: .whitespaces)]
                    lines[i] = ""
                    i += 1
                    // The lines of the same paragraph, and indented paragraphs after it.
                    while i < lines.count {
                        let next = lines[i]
                        let nextTrimmed = next.trimmingCharacters(in: .whitespaces)
                        if isBlank(next) {
                            guard i + 1 < lines.count, !isBlank(lines[i + 1]), indent(of: lines[i + 1]) >= 4 else { break }
                            body.append("")
                        } else if nextTrimmed.hasPrefix("[^") && nextTrimmed.contains("]:") {
                            break
                        } else if indent(of: next) >= 4 {
                            body.append(String(next.dropFirst(min(4, next.count))))
                        } else if body.last?.isEmpty == false, !interruptsParagraph(next) {
                            body.append(nextTrimmed)
                        } else {
                            break
                        }
                        lines[i] = ""
                        i += 1
                    }
                    references.footnotes[MDReferences.normalize(label)] = body.joined(separator: "\n")
                    previousBlank = true
                    continue
                }
            }
            if previousBlank, t.hasPrefix("["), !t.hasPrefix("[^"), let close = t.range(of: "]:") {
                let label = String(t[t.index(after: t.startIndex)..<close.lowerBound])
                var rest = String(t[close.upperBound...]).trimmingCharacters(in: .whitespaces)
                if !label.isEmpty, !label.contains("["), !label.contains("]"), !rest.isEmpty {
                    var url = ""
                    if rest.hasPrefix("<"), let end = rest.firstIndex(of: ">") {
                        url = String(rest[rest.index(after: rest.startIndex)..<end])
                        rest = String(rest[rest.index(after: end)...]).trimmingCharacters(in: .whitespaces)
                    } else {
                        url = String(rest.prefix(while: { !$0.isWhitespace }))
                        rest = String(rest.dropFirst(url.count)).trimmingCharacters(in: .whitespaces)
                    }
                    let titled = rest.isEmpty
                        || (rest.count >= 2 && ((rest.hasPrefix("\"") && rest.hasSuffix("\""))
                            || (rest.hasPrefix("'") && rest.hasSuffix("'")) || (rest.hasPrefix("(") && rest.hasSuffix(")"))))
                    if !url.isEmpty, titled {
                        let key = MDReferences.normalize(label)
                        if references.links[key] == nil { references.links[key] = url }
                        lines[i] = ""
                        // The next line may be another definition.
                        previousBlank = true
                        i += 1
                        continue
                    }
                }
            }
            previousBlank = isBlank(line)
            i += 1
        }
    }

    public static func lines(of text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
    }

    public static func parseSpans(_ text: String) -> [MDBlockSpan] {
        parseLines(lines(of: text))
    }

    static let mathEnvironments: Set<String> = [
        "equation", "equation*", "align", "align*", "gather", "gather*", "multline", "multline*",
        "eqnarray", "eqnarray*", "alignat", "alignat*",
    ]

    static let blockTags: Set<String> = [
        "div", "p", "table", "ul", "ol", "pre", "blockquote", "center", "details", "summary", "h1", "h2", "h3",
        "h4", "h5", "h6", "hr", "img", "br", "figure", "iframe", "video", "audio", "style", "script", "section",
        "article", "header", "footer", "nav", "form", "dl", "font", "a", "span", "sub", "sup", "b", "i", "u",
    ]

    static func indent(of line: String) -> Int {
        var n = 0
        for ch in line {
            if ch == " " { n += 1 } else if ch == "\t" { n += 4 } else { break }
        }
        return n
    }

    static func isBlank(_ line: String) -> Bool {
        line.allSatisfy { $0 == " " || $0 == "\t" }
    }

    static func headingLevel(_ line: String) -> Int? {
        guard indent(of: line) <= 3 else { return nil }
        let t = line.drop(while: { $0 == " " })
        let hashes = t.prefix(while: { $0 == "#" }).count
        guard hashes >= 1, hashes <= 6 else { return nil }
        let rest = t.dropFirst(hashes)
        return rest.isEmpty || rest.first == " " || rest.first == "\t" ? hashes : nil
    }

    static func isThematicBreak(_ line: String) -> Bool {
        guard indent(of: line) <= 3 else { return false }
        let t = line.filter { $0 != " " && $0 != "\t" }
        guard t.count >= 3, let first = t.first, first == "-" || first == "*" || first == "_" else { return false }
        return t.allSatisfy { $0 == first }
    }

    static func fence(_ line: String) -> (char: Character, count: Int, info: String)? {
        guard indent(of: line) <= 3 else { return nil }
        let t = line.drop(while: { $0 == " " })
        guard let first = t.first, first == "`" || first == "~" else { return nil }
        let count = t.prefix(while: { $0 == first }).count
        guard count >= 3 else { return nil }
        let info = t.dropFirst(count).trimmingCharacters(in: .whitespaces)
        if first == "`", info.contains("`") { return nil }
        return (first, count, info)
    }

    /// A list marker: its indent, whether it is ordered, its number and the
    /// column where the content of the item starts.
    static func listMarker(_ line: String) -> (indent: Int, ordered: Bool, number: Int, content: Int)? {
        let ind = indent(of: line)
        let t = Array(line.drop(while: { $0 == " " || $0 == "\t" }))
        guard let first = t.first else { return nil }
        var markerWidth = 0
        var ordered = false
        var number = 1
        if first == "-" || first == "*" || first == "+" {
            markerWidth = 1
        } else if first.isASCII, first.isNumber {
            var digits = 0
            while digits < t.count, t[digits].isASCII, t[digits].isNumber { digits += 1 }
            guard digits <= 9, digits < t.count, t[digits] == "." || t[digits] == ")" else { return nil }
            markerWidth = digits + 1
            ordered = true
            number = Int(String(t[0..<digits])) ?? 1
        } else {
            return nil
        }
        if markerWidth == t.count { return (ind, ordered, number, ind + markerWidth + 1) }
        guard t[markerWidth] == " " || t[markerWidth] == "\t" else { return nil }
        var spaces = 0
        while markerWidth + spaces < t.count, t[markerWidth + spaces] == " " { spaces += 1 }
        if spaces > 4 || markerWidth + spaces == t.count { spaces = 1 }
        return (ind, ordered, number, ind + markerWidth + max(spaces, 1))
    }

    static func isTableDelimiter(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.contains("-"), t.contains("|") else { return false }
        for cell in splitTableRow(t) {
            let cellText = cell.trimmingCharacters(in: .whitespaces)
            guard !cellText.isEmpty else { return false }
            let core = cellText.drop(while: { $0 == ":" }).reversed().drop(while: { $0 == ":" })
            guard !core.isEmpty, core.allSatisfy({ $0 == "-" }) else { return false }
        }
        return true
    }

    static func splitTableRow(_ line: String) -> [String] {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|"), !t.hasSuffix("\\|") { t.removeLast() }
        var cells: [String] = []
        var current = ""
        let c = Array(t)
        var i = 0
        while i < c.count {
            if c[i] == "\\", i + 1 < c.count, c[i + 1] == "|" { current.append("|"); i += 2; continue }
            if c[i] == "`", let span = InlineScanner.codeSpan(c, at: i) {
                current += String(c[i..<span.end]); i = span.end; continue
            }
            if c[i] == "$", let m = InlineScanner.math(c, at: i) {
                current += String(c[i..<m.end]); i = m.end; continue
            }
            if c[i] == "|" { cells.append(current); current = ""; i += 1; continue }
            current.append(c[i])
            i += 1
        }
        cells.append(current)
        return cells
    }

    static func htmlBlockStart(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("<") else { return false }
        if t.hasPrefix("<!--") { return true }
        let body = t.dropFirst().drop(while: { $0 == "/" })
        let name = body.prefix(while: { $0.isLetter || $0.isNumber }).lowercased()
        guard !name.isEmpty else { return false }
        // Inline tags only start a block when the tag stands alone on its line.
        let inlineTags: Set<String> = ["span", "a", "b", "i", "u", "sub", "sup", "font", "img", "br"]
        if inlineTags.contains(name) {
            guard let close = t.firstIndex(of: ">") else { return false }
            return t[t.index(after: close)...].allSatisfy { $0 == " " }
        }
        return blockTags.contains(name)
    }

    static func mathEnvironment(_ line: String) -> String? {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("\\begin{"), let close = t.firstIndex(of: "}") else { return nil }
        let name = String(t[t.index(t.startIndex, offsetBy: 7)..<close])
        return mathEnvironments.contains(name) ? name : nil
    }

    /// Whether a line ends the paragraph before it.
    static func interruptsParagraph(_ line: String) -> Bool {
        if isBlank(line) || headingLevel(line) != nil || fence(line) != nil || isThematicBreak(line) { return true }
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix(">") || t.hasPrefix("$$") || t.hasPrefix("\\[") || mathEnvironment(line) != nil { return true }
        if let marker = listMarker(line), marker.indent <= 3, !marker.ordered || marker.number == 1 {
            return line.count > marker.content
        }
        if t.hasPrefix("<"), htmlBlockStart(line) {
            let name = t.dropFirst().drop(while: { $0 == "/" }).prefix(while: { $0.isLetter || $0.isNumber }).lowercased()
            return ["div", "p", "table", "ul", "ol", "pre", "blockquote", "center", "details", "hr"].contains(name)
        }
        return false
    }

    static func parseLines(_ lines: [String]) -> [MDBlockSpan] {
        var spans: [MDBlockSpan] = []
        var i = 0
        let n = lines.count
        while i < n {
            let line = lines[i]
            if isBlank(line) { i += 1; continue }
            let start = i
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if let f = fence(line) {
                var code: [String] = []
                i += 1
                while i < n {
                    if let closing = fence(lines[i]), closing.char == f.char, closing.count >= f.count, closing.info.isEmpty {
                        i += 1
                        break
                    }
                    code.append(lines[i])
                    i += 1
                }
                let language = f.info.split(separator: " ").first.map(String.init) ?? ""
                spans.append(MDBlockSpan(block: .codeBlock(language: language, code: code.joined(separator: "\n")),
                                         startLine: start, endLine: i))
                continue
            }

            if trimmed.hasPrefix("$$") || trimmed.hasPrefix("\\[") {
                let open = trimmed.hasPrefix("$$") ? "$$" : "\\["
                let close = open == "$$" ? "$$" : "\\]"
                var body = String(trimmed.dropFirst(2))
                var closed = false
                if let r = body.range(of: close) {
                    let tail = body[r.upperBound...].trimmingCharacters(in: .whitespaces)
                    if tail.isEmpty || tail == "." || tail == "," {
                        body = String(body[..<r.lowerBound])
                        closed = true
                        i += 1
                    }
                }
                if !closed, body.range(of: close) == nil {
                    var parts = [body]
                    i += 1
                    while i < n {
                        if let r = lines[i].range(of: close) {
                            parts.append(String(lines[i][..<r.lowerBound]))
                            i += 1
                            closed = true
                            break
                        }
                        parts.append(lines[i])
                        i += 1
                    }
                    body = parts.joined(separator: "\n")
                }
                if closed {
                    spans.append(MDBlockSpan(block: .mathBlock(body.trimmingCharacters(in: .whitespacesAndNewlines)),
                                             startLine: start, endLine: i))
                    continue
                }
                i = start
            }

            if let env = mathEnvironment(line) {
                var parts: [String] = []
                var closed = false
                var j = i
                while j < n {
                    parts.append(lines[j])
                    j += 1
                    if parts.last!.contains("\\end{\(env)}") { closed = true; break }
                }
                if closed {
                    i = j
                    spans.append(MDBlockSpan(block: .mathBlock(parts.joined(separator: "\n")), startLine: start, endLine: i))
                    continue
                }
            }

            if let level = headingLevel(line) {
                var text = String(line.drop(while: { $0 == " " }).dropFirst(level)).trimmingCharacters(in: .whitespaces)
                while text.hasSuffix("#") { text.removeLast() }
                text = text.trimmingCharacters(in: .whitespaces)
                i += 1
                spans.append(MDBlockSpan(block: .heading(level: level, inlines: MarkdownInline.parse(text)),
                                         startLine: start, endLine: i))
                continue
            }

            if isThematicBreak(line) {
                i += 1
                spans.append(MDBlockSpan(block: .thematicBreak, startLine: start, endLine: i))
                continue
            }

            if trimmed.hasPrefix(">"), indent(of: line) <= 3 {
                var inner: [String] = []
                while i < n {
                    let t = lines[i].drop(while: { $0 == " " })
                    if t.hasPrefix(">") {
                        var rest = t.dropFirst()
                        if rest.hasPrefix(" ") { rest = rest.dropFirst() }
                        inner.append(String(rest))
                    } else if !isBlank(lines[i]), !interruptsParagraph(lines[i]), !(inner.last.map(isBlank) ?? true) {
                        inner.append(lines[i])
                    } else {
                        break
                    }
                    i += 1
                }
                spans.append(MDBlockSpan(block: .blockquote(parseLines(inner).map { $0.block }),
                                         startLine: start, endLine: i))
                continue
            }

            if let marker = listMarker(line), marker.indent <= 3 {
                var items: [MDListItem] = []
                var itemLines: [String] = []
                var contentColumn = marker.content
                func closeItem() {
                    while let last = itemLines.last, isBlank(last) { itemLines.removeLast() }
                    guard !itemLines.isEmpty else { return }
                    var checked: Bool? = nil
                    let first = itemLines[0]
                    for (box, value) in [("[ ] ", false), ("[x] ", true), ("[X] ", true)] where first.hasPrefix(box) {
                        checked = value
                        itemLines[0] = String(first.dropFirst(4))
                    }
                    items.append(MDListItem(blocks: parseLines(itemLines).map { $0.block }, checked: checked))
                    itemLines = []
                }
                func strip(_ l: String, columns: Int) -> String {
                    var removed = 0
                    var rest = Substring(l)
                    while removed < columns, let ch = rest.first, ch == " " || ch == "\t" {
                        removed += ch == "\t" ? 4 : 1
                        rest = rest.dropFirst()
                    }
                    return String(rest)
                }
                while i < n {
                    let l = lines[i]
                    if isBlank(l) {
                        // A blank line stays in the list only if the list goes on after it.
                        var k = i + 1
                        while k < n, isBlank(lines[k]) { k += 1 }
                        if k < n, indent(of: lines[k]) >= contentColumn
                            || (listMarker(lines[k]).map { $0.indent <= 3 && $0.ordered == marker.ordered } ?? false) {
                            itemLines.append("")
                            i += 1
                            continue
                        }
                        break
                    }
                    if let m = listMarker(l), m.indent < contentColumn, m.indent <= 3 + marker.indent,
                       m.ordered == marker.ordered, !(isThematicBreak(l)) {
                        closeItem()
                        contentColumn = m.content
                        let chars = Array(l)
                        var col = 0
                        var idx = 0
                        while idx < chars.count, col < m.content {
                            col += chars[idx] == "\t" ? 4 : 1
                            idx += 1
                        }
                        itemLines.append(String(chars[min(idx, chars.count)...]))
                        i += 1
                        continue
                    }
                    if indent(of: l) >= contentColumn {
                        itemLines.append(strip(l, columns: contentColumn))
                        i += 1
                        continue
                    }
                    if !itemLines.isEmpty, !(itemLines.last.map(isBlank) ?? true), !interruptsParagraph(l) {
                        itemLines.append(l.trimmingCharacters(in: .whitespaces))
                        i += 1
                        continue
                    }
                    break
                }
                closeItem()
                spans.append(MDBlockSpan(block: .list(ordered: marker.ordered, start: marker.number, items: items),
                                         startLine: start, endLine: i))
                continue
            }

            if line.contains("|"), i + 1 < n, isTableDelimiter(lines[i + 1]) {
                let header = splitTableRow(line).map { MarkdownInline.parse($0.trimmingCharacters(in: .whitespaces)) }
                let alignments: [MDAlign] = splitTableRow(lines[i + 1]).map { cell in
                    let t = cell.trimmingCharacters(in: .whitespaces)
                    switch (t.hasPrefix(":"), t.hasSuffix(":")) {
                    case (true, true): return .center
                    case (true, false): return .left
                    case (false, true): return .right
                    default: return .natural
                    }
                }
                i += 2
                var rows: [[[MDInline]]] = []
                while i < n, !isBlank(lines[i]), lines[i].contains("|") {
                    var cells = splitTableRow(lines[i]).map { MarkdownInline.parse($0.trimmingCharacters(in: .whitespaces)) }
                    while cells.count < header.count { cells.append([]) }
                    rows.append(Array(cells.prefix(header.count)))
                    i += 1
                }
                spans.append(MDBlockSpan(block: .table(header: header, alignments: alignments, rows: rows),
                                         startLine: start, endLine: i))
                continue
            }

            if htmlBlockStart(line) {
                var html: [String] = []
                while i < n, !isBlank(lines[i]) {
                    html.append(lines[i])
                    i += 1
                }
                spans.append(MDBlockSpan(block: .html(html.joined(separator: "\n")), startLine: start, endLine: i))
                continue
            }

            if indent(of: line) >= 4 {
                var code: [String] = []
                while i < n, isBlank(lines[i]) || indent(of: lines[i]) >= 4 {
                    code.append(String(lines[i].dropFirst(min(4, lines[i].count))))
                    i += 1
                }
                while let last = code.last, isBlank(last) { code.removeLast(); i -= 1 }
                spans.append(MDBlockSpan(block: .codeBlock(language: "", code: code.joined(separator: "\n")),
                                         startLine: start, endLine: i))
                continue
            }

            // Paragraph, or a heading underlined with = or -.
            var para: [String] = [String(line.drop(while: { $0 == " " || $0 == "\t" }))]
            i += 1
            var setext: Int? = nil
            while i < n {
                let l = lines[i]
                let t = l.trimmingCharacters(in: .whitespaces)
                if !t.isEmpty, t.allSatisfy({ $0 == "=" }) { setext = 1; i += 1; break }
                if t.count >= 2, t.allSatisfy({ $0 == "-" }) { setext = 2; i += 1; break }
                if interruptsParagraph(l) { break }
                if l.contains("|"), i + 1 < n, isTableDelimiter(lines[i + 1]) { break }
                para.append(String(l.drop(while: { $0 == " " || $0 == "\t" })))
                i += 1
            }
            var paragraphText = para.joined(separator: "\n")
            while paragraphText.hasSuffix(" ") { paragraphText.removeLast() }
            let inlines = MarkdownInline.parse(paragraphText)
            if let level = setext {
                spans.append(MDBlockSpan(block: .heading(level: level, inlines: inlines), startLine: start, endLine: i))
            } else {
                spans.append(MDBlockSpan(block: .paragraph(inlines), startLine: start, endLine: i))
            }
        }
        return spans
    }
}

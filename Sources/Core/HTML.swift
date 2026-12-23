import Foundation

// MARK: - A small, forgiving HTML reader

/// A piece of HTML: text, or an element with attributes and children.
public indirect enum HTMLNode: Equatable {
    case text(String)
    case element(name: String, attributes: [String: String], children: [HTMLNode])
}

/// Reads the HTML people write inside Markdown. It never fails: tags which are
/// not closed are closed where their parent ends, and unknown closing tags are skipped.
public enum HTMLParser {
    static let voidElements: Set<String> = [
        "br", "hr", "img", "input", "meta", "link", "source", "wbr", "col", "area", "base", "embed", "track",
    ]
    static let rawTextElements: Set<String> = ["script", "style"]
    static let blockElements: Set<String> = [
        "p", "div", "ul", "ol", "table", "pre", "blockquote", "h1", "h2", "h3", "h4", "h5", "h6", "hr", "center",
        "details", "section", "article", "figure", "header", "footer", "dl",
    ]

    static let entities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}", "copy": "©", "reg": "®",
        "trade": "™", "hellip": "…", "mdash": "—", "ndash": "–", "lsquo": "‘", "rsquo": "’", "ldquo": "“",
        "rdquo": "”", "laquo": "«", "raquo": "»", "times": "×", "divide": "÷", "deg": "°", "plusmn": "±",
        "micro": "µ", "middot": "·", "bull": "•", "larr": "←", "rarr": "→", "uarr": "↑", "darr": "↓",
        "harr": "↔", "le": "≤", "ge": "≥", "ne": "≠", "infin": "∞", "euro": "€", "pound": "£", "sect": "§",
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε", "theta": "θ", "lambda": "λ",
        "mu": "μ", "pi": "π", "sigma": "σ", "tau": "τ", "phi": "φ", "omega": "ω", "Delta": "Δ", "Sigma": "Σ",
        "Omega": "Ω", "check": "✓", "cross": "✗", "thinsp": "\u{2009}", "ensp": "\u{2002}", "emsp": "\u{2003}",
        "shy": "", "zwnj": "\u{200C}", "zwj": "\u{200D}", "lrm": "\u{200E}", "rlm": "\u{200F}",
    ]

    public static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let c = Array(text)
        var out = ""
        var i = 0
        while i < c.count {
            if c[i] == "&", let end = c[i...].prefix(12).firstIndex(of: ";"), end > i + 1 {
                let name = String(c[(i + 1)..<end])
                if name.hasPrefix("#") {
                    let digits = name.dropFirst()
                    let value = digits.hasPrefix("x") || digits.hasPrefix("X")
                        ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
                    if let value, let scalar = Unicode.Scalar(value) {
                        out.unicodeScalars.append(scalar)
                        i = end + 1
                        continue
                    }
                } else if let value = entities[name] {
                    out += value
                    i = end + 1
                    continue
                }
            }
            out.append(c[i])
            i += 1
        }
        return out
    }

    /// The attributes written inside a tag (the text between `<` and `>`).
    public static func attributes(of tag: String) -> [String: String] {
        let c = Array(tag)
        var i = 0
        // Skip the name.
        while i < c.count, !c[i].isWhitespace { i += 1 }
        var result: [String: String] = [:]
        while i < c.count {
            while i < c.count, c[i].isWhitespace || c[i] == "/" { i += 1 }
            var name = ""
            while i < c.count, !c[i].isWhitespace, c[i] != "=", c[i] != "/" { name.append(c[i]); i += 1 }
            while i < c.count, c[i].isWhitespace { i += 1 }
            var value = ""
            if i < c.count, c[i] == "=" {
                i += 1
                while i < c.count, c[i].isWhitespace { i += 1 }
                if i < c.count, c[i] == "\"" || c[i] == "'" {
                    let quote = c[i]
                    i += 1
                    while i < c.count, c[i] != quote { value.append(c[i]); i += 1 }
                    i += 1
                } else {
                    while i < c.count, !c[i].isWhitespace { value.append(c[i]); i += 1 }
                }
            }
            if !name.isEmpty { result[name.lowercased()] = decodeEntities(value) }
        }
        return result
    }

    private final class Open {
        let name: String
        let attributes: [String: String]
        var children: [HTMLNode] = []
        init(name: String, attributes: [String: String]) {
            self.name = name
            self.attributes = attributes
        }
        var node: HTMLNode { .element(name: name, attributes: attributes, children: children) }
    }

    public static func parse(_ html: String) -> [HTMLNode] {
        let c = Array(html)
        let root = Open(name: "", attributes: [:])
        var stack: [Open] = [root]

        func close(count: Int) {
            for _ in 0..<count where stack.count > 1 {
                let done = stack.removeLast()
                stack[stack.count - 1].children.append(done.node)
            }
        }
        /// Close open elements down to (and including) the nearest one named in `names`,
        /// but never past an element named in `limits`.
        func closeNearest(_ names: Set<String>, within limits: Set<String>) {
            var depth = 0
            for open in stack.reversed() {
                if limits.contains(open.name) || open.name.isEmpty { return }
                depth += 1
                if names.contains(open.name) {
                    close(count: depth)
                    return
                }
            }
        }
        func addText(_ text: String) {
            guard !text.isEmpty else { return }
            stack[stack.count - 1].children.append(.text(decodeEntities(text)))
        }

        var i = 0
        var text = ""
        while i < c.count {
            guard c[i] == "<" else {
                text.append(c[i])
                i += 1
                continue
            }
            // Comments and declarations.
            if i + 3 < c.count, c[i + 1] == "!", c[i + 2] == "-", c[i + 3] == "-" {
                var j = i + 4
                while j + 2 < c.count, !(c[j] == "-" && c[j + 1] == "-" && c[j + 2] == ">") { j += 1 }
                i = min(j + 3, c.count)
                continue
            }
            if i + 1 < c.count, c[i + 1] == "!" || c[i + 1] == "?" {
                i = (c[i...].firstIndex(of: ">") ?? c.count - 1) + 1
                continue
            }
            let isClosing = i + 1 < c.count && c[i + 1] == "/"
            let nameStart = i + (isClosing ? 2 : 1)
            guard nameStart < c.count, c[nameStart].isLetter else {
                text.append("<")
                i += 1
                continue
            }
            // The end of the tag, minding quotes.
            var j = nameStart
            var quote: Character? = nil
            while j < c.count {
                if let q = quote {
                    if c[j] == q { quote = nil }
                } else if c[j] == "\"" || c[j] == "'" {
                    quote = c[j]
                } else if c[j] == ">" {
                    break
                }
                j += 1
            }
            guard j < c.count else {
                text.append("<")
                i += 1
                continue
            }
            let inner = String(c[nameStart..<j])
            let name = String(inner.prefix(while: { $0.isLetter || $0.isNumber || $0 == "-" })).lowercased()
            addText(text)
            text = ""
            i = j + 1
            if isClosing {
                if let index = stack.lastIndex(where: { $0.name == name }), index > 0 {
                    close(count: stack.count - index)
                }
                continue
            }
            // Elements which end the one before them.
            if blockElements.contains(name) { closeNearest(["p"], within: ["div", "td", "th", "li", "blockquote", "details", "section", "article", "center", "table"]) }
            if name == "li" { closeNearest(["li"], within: ["ul", "ol"]) }
            if name == "tr" { closeNearest(["tr"], within: ["table"]) }
            if name == "td" || name == "th" { closeNearest(["td", "th"], within: ["tr", "table"]) }
            if name == "dt" || name == "dd" { closeNearest(["dt", "dd"], within: ["dl"]) }
            if name == "option" { closeNearest(["option"], within: ["select"]) }

            let element = Open(name: name, attributes: attributes(of: inner))
            if voidElements.contains(name) || inner.hasSuffix("/") {
                stack[stack.count - 1].children.append(element.node)
            } else if rawTextElements.contains(name) {
                // Skip to the closing tag; the content is never shown.
                let closing = Array("</" + name)
                var k = i
                while k < c.count {
                    if c[k] == "<", k + closing.count <= c.count,
                       String(c[k..<(k + closing.count)]).lowercased() == String(closing) { break }
                    k += 1
                }
                i = k < c.count ? (c[k...].firstIndex(of: ">") ?? c.count - 1) + 1 : c.count
            } else {
                stack.append(element)
            }
        }
        addText(text)
        close(count: stack.count - 1)
        return root.children
    }

    /// All the text inside nodes, as written.
    public static func textContent(_ nodes: [HTMLNode]) -> String {
        var out = ""
        for node in nodes {
            switch node {
            case .text(let text): out += text
            case .element(let name, _, let children):
                if name == "br" { out += "\n" }
                out += textContent(children)
            }
        }
        return out
    }
}

// MARK: - CSS values

public enum CSS {
    /// The declarations of a `style` attribute.
    public static func declarations(_ style: String?) -> [String: String] {
        guard let style else { return [:] }
        var result: [String: String] = [:]
        for part in style.split(separator: ";") {
            guard let colon = part.firstIndex(of: ":") else { continue }
            let name = part[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = part[part.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !name.isEmpty, !value.isEmpty { result[name] = value.replacingOccurrences(of: "!important", with: "").trimmingCharacters(in: .whitespaces) }
        }
        return result
    }

    static let namedColors: [String: Int] = [
        "black": 0x000000, "white": 0xFFFFFF, "red": 0xFF0000, "green": 0x008000, "blue": 0x0000FF,
        "yellow": 0xFFFF00, "orange": 0xFFA500, "purple": 0x800080, "gray": 0x808080, "grey": 0x808080,
        "silver": 0xC0C0C0, "maroon": 0x800000, "olive": 0x808000, "lime": 0x00FF00, "aqua": 0x00FFFF,
        "cyan": 0x00FFFF, "teal": 0x008080, "navy": 0x000080, "fuchsia": 0xFF00FF, "magenta": 0xFF00FF,
        "pink": 0xFFC0CB, "brown": 0xA52A2A, "gold": 0xFFD700, "crimson": 0xDC143C, "tomato": 0xFF6347,
        "coral": 0xFF7F50, "salmon": 0xFA8072, "indigo": 0x4B0082, "violet": 0xEE82EE, "darkred": 0x8B0000,
        "darkgreen": 0x006400, "darkblue": 0x00008B, "darkorange": 0xFF8C00, "darkgray": 0xA9A9A9,
        "darkgrey": 0xA9A9A9, "lightgray": 0xD3D3D3, "lightgrey": 0xD3D3D3, "lightblue": 0xADD8E6,
        "lightgreen": 0x90EE90, "lightyellow": 0xFFFFE0, "lightpink": 0xFFB6C1, "skyblue": 0x87CEEB,
        "steelblue": 0x4682B4, "royalblue": 0x4169E1, "dodgerblue": 0x1E90FF, "firebrick": 0xB22222,
        "forestgreen": 0x228B22, "seagreen": 0x2E8B57, "limegreen": 0x32CD32, "turquoise": 0x40E0D0,
        "khaki": 0xF0E68C, "beige": 0xF5F5DC, "ivory": 0xFFFFF0, "lavender": 0xE6E6FA, "plum": 0xDDA0DD,
        "orchid": 0xDA70D6, "chocolate": 0xD2691E, "tan": 0xD2B48C, "slategray": 0x708090, "dimgray": 0x696969,
        "whitesmoke": 0xF5F5F5, "aliceblue": 0xF0F8FF, "mediumblue": 0x0000CD, "deeppink": 0xFF1493,
        "hotpink": 0xFF69B4, "orangered": 0xFF4500, "yellowgreen": 0x9ACD32, "midnightblue": 0x191970,
    ]

    /// Red, green, blue and alpha between 0 and 1.
    public static func color(_ value: String?) -> (red: Double, green: Double, blue: Double, alpha: Double)? {
        guard let raw = value?.trimmingCharacters(in: .whitespaces).lowercased(), !raw.isEmpty else { return nil }
        func parts(_ hex: Int) -> (Double, Double, Double, Double) {
            (Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255, 1)
        }
        if let named = namedColors[raw] { return parts(named) }
        if raw.hasPrefix("#") {
            var hex = String(raw.dropFirst())
            if hex.count == 3 || hex.count == 4 { hex = hex.map { "\($0)\($0)" }.joined() }
            guard hex.count == 6 || hex.count == 8, let number = UInt64(hex, radix: 16) else { return nil }
            if hex.count == 8 {
                return (Double((number >> 24) & 0xFF) / 255, Double((number >> 16) & 0xFF) / 255,
                        Double((number >> 8) & 0xFF) / 255, Double(number & 0xFF) / 255)
            }
            return parts(Int(number))
        }
        if raw.hasPrefix("rgb"), let open = raw.firstIndex(of: "("), let close = raw.lastIndex(of: ")") {
            let numbers = raw[raw.index(after: open)..<close]
                .split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" })
                .map { String($0) }
            guard numbers.count >= 3 else { return nil }
            func channel(_ text: String) -> Double? {
                if text.hasSuffix("%") { return Double(text.dropLast()).map { $0 / 100 } }
                return Double(text).map { $0 / 255 }
            }
            guard let r = channel(numbers[0]), let g = channel(numbers[1]), let b = channel(numbers[2]) else { return nil }
            var alpha = 1.0
            if numbers.count >= 4 {
                alpha = numbers[3].hasSuffix("%") ? (Double(numbers[3].dropLast()) ?? 100) / 100 : (Double(numbers[3]) ?? 1)
            }
            return (min(max(r, 0), 1), min(max(g, 0), 1), min(max(b, 0), 1), min(max(alpha, 0), 1))
        }
        return nil
    }

    /// A length in points: `120`, `120px`, `10em`. Percentages are not lengths.
    public static func length(_ value: String?) -> Double? {
        guard let raw = value?.trimmingCharacters(in: .whitespaces).lowercased(), !raw.isEmpty, !raw.hasSuffix("%") else { return nil }
        if raw.hasSuffix("px") { return Double(raw.dropLast(2)) }
        if raw.hasSuffix("pt") { return Double(raw.dropLast(2)).map { $0 * 4 / 3 } }
        if raw.hasSuffix("em") { return Double(raw.dropLast(2).replacingOccurrences(of: "r", with: "")).map { $0 * 16 } }
        return Double(raw)
    }
}

// MARK: - HTML to Markdown blocks

/// Turns HTML into the same blocks Markdown gives, so that both are drawn the same way.
public enum HTMLConverter {
    public static func blocks(from html: String) -> [MDBlock] {
        blocks(from: HTMLParser.parse(html))
    }

    static func blocks(from nodes: [HTMLNode]) -> [MDBlock] {
        var builder = Builder()
        builder.add(nodes)
        return builder.finish()
    }

    static let skipped: Set<String> = [
        "script", "style", "head", "title", "meta", "link", "template", "noscript", "svg", "canvas", "math",
        "select", "option", "input", "button", "textarea",
    ]
    static let containers: Set<String> = [
        "p", "div", "center", "section", "article", "header", "footer", "main", "aside", "nav", "figure",
        "figcaption", "details", "summary", "address", "fieldset", "form", "dl", "dt", "dd", "li", "body", "html",
        "tbody", "thead", "tfoot", "tr", "td", "th", "caption", "legend",
    ]

    /// The style of a block element, read from its name and attributes.
    static func blockStyle(_ name: String, _ attributes: [String: String]) -> MDBlockStyle {
        var style = MDBlockStyle()
        let css = CSS.declarations(attributes["style"])
        let dir = (attributes["dir"] ?? css["direction"] ?? "").lowercased()
        if dir == "rtl" { style.direction = .rightToLeft } else if dir == "ltr" { style.direction = .leftToRight }
        let align = (css["text-align"] ?? attributes["align"] ?? (name == "center" ? "center" : "")).lowercased()
        switch align {
        case "center": style.align = .center
        case "right", "end": style.align = .right
        case "left", "start": style.align = .left
        default: break
        }
        if let color = css["color"], CSS.color(color) != nil { style.color = color }
        if let background = css["background-color"] ?? css["background"], CSS.color(background) != nil {
            style.background = background
        }
        if attributes["hidden"] != nil || css["display"]?.lowercased() == "none" { style.hidden = true }
        return style
    }

    /// Wrap the blocks of an element in what the element asks for.
    static func wrap(_ name: String, _ attributes: [String: String], _ inner: [MDBlock]) -> [MDBlock] {
        var style = blockStyle(name, attributes)
        if style.hidden { return [] }
        var content = inner
        if name == "details" {
            style.isDetails = true
            style.open = attributes["open"] != nil
            if let first = content.first, case .container(let summary, let blocks) = first, summary.isSummary {
                content.removeFirst()
                if let block = blocks.first, case .paragraph(let inlines) = block { style.summary = inlines }
            }
            return [.container(style, content)]
        }
        if name == "summary" {
            style.isSummary = true
            return [.container(style, content)]
        }
        if name == "blockquote" { content = [.blockquote(content)] }
        if content.isEmpty { return [] }
        return style.isPlain ? content : [.container(style, content)]
    }

    /// The inline pieces an inline element stands for. Used for HTML blocks and
    /// for tags written in the middle of Markdown text.
    public static func inlineElement(_ name: String, _ attributes: [String: String], _ children: [MDInline]) -> [MDInline] {
        var result = children
        var style = MDStyle()
        switch name {
        case "b", "strong": result = [.strong(children)]
        case "i", "em", "cite", "var", "dfn": result = [.emphasis(children)]
        case "s", "del", "strike": result = [.strike(children)]
        case "code", "tt", "samp": result = [.code(MarkdownInline.plainText(children))]
        case "a":
            if let href = attributes["href"], !href.isEmpty { result = [.link(text: children, url: href)] }
        case "u", "ins": style.underline = true
        case "sup": style.superscript = true
        case "sub": style.subscript = true
        case "mark": style.highlight = true
        case "kbd": style.keyboard = true
        case "small": style.scale = 0.85
        case "big": style.scale = 1.2
        case "q": result = [.text("“")] + children + [.text("”")]
        default: break
        }
        let css = CSS.declarations(attributes["style"])
        if let color = css["color"] ?? (name == "font" ? attributes["color"] : nil), CSS.color(color) != nil {
            style.color = color
        }
        if let background = css["background-color"] ?? css["background"], CSS.color(background) != nil {
            style.background = background
        }
        if let decoration = css["text-decoration"]?.lowercased() ?? css["text-decoration-line"]?.lowercased() {
            if decoration.contains("underline") { style.underline = true }
            if decoration.contains("line-through") { result = [.strike(result)] }
        }
        if let weight = css["font-weight"]?.lowercased(), weight.hasPrefix("bold") || (Int(weight) ?? 0) >= 600 {
            result = [.strong(result)]
        }
        if css["font-style"]?.lowercased() == "italic" { result = [.emphasis(result)] }
        if let size = css["font-size"]?.lowercased() {
            if size.hasSuffix("%"), let percent = Double(size.dropLast()) { style.scale = percent / 100 }
            else if size.hasSuffix("em"), let em = Double(size.dropLast(2).replacingOccurrences(of: "r", with: "")) { style.scale = em }
            else if let points = CSS.length(size) { style.scale = points / 16 }
            else if size == "small" || size == "smaller" { style.scale = 0.85 }
            else if size == "large" || size == "larger" { style.scale = 1.2 }
            else if size == "x-large" { style.scale = 1.5 }
        }
        if css["display"]?.lowercased() == "none" { return [] }
        return style.isPlain ? result : [.styled(style, result)]
    }

    static func imageWidth(_ attributes: [String: String]) -> Double? {
        CSS.length(CSS.declarations(attributes["style"])["width"]) ?? CSS.length(attributes["width"])
    }

    static func collapse(_ text: String) -> String {
        var out = ""
        var space = false
        for ch in text {
            if ch == " " || ch == "\n" || ch == "\t" || ch == "\r" {
                space = true
            } else {
                if space { out.append(" ") }
                space = false
                out.append(ch)
            }
        }
        if space { out.append(" ") }
        return out
    }

    /// The inline content of nodes; block elements inside become line breaks.
    static func inlines(_ nodes: [HTMLNode]) -> [MDInline] {
        var out: [MDInline] = []
        func lineBreak() {
            if let last = out.last, last != .lineBreak { out.append(.lineBreak) }
        }
        for node in nodes {
            switch node {
            case .text(let text):
                let collapsed = collapse(text)
                if collapsed == " ", out.isEmpty || out.last == .lineBreak { continue }
                out.append(contentsOf: MarkdownInline.parse(collapsed, mathOnly: true))
            case .element(let name, let attributes, let children):
                if skipped.contains(name) { continue }
                switch name {
                case "br": out.append(.lineBreak)
                case "hr": lineBreak()
                case "img":
                    if let source = attributes["src"], !source.isEmpty {
                        out.append(.image(alt: attributes["alt"] ?? "", url: source, width: imageWidth(attributes)))
                    }
                case "iframe", "video", "audio", "embed", "object":
                    if let media = mediaLink(name, attributes, children) { out.append(media) }
                default:
                    let inner = inlines(children)
                    if containers.contains(name) || HTMLParser.blockElements.contains(name) {
                        if blockStyle(name, attributes).hidden { continue }
                        lineBreak()
                        out.append(contentsOf: inner)
                        lineBreak()
                    } else {
                        out.append(contentsOf: inlineElement(name, attributes, inner))
                    }
                }
            }
        }
        while out.last == .lineBreak { out.removeLast() }
        while out.first == .lineBreak { out.removeFirst() }
        return out
    }

    static func mediaLink(_ name: String, _ attributes: [String: String], _ children: [HTMLNode]) -> MDInline? {
        var source = attributes["src"] ?? attributes["data"] ?? ""
        if source.isEmpty {
            for child in children {
                if case .element("source", let attrs, _) = child, let src = attrs["src"] { source = src; break }
            }
        }
        guard !source.isEmpty else { return nil }
        let label = name == "audio" ? "Audio" : (name == "video" ? "Video" : "Embedded page")
        return .link(text: [.text("▶ \(label): \(source)")], url: source)
    }

    struct Builder {
        var blocks: [MDBlock] = []
        var run: [MDInline] = []

        mutating func flush() {
            while run.last == .lineBreak || run.last == .text(" ") { run.removeLast() }
            while run.first == .lineBreak || run.first == .text(" ") { run.removeFirst() }
            let hasContent = run.contains { item in
                if case .text(let text) = item { return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                return true
            }
            if hasContent { blocks.append(.paragraph(run)) }
            run = []
        }

        mutating func finish() -> [MDBlock] {
            flush()
            return blocks
        }

        mutating func add(_ nodes: [HTMLNode]) {
            for node in nodes {
                switch node {
                case .text(let text):
                    let collapsed = HTMLConverter.collapse(text)
                    if collapsed == " ", run.isEmpty { continue }
                    run.append(contentsOf: MarkdownInline.parse(collapsed, mathOnly: true))
                case .element(let name, let attributes, let children):
                    add(name, attributes, children)
                }
            }
        }

        mutating func add(_ name: String, _ attributes: [String: String], _ children: [HTMLNode]) {
            if HTMLConverter.skipped.contains(name) { return }
            switch name {
            case "br":
                run.append(.lineBreak)
            case "hr":
                flush()
                blocks.append(.thematicBreak)
            case "img":
                if let source = attributes["src"], !source.isEmpty {
                    run.append(.image(alt: attributes["alt"] ?? "", url: source,
                                      width: HTMLConverter.imageWidth(attributes)))
                }
            case "iframe", "video", "audio", "embed", "object":
                if let media = HTMLConverter.mediaLink(name, attributes, children) {
                    flush()
                    blocks.append(.paragraph([media]))
                }
            case "h1", "h2", "h3", "h4", "h5", "h6":
                flush()
                let level = Int(name.dropFirst()) ?? 1
                let heading = MDBlock.heading(level: level, inlines: HTMLConverter.inlines(children))
                blocks.append(contentsOf: HTMLConverter.wrap(name, attributes, [heading]))
            case "ul", "ol":
                flush()
                var items: [MDListItem] = []
                for child in children {
                    guard case .element(let childName, let childAttributes, let grandchildren) = child else { continue }
                    if childName == "li" {
                        if HTMLConverter.blockStyle(childName, childAttributes).hidden { continue }
                        var checked: Bool? = nil
                        var content = grandchildren
                        // A check box written as <input type="checkbox">.
                        if let first = content.first(where: { if case .text(let t) = $0 { return !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }; return true }),
                           case .element("input", let input, _) = first, input["type"]?.lowercased() == "checkbox" {
                            checked = input["checked"] != nil
                            content.removeAll { $0 == first }
                        }
                        items.append(MDListItem(blocks: HTMLConverter.blocks(from: content), checked: checked))
                    } else if childName == "ul" || childName == "ol", !items.isEmpty {
                        items[items.count - 1].blocks.append(contentsOf: HTMLConverter.blocks(from: [child]))
                    }
                }
                if !items.isEmpty {
                    let list = MDBlock.list(ordered: name == "ol", start: Int(attributes["start"] ?? "") ?? 1, items: items)
                    blocks.append(contentsOf: HTMLConverter.wrap(name, attributes, [list]))
                }
            case "pre":
                flush()
                var language = ""
                var content = children
                if children.count == 1, case .element("code", let code, let inner) = children[0] {
                    content = inner
                    let classes = (code["class"] ?? "").split(separator: " ")
                    if let marked = classes.first(where: { $0.hasPrefix("language-") }) { language = String(marked.dropFirst(9)) }
                }
                var code = HTMLParser.textContent(content)
                if code.hasPrefix("\n") { code.removeFirst() }
                while code.hasSuffix("\n") { code.removeLast() }
                blocks.append(.codeBlock(language: language, code: code))
            case "table":
                flush()
                if let table = HTMLConverter.table(children) {
                    blocks.append(contentsOf: HTMLConverter.wrap(name, attributes, [table]))
                }
            case "blockquote":
                flush()
                blocks.append(contentsOf: HTMLConverter.wrap(name, attributes, HTMLConverter.blocks(from: children)))
            default:
                if HTMLConverter.containers.contains(name) {
                    flush()
                    var inner = HTMLConverter.blocks(from: children)
                    if name == "dt" || name == "figcaption" || name == "caption" || name == "legend" {
                        inner = inner.map { block in
                            if case .paragraph(let inlines) = block {
                                return .paragraph(name == "dt" ? [.strong(inlines)] : [.emphasis(inlines)])
                            }
                            return block
                        }
                    }
                    blocks.append(contentsOf: HTMLConverter.wrap(name, attributes, inner))
                } else {
                    run.append(contentsOf: HTMLConverter.inlineElement(name, attributes, HTMLConverter.inlines(children)))
                }
            }
        }
    }

    static func table(_ children: [HTMLNode]) -> MDBlock? {
        struct Row {
            var cells: [[MDInline]] = []
            var aligns: [MDAlign] = []
            var isHeader = false
        }
        var rows: [Row] = []
        func collect(_ nodes: [HTMLNode], inHead: Bool) {
            for node in nodes {
                guard case .element(let name, _, let kids) = node else { continue }
                switch name {
                case "thead": collect(kids, inHead: true)
                case "tbody", "tfoot": collect(kids, inHead: false)
                case "tr":
                    var row = Row()
                    var allHeaders = true
                    for kid in kids {
                        guard case .element(let cell, let attributes, let content) = kid, cell == "td" || cell == "th" else { continue }
                        if cell == "td" { allHeaders = false }
                        row.cells.append(inlines(content))
                        row.aligns.append(blockStyle(cell, attributes).align)
                        // A cell across several columns still takes one place per column.
                        let span = min(Int(attributes["colspan"] ?? "") ?? 1, 20)
                        for _ in 1..<max(span, 1) {
                            row.cells.append([])
                            row.aligns.append(.natural)
                        }
                    }
                    row.isHeader = inHead || (allHeaders && !row.cells.isEmpty)
                    if !row.cells.isEmpty { rows.append(row) }
                default: break
                }
            }
        }
        collect(children, inHead: false)
        guard !rows.isEmpty else { return nil }
        let columns = rows.map { $0.cells.count }.max() ?? 0
        func padded(_ cells: [[MDInline]]) -> [[MDInline]] {
            cells + Array(repeating: [], count: max(columns - cells.count, 0))
        }
        var header: [[MDInline]] = []
        var body = rows
        if rows[0].isHeader {
            header = padded(rows[0].cells)
            body.removeFirst()
        }
        var alignments = Array(repeating: MDAlign.natural, count: columns)
        for row in rows {
            for (index, align) in row.aligns.enumerated() where index < columns && alignments[index] == .natural {
                alignments[index] = align
            }
        }
        return .table(header: header, alignments: alignments, rows: body.map { padded($0.cells) })
    }

    // MARK: Markdown between an opening and a closing tag

    static let wrappers: Set<String> = [
        "div", "center", "details", "section", "article", "blockquote", "span", "font", "p", "figure", "aside",
    ]

    /// When an HTML block begins with an element it does not close (`<div dir="rtl">`
    /// followed by a blank line and Markdown), the name and attributes of that
    /// element and the HTML after its opening tag.
    static func unclosedOpening(_ html: String) -> (name: String, attributes: [String: String], rest: String)? {
        let trimmed = html.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("<"), let end = trimmed.firstIndex(of: ">") else { return nil }
        let inner = String(trimmed[trimmed.index(after: trimmed.startIndex)..<end])
        let name = String(inner.prefix(while: { $0.isLetter || $0.isNumber })).lowercased()
        guard wrappers.contains(name), !inner.hasSuffix("/") else { return nil }
        let rest = String(trimmed[trimmed.index(after: end)...])
        guard depthChange(of: name, in: rest) >= 0 else { return nil }
        return (name, HTMLParser.attributes(of: inner), rest)
    }

    /// Opening tags minus closing tags of an element in a piece of HTML.
    static func depthChange(of name: String, in html: String) -> Int {
        let lower = html.lowercased()
        func count(_ needle: String) -> Int {
            var total = 0
            var from = lower.startIndex
            while let found = lower.range(of: needle, range: from..<lower.endIndex) {
                let next = found.upperBound < lower.endIndex ? lower[found.upperBound] : ">"
                if !(next.isLetter || next.isNumber) { total += 1 }
                from = found.upperBound
            }
            return total
        }
        return count("<" + name) - count("</" + name)
    }

    /// Replace raw HTML blocks by what they show, and put the Markdown written
    /// between an opening and a closing tag inside that element.
    static func resolve(_ blocks: [MDBlock]) -> [MDBlock] {
        var out: [MDBlock] = []
        var i = 0
        while i < blocks.count {
            let block = blocks[i]
            switch block {
            case .html(let html):
                if let opening = unclosedOpening(html) {
                    // Look for the block which closes it.
                    var depth = 1 + depthChange(of: opening.name, in: opening.rest)
                    var j = i + 1
                    var closing: Int? = nil
                    while j < blocks.count {
                        if case .html(let other) = blocks[j] {
                            depth += depthChange(of: opening.name, in: other)
                            if depth <= 0 { closing = j; break }
                        }
                        j += 1
                    }
                    if let closing, case .html(let last) = blocks[closing] {
                        // The closing block may hold more HTML before and after the closing tag.
                        let lower = last.lowercased()
                        var before = ""
                        var after = ""
                        if let tag = lower.range(of: "</" + opening.name, options: .backwards),
                           let end = lower[tag.upperBound...].firstIndex(of: ">") {
                            before = String(last[..<tag.lowerBound])
                            after = String(last[last.index(after: end)...])
                        }
                        var inner = HTMLConverter.blocks(from: opening.rest)
                        inner += resolve(Array(blocks[(i + 1)..<closing]))
                        inner += HTMLConverter.blocks(from: before)
                        out.append(contentsOf: wrap(opening.name, opening.attributes, inner))
                        out.append(contentsOf: HTMLConverter.blocks(from: after))
                        i = closing + 1
                        continue
                    }
                }
                out.append(contentsOf: HTMLConverter.blocks(from: html))
            case .blockquote(let inner):
                out.append(.blockquote(resolve(inner)))
            case .list(let ordered, let start, let items):
                out.append(.list(ordered: ordered, start: start,
                                 items: items.map { MDListItem(blocks: resolve($0.blocks), checked: $0.checked) }))
            default:
                out.append(block)
            }
            i += 1
        }
        return out
    }
}

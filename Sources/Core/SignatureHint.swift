import Foundation

/// What a function takes, for the line shown while its arguments are typed.
public struct SignatureHint: Equatable {
    public var name: String
    /// `epochs=1`, `x`, `*args`
    public var parameters: [String]

    public init(name: String, parameters: [String]) {
        self.name = name
        self.parameters = parameters.compactMap { SignatureHint.short($0) }
        if self.parameters.first == "self" || self.parameters.first == "cls" { self.parameters.removeFirst() }
    }

    /// Without types, and without defaults that are long.
    private static func short(_ parameter: String) -> String? {
        let parts = split(parameter, at: "=")
        var name = split(parts[0], at: ":")[0].trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name == "/" || name == "*" { return nil }
        if name.hasPrefix("param ") { name = String(name.dropFirst(6)) }
        let value = parts.dropFirst().joined(separator: "=").trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty || value == "..." || value.count > 16 || value.hasPrefix("<") ? name : name + "=" + value
    }

    /// Splits at a character outside brackets and strings.
    private static func split(_ text: String, at mark: Character) -> [String] {
        var parts = [""]
        var depth = 0
        var quote: Character?
        for c in text {
            if let q = quote { if c == q { quote = nil } } else if c == "'" || c == "\"" { quote = c }
            else if "([{".contains(c) { depth += 1 } else if ")]}".contains(c) { depth -= 1 }
            else if c == mark, depth == 0 { parts.append(""); continue }
            parts[parts.count - 1].append(c)
        }
        return parts
    }

    /// From the help text of IPython: `Signature: fit(x=None, y=None)`.
    public init?(help: String, name: String) {
        guard let start = help.range(of: "(?m)^(Init signature|Signature|Call signature):", options: .regularExpression),
              let open = help[start.upperBound...].firstIndex(of: "(") else { return nil }
        var depth = 0
        var quote: Character?
        var end: String.Index?
        for index in help[open...].indices {
            let c = help[index]
            if let q = quote { if c == q { quote = nil }; continue }
            if c == "'" || c == "\"" { quote = c } else if "([{".contains(c) { depth += 1 } else if ")]}".contains(c) {
                depth -= 1
                if depth == 0 { end = index; break }
            }
        }
        guard let end else { return nil }
        self.init(name: name, parameters: SignatureHint.split(String(help[help.index(after: open)..<end]), at: ","))
    }

    /// Which parameter the cursor is at, after `written` was typed in the brackets.
    public func index(written: String) -> Int? {
        let arguments = SignatureHint.split(written, at: ",")
        let current = SignatureHint.split(arguments.last ?? "", at: "=")
        func bare(_ p: String) -> String { String(p.prefix { $0 != "=" }) }
        if current.count > 1 {
            let name = current[0].trimmingCharacters(in: .whitespaces)
            return parameters.firstIndex { bare($0) == name } ?? parameters.firstIndex { $0.hasPrefix("**") }
        }
        // After a named argument, position says nothing any more.
        if arguments.dropLast().contains(where: { SignatureHint.split($0, at: "=").count > 1 }) { return nil }
        let position = arguments.count - 1
        if let star = parameters.firstIndex(where: { $0.hasPrefix("*") && !$0.hasPrefix("**") }), position >= star { return star }
        return position < parameters.count && !parameters[position].hasPrefix("**") ? position : nil
    }

    /// The text to show and the part of it that is the current parameter. Long
    /// lists are cut to the neighbourhood of the current one.
    public func line(current: Int?, limit: Int = 96) -> (text: String, highlight: Range<Int>?) {
        var first = max(0, (current ?? 0) - 1)
        var last = first
        var length = 0
        while last < parameters.count, length + parameters[last].count + 2 < limit || last <= (current ?? 0) {
            length += parameters[last].count + 2
            last += 1
        }
        if last == parameters.count {
            while first > 0, length + parameters[first - 1].count + 2 < limit { first -= 1; length += parameters[first].count + 2 }
        }
        var text = name + "(" + (first > 0 ? "…, " : "")
        var highlight: Range<Int>?
        for i in first..<last {
            if i == current { highlight = text.utf16.count..<(text.utf16.count + parameters[i].utf16.count) }
            text += parameters[i]
            if i < last - 1 { text += ", " }
        }
        return (text + (last < parameters.count ? ", …" : "") + ")", highlight)
    }
}

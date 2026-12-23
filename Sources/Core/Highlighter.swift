import Foundation

public enum TokenKind: Equatable {
    case keyword, builtin, string, comment, number, decorator, definition, magic
    // Markdown source
    case heading, emphasis, strong, code, math, link, marker
}

/// A token with its place in UTF-16 units, the units text views count in.
public struct Token: Equatable {
    public var kind: TokenKind
    public var location: Int
    public var length: Int
}

public struct LanguageSyntax {
    var keywords: Set<String>
    var builtins: Set<String>
    var lineComments: [String]
    var tripleQuotes: Bool
    var stringPrefixes: Bool
    var magics: Bool

    static let python = LanguageSyntax(
        keywords: ["False", "None", "True", "and", "as", "assert", "async", "await", "break", "class", "continue",
                   "def", "del", "elif", "else", "except", "finally", "for", "from", "global", "if", "import", "in",
                   "is", "lambda", "nonlocal", "not", "or", "pass", "raise", "return", "try", "while", "with",
                   "yield", "match", "case"],
        builtins: ["abs", "all", "any", "bool", "bytes", "callable", "chr", "dict", "dir", "divmod", "enumerate",
                   "filter", "float", "format", "frozenset", "getattr", "hasattr", "hash", "help", "hex", "id",
                   "input", "int", "isinstance", "issubclass", "iter", "len", "list", "map", "max", "min", "next",
                   "object", "open", "ord", "pow", "print", "range", "repr", "reversed", "round", "set", "setattr",
                   "slice", "sorted", "str", "sum", "super", "tuple", "type", "vars", "zip", "self", "cls",
                   "Exception", "ValueError", "TypeError", "KeyError", "IndexError", "RuntimeError"],
        lineComments: ["#"], tripleQuotes: true, stringPrefixes: true, magics: true)

    static let r = LanguageSyntax(
        keywords: ["if", "else", "repeat", "while", "function", "for", "next", "break", "TRUE", "FALSE", "NULL",
                   "Inf", "NaN", "NA", "in", "return", "library", "require"],
        builtins: ["c", "print", "paste", "length", "list", "data.frame", "matrix", "seq", "rep", "sum", "mean"],
        lineComments: ["#"], tripleQuotes: false, stringPrefixes: false, magics: false)

    static let julia = LanguageSyntax(
        keywords: ["function", "end", "if", "elseif", "else", "for", "while", "return", "begin", "let", "do", "try",
                   "catch", "finally", "struct", "mutable", "module", "using", "import", "export", "const", "global",
                   "local", "macro", "quote", "true", "false", "nothing", "in", "break", "continue", "abstract",
                   "type"],
        builtins: ["println", "print", "length", "push!", "map", "filter", "sum", "zeros", "ones", "rand"],
        lineComments: ["#"], tripleQuotes: true, stringPrefixes: false, magics: false)

    static let javascript = LanguageSyntax(
        keywords: ["var", "let", "const", "function", "return", "if", "else", "for", "while", "do", "break",
                   "continue", "switch", "case", "default", "new", "delete", "typeof", "instanceof", "in", "of",
                   "class", "extends", "super", "this", "import", "export", "from", "try", "catch", "finally",
                   "throw", "async", "await", "yield", "true", "false", "null", "undefined", "void", "static",
                   "interface", "type", "enum", "public", "private"],
        builtins: ["console", "Math", "JSON", "Object", "Array", "String", "Number", "Promise", "Map", "Set"],
        lineComments: ["//"], tripleQuotes: false, stringPrefixes: false, magics: false)

    static let shell = LanguageSyntax(
        keywords: ["if", "then", "else", "elif", "fi", "for", "while", "do", "done", "case", "esac", "function",
                   "in", "return", "export", "local", "exit"],
        builtins: ["echo", "cd", "ls", "cat", "grep", "sed", "awk", "pip", "python", "conda", "git"],
        lineComments: ["#"], tripleQuotes: false, stringPrefixes: false, magics: false)

    static let plain = LanguageSyntax(keywords: [], builtins: [], lineComments: ["#", "//"], tripleQuotes: false,
                                      stringPrefixes: false, magics: false)

    public static func named(_ name: String) -> LanguageSyntax {
        switch name.lowercased() {
        case "python", "ipython", "python3", "py": return .python
        case "r": return .r
        case "julia": return .julia
        case "javascript", "typescript", "js", "ts", "json": return .javascript
        case "bash", "sh", "shell", "zsh": return .shell
        default: return .plain
        }
    }
}

public enum Highlighter {
    private static func isIdentStart(_ u: UInt16) -> Bool {
        (u >= 65 && u <= 90) || (u >= 97 && u <= 122) || u == 95 || u > 127
    }

    private static func isIdentPart(_ u: UInt16) -> Bool {
        isIdentStart(u) || (u >= 48 && u <= 57)
    }

    private static func isDigit(_ u: UInt16) -> Bool { u >= 48 && u <= 57 }

    public static func tokens(code: String, language: String) -> [Token] {
        let syntax = LanguageSyntax.named(language)
        let u = Array(code.utf16)
        var tokens: [Token] = []
        var i = 0
        let n = u.count
        var lineStart = true
        var expectDefinition = false
        let quote: UInt16 = 34, apostrophe: UInt16 = 39, backslash: UInt16 = 92, newline: UInt16 = 10

        func matches(_ s: String, at i: Int) -> Bool {
            let p = Array(s.utf16)
            guard i + p.count <= n else { return false }
            for k in 0..<p.count where u[i + k] != p[k] { return false }
            return true
        }

        func scanString(from start: Int, quoteAt q: Int) -> Int {
            let ch = u[q]
            if syntax.tripleQuotes, q + 2 < n, u[q + 1] == ch, u[q + 2] == ch {
                var j = q + 3
                while j < n {
                    if u[j] == backslash { j += 2; continue }
                    if u[j] == ch, j + 2 < n, u[j + 1] == ch, u[j + 2] == ch { return j + 3 }
                    j += 1
                }
                return n
            }
            var j = q + 1
            while j < n {
                if u[j] == backslash { j += 2; continue }
                if u[j] == ch { return j + 1 }
                if u[j] == newline { return j }
                j += 1
            }
            return n
        }

        while i < n {
            let ch = u[i]
            if ch == newline { lineStart = true; i += 1; continue }
            if ch == 32 || ch == 9 { i += 1; continue }

            if lineStart, syntax.magics, ch == 37 || ch == 33 {
                var j = i
                while j < n, u[j] != newline { j += 1 }
                tokens.append(Token(kind: .magic, location: i, length: j - i))
                i = j
                continue
            }
            if lineStart, syntax.magics, ch == 64 {
                var j = i + 1
                while j < n, isIdentPart(u[j]) || u[j] == 46 { j += 1 }
                tokens.append(Token(kind: .decorator, location: i, length: j - i))
                i = j
                lineStart = false
                continue
            }
            lineStart = false

            if let prefix = syntax.lineComments.first(where: { matches($0, at: i) }) {
                _ = prefix
                var j = i
                while j < n, u[j] != newline { j += 1 }
                tokens.append(Token(kind: .comment, location: i, length: j - i))
                i = j
                continue
            }
            if ch == quote || ch == apostrophe || (ch == 96 && !syntax.magics) {
                let end = scanString(from: i, quoteAt: i)
                tokens.append(Token(kind: .string, location: i, length: end - i))
                i = end
                continue
            }
            if isDigit(ch) || (ch == 46 && i + 1 < n && isDigit(u[i + 1])) {
                var j = i + 1
                while j < n, isIdentPart(u[j]) || u[j] == 46
                        || ((u[j] == 43 || u[j] == 45) && (u[j - 1] == 101 || u[j - 1] == 69)) { j += 1 }
                tokens.append(Token(kind: .number, location: i, length: j - i))
                i = j
                continue
            }
            if isIdentStart(ch) {
                var j = i + 1
                while j < n, isIdentPart(u[j]) { j += 1 }
                let word = String(utf16CodeUnits: Array(u[i..<j]), count: j - i)
                // String prefixes such as r"", f"", b""
                if syntax.stringPrefixes, j < n, u[j] == quote || u[j] == apostrophe, word.count <= 2,
                   word.lowercased().allSatisfy({ "rbfu".contains($0) }) {
                    let end = scanString(from: i, quoteAt: j)
                    tokens.append(Token(kind: .string, location: i, length: end - i))
                    i = end
                    continue
                }
                if expectDefinition {
                    tokens.append(Token(kind: .definition, location: i, length: j - i))
                    expectDefinition = false
                } else if syntax.keywords.contains(word) {
                    tokens.append(Token(kind: .keyword, location: i, length: j - i))
                    expectDefinition = word == "def" || word == "class" || word == "function"
                } else if syntax.builtins.contains(word), i == 0 || u[i - 1] != 46 {
                    tokens.append(Token(kind: .builtin, location: i, length: j - i))
                }
                i = j
                continue
            }
            expectDefinition = false
            i += 1
        }
        return tokens
    }

    /// Tokens of Markdown source. Formulas and code are reported so the editor
    /// can keep them left to right inside right-to-left text.
    public static func markdownTokens(_ text: String) -> [Token] {
        var tokens: [Token] = []
        let c = Array(text)
        var offsets: [Int] = []
        offsets.reserveCapacity(c.count + 1)
        var total = 0
        for ch in c {
            offsets.append(total)
            total += ch.utf16.count
        }
        offsets.append(total)

        func add(_ kind: TokenKind, _ start: Int, _ end: Int) {
            guard end > start else { return }
            tokens.append(Token(kind: kind, location: offsets[start], length: offsets[end] - offsets[start]))
        }

        var i = 0
        var lineStart = true
        var inFence = false
        while i < c.count {
            if lineStart {
                var j = i
                while j < c.count, c[j] != "\n" { j += 1 }
                let line = String(c[i..<j])
                let trimmed = line.drop(while: { $0 == " " })
                if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                    add(.code, i, j)
                    inFence.toggle()
                    i = min(j + 1, c.count)
                    continue
                }
                if inFence {
                    add(.code, i, j)
                    i = min(j + 1, c.count)
                    continue
                }
                if MarkdownParser.headingLevel(line) != nil {
                    add(.heading, i, j)
                } else if let marker = MarkdownParser.listMarker(line) {
                    add(.marker, i, min(i + marker.content, j))
                } else if trimmed.hasPrefix(">") {
                    add(.marker, i, i + (line.count - trimmed.count) + 1)
                }
                lineStart = false
            }
            let ch = c[i]
            if ch == "\n" { lineStart = true; i += 1; continue }
            if ch == "`", let span = InlineScanner.codeSpan(c, at: i) {
                add(.code, i, span.end)
                i = span.end
                continue
            }
            if ch == "$" || ch == "\\", let m = InlineScanner.math(c, at: i) {
                add(.math, i, m.end)
                i = m.end
                // A formula may run over several lines.
                continue
            }
            if ch == "\\" { i += 2; continue }
            if ch == "*" || ch == "_" {
                var nrun = 0
                while i + nrun < c.count, c[i + nrun] == ch { nrun += 1 }
                let width = min(nrun, 2)
                var j = i + nrun
                var found = -1
                while j < c.count, c[j] != "\n" {
                    if c[j] == ch {
                        var m = 0
                        while j + m < c.count, c[j + m] == ch { m += 1 }
                        if m >= width, !c[j - 1].isWhitespace { found = j + width; break }
                        j += m
                    } else {
                        j += 1
                    }
                }
                let intraword = ch == "_" && i > 0 && (c[i - 1].isLetter || c[i - 1].isNumber)
                if found > 0, i + nrun < c.count, !c[i + nrun].isWhitespace, !intraword {
                    add(width == 2 ? .strong : .emphasis, i, found)
                    i = found
                } else {
                    i += nrun
                }
                continue
            }
            if ch == "[" {
                var j = i + 1
                while j < c.count, c[j] != "]", c[j] != "\n" { j += 1 }
                if j + 1 < c.count, c[j] == "]", c[j + 1] == "(" {
                    var k = j + 2
                    while k < c.count, c[k] != ")", c[k] != "\n" { k += 1 }
                    if k < c.count, c[k] == ")" {
                        add(.link, i, k + 1)
                        i = k + 1
                        continue
                    }
                }
            }
            i += 1
        }
        return tokens
    }
}

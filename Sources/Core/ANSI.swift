import Foundation

public enum ANSIColor: Equatable {
    /// One of the 16 terminal colours.
    case standard(Int)
    case rgb(Int, Int, Int)
}

public struct ANSIRun: Equatable {
    public var text: String
    public var foreground: ANSIColor?
    public var background: ANSIColor?
    public var bold = false
    public var italic = false
    public var underline = false
}

/// Turns terminal output with colour codes into runs of styled text.
public enum ANSIParser {
    private struct Style {
        var foreground: ANSIColor?
        var background: ANSIColor?
        var bold = false
        var italic = false
        var underline = false
    }

    public static func strip(_ text: String) -> String {
        parse(text).map { $0.text }.joined()
    }

    /// Apply carriage returns and backspaces the way a terminal shows them,
    /// so progress bars end up as one line.
    public static func applyControlCharacters(_ text: String) -> String {
        guard text.contains("\r") || text.contains("\u{08}") else { return text }
        var lines: [String] = []
        for rawLine in text.components(separatedBy: "\n") {
            var line: [Character] = []
            var column = 0
            for ch in rawLine {
                if ch == "\r" {
                    column = 0
                } else if ch == "\u{08}" {
                    column = max(0, column - 1)
                } else {
                    if column < line.count { line[column] = ch } else { line.append(ch) }
                    column += 1
                }
            }
            lines.append(String(line))
        }
        return lines.joined(separator: "\n")
    }

    public static func parse(_ input: String) -> [ANSIRun] {
        var runs: [ANSIRun] = []
        var style = Style()
        var buffer = ""
        let c = Array(input.unicodeScalars)
        var i = 0

        func flush() {
            guard !buffer.isEmpty else { return }
            runs.append(ANSIRun(text: buffer, foreground: style.foreground, background: style.background,
                                bold: style.bold, italic: style.italic, underline: style.underline))
            buffer = ""
        }

        while i < c.count {
            let s = c[i]
            if s.value == 0x1B {
                // Control sequence: ESC [ parameters letter
                if i + 1 < c.count, c[i + 1] == "[" {
                    var j = i + 2
                    var params = ""
                    while j < c.count, !(c[j].value >= 0x40 && c[j].value <= 0x7E) {
                        params.unicodeScalars.append(c[j])
                        j += 1
                    }
                    if j < c.count, c[j] == "m" {
                        flush()
                        apply(params, to: &style)
                    }
                    i = min(j + 1, c.count)
                } else if i + 1 < c.count, c[i + 1] == "]" {
                    // Operating system command, ends with BEL or ESC \
                    var j = i + 2
                    while j < c.count, c[j].value != 0x07, c[j].value != 0x1B { j += 1 }
                    i = min(j + (j < c.count && c[j].value == 0x1B ? 2 : 1), c.count)
                } else {
                    i += 2
                }
                continue
            }
            buffer.unicodeScalars.append(s)
            i += 1
        }
        flush()
        return runs
    }

    private static func apply(_ params: String, to style: inout Style) {
        let codes = params.split(separator: ";", omittingEmptySubsequences: false).map { Int($0) ?? 0 }
        var k = 0
        if codes.isEmpty { style = Style(); return }
        while k < codes.count {
            let code = codes[k]
            switch code {
            case 0: style = Style()
            case 1: style.bold = true
            case 3: style.italic = true
            case 4: style.underline = true
            case 22: style.bold = false
            case 23: style.italic = false
            case 24: style.underline = false
            case 30...37: style.foreground = .standard(code - 30)
            case 39: style.foreground = nil
            case 40...47: style.background = .standard(code - 40)
            case 49: style.background = nil
            case 90...97: style.foreground = .standard(code - 90 + 8)
            case 100...107: style.background = .standard(code - 100 + 8)
            case 38, 48:
                var color: ANSIColor?
                if k + 2 < codes.count, codes[k + 1] == 5 {
                    color = paletteColor(codes[k + 2])
                    k += 2
                } else if k + 4 < codes.count, codes[k + 1] == 2 {
                    color = .rgb(codes[k + 2], codes[k + 3], codes[k + 4])
                    k += 4
                }
                if code == 38 { style.foreground = color } else { style.background = color }
            default: break
            }
            k += 1
        }
    }

    private static func paletteColor(_ n: Int) -> ANSIColor {
        if n < 16 { return .standard(max(0, n)) }
        if n >= 232 {
            let v = 8 + (min(n, 255) - 232) * 10
            return .rgb(v, v, v)
        }
        let m = n - 16
        let steps = [0, 95, 135, 175, 215, 255]
        return .rgb(steps[m / 36], steps[(m / 6) % 6], steps[m % 6])
    }
}

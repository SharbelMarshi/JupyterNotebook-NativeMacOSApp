import SwiftUI

/// Builds coloured text for code and for terminal output.
enum StyledText {
    static func code(_ code: String, language: String, size: CGFloat) -> AttributedString {
        let font = Font.system(size: size, design: .monospaced)
        let text = code as NSString
        var out = AttributedString()
        var position = 0
        func plain(_ range: NSRange) {
            guard range.length > 0 else { return }
            var part = AttributedString(text.substring(with: range))
            part.font = font
            out.append(part)
        }
        let tokens = text.length < 40_000 ? Highlighter.tokens(code: code, language: language) : []
        for token in tokens where token.location >= position && token.location + token.length <= text.length {
            plain(NSRange(location: position, length: token.location - position))
            var part = AttributedString(text.substring(with: NSRange(location: token.location, length: token.length)))
            part.font = font
            if let color = Palette.color(for: token.kind) { part.foregroundColor = Color(nsColor: color) }
            out.append(part)
            position = token.location + token.length
        }
        plain(NSRange(location: position, length: text.length - position))
        return out
    }

    static func ansi(_ text: String, size: CGFloat) -> AttributedString {
        var out = AttributedString()
        for run in ANSIParser.parse(text) {
            var part = AttributedString(run.text)
            var font = Font.system(size: size, design: .monospaced)
            if run.bold { font = font.bold() }
            if run.italic { font = font.italic() }
            part.font = font
            if let color = run.foreground { part.foregroundColor = Color(nsColor: Palette.ansi(color)) }
            if let color = run.background { part.backgroundColor = Color(nsColor: Palette.ansi(color)).opacity(0.35) }
            out.append(part)
        }
        return out
    }
}

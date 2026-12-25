import AppKit

/// The colours of the code editor and of terminal output, for both appearances.
enum Palette {
    static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    static func hex(_ value: Int) -> NSColor {
        NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    static let keyword = dynamic(light: hex(0xAD3DA4), dark: hex(0xFF7AB2))
    static let builtin = dynamic(light: hex(0x3E6D8C), dark: hex(0x6BDFFF))
    static let string = dynamic(light: hex(0xC41A16), dark: hex(0xFF8170))
    static let comment = dynamic(light: hex(0x5D6C79), dark: hex(0x7F8C98))
    static let number = dynamic(light: hex(0x1C00CF), dark: hex(0xD9C97C))
    static let decorator = dynamic(light: hex(0x643820), dark: hex(0xFFA14F))
    static let definition = dynamic(light: hex(0x0F68A0), dark: hex(0x4EB0CC))
    static let magic = dynamic(light: hex(0x326D74), dark: hex(0x78C2B3))
    static let heading = dynamic(light: hex(0x0B4F79), dark: hex(0x6BDFFF))
    static let math = dynamic(light: hex(0x7A3E9D), dark: hex(0xD0A8FF))

    static let editorBackground = dynamic(light: hex(0xF6F6F7), dark: hex(0x1F1F22))
    static let panelBackground = dynamic(light: hex(0xF4F4F6), dark: hex(0x26262A))
    static let warningBackground = dynamic(light: hex(0xFFF8E1), dark: hex(0x38311C))
    static let errorBackground = dynamic(light: hex(0xFDECEC), dark: hex(0x3A1F1F))
    static let currentLine = dynamic(light: hex(0xFFF3BF), dark: hex(0x4A4320))

    static func color(for kind: TokenKind) -> NSColor? {
        switch kind {
        case .keyword: return keyword
        case .builtin: return builtin
        case .string: return string
        case .comment: return comment
        case .number: return number
        case .decorator: return decorator
        case .definition: return definition
        case .magic: return magic
        case .heading: return heading
        case .math: return math
        case .code: return string
        case .link: return definition
        case .marker: return keyword
        case .emphasis, .strong: return nil
        }
    }

    private static let ansiLight = [0x000000, 0xC0392B, 0x1E8E3E, 0xA06A00, 0x1A5FB4, 0x8E44AD, 0x12838C, 0x6B6B6B,
                                    0x555555, 0xE74C3C, 0x27AE60, 0xB7950B, 0x2E86DE, 0xA569BD, 0x17A2B8, 0x202020]
    private static let ansiDark = [0x9A9A9A, 0xFF6B6B, 0x5DD879, 0xE5C07B, 0x61AFEF, 0xC678DD, 0x56B6C2, 0xDCDCDC,
                                   0x7F7F7F, 0xFF8787, 0x8CE99A, 0xFFE066, 0x74C0FC, 0xDA77F2, 0x66D9E8, 0xFFFFFF]

    static func ansi(_ color: ANSIColor) -> NSColor {
        switch color {
        case .standard(let n):
            let index = min(max(n, 0), 15)
            return dynamic(light: hex(ansiLight[index]), dark: hex(ansiDark[index]))
        case .rgb(let r, let g, let b):
            return NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
        }
    }
}

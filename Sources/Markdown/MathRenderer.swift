import AppKit
import SwiftMath

/// Draws LaTeX formulas natively, as images which take the colour of the text
/// around them.
enum MathRenderer {
    final class Rendered {
        let image: NSImage
        let descent: CGFloat
        init(image: NSImage, descent: CGFloat) {
            self.image = image
            self.descent = descent
        }
    }

    private static let cache = NSCache<NSString, Rendered>()
    private static var failed = Set<String>()

    static func render(_ latex: String, display: Bool, fontSize: CGFloat) -> Rendered? {
        let key = "\(display ? "D" : "I")\(Int(fontSize * 10))|\(latex)"
        if let hit = cache.object(forKey: key as NSString) { return hit }
        if failed.contains(key) { return nil }
        var math = MathImage(latex: prepare(latex), fontSize: fontSize, textColor: .black,
                             labelMode: display ? .display : .text, textAlignment: .left)
        let (error, image, layout) = math.asImage()
        guard error == nil, let image, image.size.width > 0, image.size.height > 0 else {
            failed.insert(key)
            return nil
        }
        image.isTemplate = true
        let rendered = Rendered(image: image, descent: layout?.descent ?? 0)
        cache.setObject(rendered, forKey: key as NSString)
        return rendered
    }

    /// Small adjustments for commands the typesetter does not know.
    private static func prepare(_ latex: String) -> String {
        var text = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        for command in ["\\nonumber", "\\notag", "\\displaystyle"] {
            text = text.replacingOccurrences(of: command, with: "")
        }
        for command in ["\\label", "\\tag"] {
            while let start = text.range(of: command + "{"), let end = text[start.upperBound...].firstIndex(of: "}") {
                text.removeSubrange(start.lowerBound...end)
            }
        }
        let replacements = [
            "\\argmin": "\\operatorname{argmin}", "\\argmax": "\\operatorname{argmax}",
            "\\R": "\\mathbb{R}", "\\N": "\\mathbb{N}", "\\Z": "\\mathbb{Z}",
            "\\lvert": "|", "\\rvert": "|", "\\dots": "\\ldots",
        ]
        for (from, to) in replacements {
            var searchStart = text.startIndex
            while let range = text.range(of: from, range: searchStart..<text.endIndex) {
                // Only whole commands: \R but not \Rightarrow.
                if range.upperBound < text.endIndex, text[range.upperBound].isLetter {
                    searchStart = range.upperBound
                    continue
                }
                text.replaceSubrange(range, with: to)
                searchStart = text.index(range.lowerBound, offsetBy: to.count)
            }
        }
        return text
    }
}

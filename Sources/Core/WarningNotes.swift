import Foundation

/// A warning of Python, taken apart: `file.py:97: UserWarning: message`.
public struct WarningNote: Equatable {
    public enum Tone { case suggestion, outdated, attention }

    public var category: String
    public var message: String
    public var file: String
    public var line: Int
    /// The text as Python printed it.
    public var original: String
    public var count = 1

    /// The library that gave the warning, or nil when it is about the cell itself.
    public var library: String? {
        for folder in ["site-packages/", "dist-packages/"] {
            if let range = file.range(of: folder) {
                let name = file[range.upperBound...].split(separator: "/").first.map(String.init) ?? ""
                let names = ["keras": "Keras", "sklearn": "scikit-learn", "tensorflow": "TensorFlow", "numpy": "NumPy",
                             "matplotlib": "Matplotlib", "scipy": "SciPy", "torch": "PyTorch"]
                return names[name] ?? name.replacingOccurrences(of: ".py", with: "")
            }
        }
        return nil
    }

    public var tone: Tone {
        if category.contains("Deprecation") || category == "FutureWarning" { return .outdated }
        if category == "RuntimeWarning" || category == "ConvergenceWarning" || category == "UndefinedMetricWarning"
            || category.hasPrefix("SettingWithCopy") { return .attention }
        return .suggestion
    }

    public var title: String {
        switch tone {
        case .suggestion: return library.map { "Suggestion from \($0)" } ?? "Suggestion"
        case .outdated: return library.map { "Older style, says \($0)" } ?? "Older style"
        case .attention:
            if category == "ConvergenceWarning" { return "Training stopped early" }
            return "Check this result"
        }
    }

    /// One plain sentence on what it means for the result.
    public var meaning: String {
        switch tone {
        case .suggestion: return "Your code ran. This is only advice on how to write it."
        case .outdated: return "Your code ran. A later version of the library may no longer accept it."
        case .attention:
            if category == "ConvergenceWarning" { return "Your code ran, but the model had not settled yet. More iterations can change the result." }
            return "Your code ran, but the numbers may not be what you expect."
        }
    }

    public enum Part: Equatable {
        case note(WarningNote)
        case text(String)
    }

    /// Splits the text of stderr into warnings and everything else.
    public static func parts(of text: String) -> [Part] {
        guard let header = try? NSRegularExpression(pattern: "^(.+?):(\\d+): ([A-Za-z_.]*Warning): ?(.*)$") else { return [.text(text)] }
        var result: [Part] = []
        var plain: [String] = []
        var note: WarningNote?
        func endPlain() {
            let joined = plain.joined(separator: "\n")
            if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { result.append(.text(joined)) }
            plain = []
        }
        func endNote() {
            guard var done = note else { return }
            note = nil
            done.message = done.message.trimmingCharacters(in: .whitespacesAndNewlines)
            for (index, part) in result.enumerated() {
                if case .note(var same) = part, same.message == done.message, same.category == done.category {
                    same.count += 1
                    result[index] = .note(same)
                    return
                }
            }
            result.append(.note(done))
        }
        for line in text.components(separatedBy: "\n") {
            let ns = line as NSString
            if let match = header.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
                endNote()
                endPlain()
                let category = ns.substring(with: match.range(at: 3)).split(separator: ".").last.map(String.init) ?? "Warning"
                note = WarningNote(category: category, message: ns.substring(with: match.range(at: 4)),
                                   file: ns.substring(with: match.range(at: 1)),
                                   line: Int(ns.substring(with: match.range(at: 2))) ?? 0, original: line)
            } else if note != nil {
                // The indented line shows the place in the code and ends the warning.
                note?.original += "\n" + line
                if line.hasPrefix("  "), !line.hasPrefix("   ") { endNote() } else { note?.message += "\n" + line }
            } else {
                plain.append(line)
            }
        }
        endNote()
        endPlain()
        return result
    }

    // MARK: Fixes

    /// The cell with the advice followed, for warnings the app knows how to fix.
    /// `notebook` holds the code of all cells, to see what is imported.
    public func fixed(_ source: String, notebook: [String]) -> String? {
        guard message.contains("input_shape"), message.contains("Input(shape)") else { return nil }
        return WarningNote.moveInputShape(source, notebook: notebook)
    }

    /// `Sequential([Dense(1, input_shape=(2,))])` → `Sequential([Input(shape=(2,)), Dense(1)])`.
    static func moveInputShape(_ source: String, notebook: [String]) -> String? {
        let ns = source as NSString
        guard let sequence = try? NSRegularExpression(pattern: "Sequential\\(\\s*\\[(\\s*)(?=[A-Za-z_])"),
              let argument = try? NSRegularExpression(pattern: "\\binput_(shape|dim)\\s*=\\s*"),
              let list = sequence.firstMatch(in: source, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let gap = ns.substring(with: list.range(at: 1))
        let layer = NSMaxRange(list.range)
        // The first layer reaches to the bracket that closes its call.
        guard let end = closing(ns, from: layer, stopAtComma: false),
              let found = argument.firstMatch(in: source, range: NSRange(location: layer, length: end - layer)) else { return nil }
        let valueStart = NSMaxRange(found.range)
        guard let valueEnd = closing(ns, from: valueStart, stopAtComma: true), valueEnd <= end else { return nil }
        let value = ns.substring(with: NSRange(location: valueStart, length: valueEnd - valueStart)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        let shape = ns.substring(with: found.range(at: 1)) == "dim" ? "(\(value),)" : value

        // Take the argument out, with one comma.
        var from = found.range.location
        var to = valueEnd
        if to < end, ns.character(at: to) == 44 {
            to += 1
            while to < end, ns.character(at: to) == 32 { to += 1 }
        } else {
            while from > layer, [32, 10].contains(ns.character(at: from - 1)) { from -= 1 }
            if from > layer, ns.character(at: from - 1) == 44 { from -= 1 }
        }

        let code = notebook.joined(separator: "\n") + "\n" + source
        func has(_ pattern: String) -> Bool { code.range(of: pattern, options: .regularExpression) != nil }
        var name = "Input"
        var heading = ""
        if !has("(?m)^\\s*from\\s+(tensorflow\\.)?keras(\\.layers)?\\s+import\\s.*\\bInput\\b") {
            if has("(?m)^\\s*import\\s+tensorflow\\s+as\\s+tf\\b") { name = "tf.keras.Input" }
            else if has("(?m)^\\s*(import\\s+keras\\b|from\\s+tensorflow\\s+import\\s.*\\bkeras\\b)") { name = "keras.Input" }
            else { heading = "from tensorflow.keras import Input\n\n" }
        }
        let separator = gap.contains("\n") ? "," + gap : ", "
        var result = ns.substring(to: layer) + "\(name)(shape=\(shape))" + separator
        result += ns.substring(with: NSRange(location: layer, length: from - layer)) + ns.substring(from: to)
        return heading + result
    }

    /// The place where the bracket around `start` closes, or the comma before it.
    private static func closing(_ text: NSString, from start: Int, stopAtComma: Bool) -> Int? {
        var depth = 0
        var quote: unichar = 0
        var i = start
        while i < text.length {
            let c = text.character(at: i)
            if quote != 0 {
                if c == quote { quote = 0 }
            } else if c == 34 || c == 39 {
                quote = c
            } else if c == 40 || c == 91 || c == 123 {
                depth += 1
            } else if c == 41 || c == 93 || c == 125 {
                if depth == 0 { return i }
                depth -= 1
                if depth == 0, !stopAtComma { return i }
            } else if c == 44, depth == 0, stopAtComma {
                return i
            }
            i += 1
        }
        return nil
    }
}

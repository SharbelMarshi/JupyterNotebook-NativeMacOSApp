import Foundation

/// An error of a cell in plain words: what happened, where, and what to do.
public struct ErrorNote: Equatable {
    public struct Fix: Equatable {
        public var label: String
        /// The whole text of the cell with the fix in it.
        public var source: String
    }

    public var title: String
    public var explanation: String
    public var fixes: [Fix] = []
    /// The line of the user's own code that failed.
    public var line: Int?
    public var lineText: String?
    /// The number in `Cell In[3]`.
    public var cellNumber: Int?
    /// True when the user stopped the cell; nothing is wrong then.
    public var isStopped = false

    /// What the app knows about the notebook when it explains an error.
    public struct Context {
        public var source: String
        public var others: [String]
        public var files: [String]
        public var columns: [String: [String]]

        public init(source: String, others: [String] = [], files: [String] = [], columns: [String: [String]] = [:]) {
            self.source = source
            self.others = others
            self.files = files
            self.columns = columns
        }
    }

    public static func make(name: String, message: String, traceback: String, context: Context) -> ErrorNote {
        let place = Self.place(in: traceback)
        var note = ErrorNote(title: name, explanation: "", line: place.line, lineText: place.text, cellNumber: place.cell)
        // Fixes change this cell, so the failing line has to be in it.
        let lines = context.source.components(separatedBy: "\n")
        var ownLine: Int?
        if let line = place.line, line >= 1, line <= lines.count,
           place.text == nil || lines[line - 1].trimmingCharacters(in: .whitespaces) == place.text!.trimmingCharacters(in: .whitespaces) {
            ownLine = line
        }
        note.explain(name: name, message: message, lines: lines, ownLine: ownLine, context: context)
        return note
    }

    // MARK: Where it happened

    /// The last frame of the traceback that is a cell: the user's own line, also
    /// when the error came up deep inside a library.
    static func place(in traceback: String) -> (cell: Int?, line: Int?, text: String?) {
        let rows = traceback.components(separatedBy: "\n")
        var result: (cell: Int?, line: Int?, text: String?) = (nil, nil, nil)
        for (index, row) in rows.enumerated() {
            guard let head = groups("^\\s*(?:Cell|Input) In ?\\[(\\d+)\\](?:, line (\\d+))?", row) else { continue }
            result = (Int(head[0]), Int(head[1]), nil)
            for next in rows[(index + 1)...].prefix(14) {
                if groups("^\\s*(?:Cell|Input) In ?\\[|^File ", next) != nil { break }
                if let arrow = groups("^-+> *(\\d+) ?(.*)$", next) {
                    result.line = Int(arrow[0])
                    result.text = arrow[1]
                    break
                }
            }
            // A syntax error shows the line without an arrow.
            if result.text == nil, index + 1 < rows.count, !rows[index + 1].trimmingCharacters(in: .whitespaces).isEmpty,
               traceback.contains("SyntaxError") || traceback.contains("IndentationError") || traceback.contains("TabError") {
                result.text = rows[index + 1]
            }
        }
        return result
    }

    private static func groups(_ pattern: String, _ text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (1..<max(match.numberOfRanges, 1)).map {
            match.range(at: $0).location == NSNotFound ? "" : ns.substring(with: match.range(at: $0))
        }
    }

    // MARK: What it means

    private mutating func explain(name: String, message: String, lines: [String], ownLine: Int?, context: Context) {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        func on(_ pattern: String) -> [String]? { ErrorNote.groups(pattern, text) }
        final class Made { var fixes: [Fix] = [] }
        let made = Made()
        defer { fixes += made.fixes }
        /// The cell with the failing line changed.
        func change(_ label: String, _ edit: (String) -> String?) {
            guard let ownLine, let new = edit(lines[ownLine - 1]), new != lines[ownLine - 1] else { return }
            var copy = lines
            copy[ownLine - 1] = new
            made.fixes.append(Fix(label: label, source: copy.joined(separator: "\n")))
        }
        func swap(_ old: String, _ new: String) {
            change("Change to \(new)") { ErrorNote.replaceWord(old, with: new, in: $0) }
        }

        switch name {
        case "NameError", "UnboundLocalError":
            guard let missing = on("name '([^']+)'")?[0] ?? on("variable '([^']+)'")?[0] else { break }
            title = "`\(missing)` does not exist yet"
            if name == "UnboundLocalError" {
                explanation = "The function uses `\(missing)` before giving it a value. A name that is assigned anywhere in a function belongs to that function."
                return
            }
            let line = CompletionEngine.importLine(for: missing)
            if let line, !context.others.contains(where: { $0.contains(line) }) {
                explanation = "`\(missing)` is the usual short name of a library, and this notebook does not import it."
                fixes.append(Fix(label: "Add \(line)", source: line + "\n" + context.source))
                return
            }
            if context.others.contains(where: { CompletionEngine.defines(missing, in: $0) }) {
                explanation = "It is made in another cell, and that cell has not run since the kernel started. Run it first, then this one."
                return
            }
            let known = CompletionEngine.names(code: context.source, others: context.others).filter { $0 != missing }
            if let close = ErrorNote.closest(to: missing, in: known) {
                explanation = "Python does not know this name. Did you mean `\(close)`?"
                swap(missing, close)
            } else {
                explanation = "Python does not know this name. Give it a value first, or check the spelling. Text needs quotes around it."
            }

        case "ModuleNotFoundError":
            let module = on("No module named '([^']+)'")?[0] ?? "This library"
            title = "\(module) is not installed"
            explanation = "The Python of this notebook does not have it yet."

        case "ImportError":
            if let part = on("cannot import name '([^']+)' from '([^']+)'") {
                title = "`\(part[0])` is not in \(part[1])"
                let members = CompletionEngine.members(ofModule: part[1])
                if let close = ErrorNote.closest(to: part[0], in: members) {
                    explanation = "Did you mean `\(close)`?"
                    swap(part[0], close)
                } else {
                    explanation = "Check the spelling. It may also have moved or been removed in the version that is installed."
                }
                return
            }
            title = "The import did not work"
            explanation = text

        case "AttributeError":
            if let part = on("(?:module|type object) '([^']+)' has no attribute '([^']+)'") ?? on("'([^']+)' object has no attribute '([^']+)'") {
                if part[0] == "NoneType" {
                    title = "There is no value before `.\(part[1])`"
                    explanation = "What stands before the dot is None. Often a function returned nothing, for example because it changes its object in place, as `list.sort()` does."
                    return
                }
                title = "\(part[0]) has no `\(part[1])`"
                var members = CompletionEngine.members(ofModule: part[0])
                if let ownLine {
                    let base = ErrorNote.groups("([A-Za-z_][A-Za-z0-9_.]*)\\.\(NSRegularExpression.escapedPattern(for: part[1]))\\b", lines[ownLine - 1])?[0]
                    if let base {
                        members += CompletionEngine.members(of: base, code: context.source, others: context.others)
                        members += context.columns[base] ?? []
                    }
                }
                if let close = ErrorNote.closest(to: part[1], in: members.filter { $0 != part[1] }) {
                    explanation = "Did you mean `\(close)`?"
                    swap(part[1], close)
                } else {
                    explanation = "Check the spelling, and that the object is what you expect: `type(…)` shows what it is."
                }
                return
            }
            title = "Attribute not found"
            explanation = text

        case "KeyError":
            let key = text.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
            title = "“\(key)” was not found"
            var keys: [String] = []
            if let ownLine, let base = ErrorNote.groups("([A-Za-z_][A-Za-z0-9_]*)(?:\\.loc)?\\[[^\\]]*\(NSRegularExpression.escapedPattern(for: key))", lines[ownLine - 1])?[0] {
                keys = context.columns[base] ?? []
            }
            if let close = ErrorNote.closest(to: key, in: keys) {
                explanation = "Did you mean “\(close)”?"
                change("Change to “\(close)”") { line in
                    ["'", "\""].reduce(line) { $0.replacingOccurrences(of: $1 + key + $1, with: $1 + close + $1) }
                }
            } else if !keys.isEmpty {
                explanation = "There are: " + keys.prefix(8).joined(separator: ", ") + (keys.count > 8 ? "…" : ".")
            } else {
                explanation = "The dictionary has no such key, or the table no such column. Upper and lower case count, and so do spaces."
            }

        case "IndexError":
            title = "That position does not exist"
            if let part = on("index (-?\\d+) is out of bounds for axis (\\d+) with size (\\d+)") {
                explanation = "Index \(part[0]) was asked for, but there are \(part[2]) entries, numbered from 0 to \(max((Int(part[2]) ?? 1) - 1, 0))."
            } else {
                explanation = "The list is shorter than the index. Counting starts at 0, so the last entry of 5 is number 4."
            }

        case "FileNotFoundError":
            let path = on("No such file or directory: '([^']+)'")?[0] ?? on("'([^']+)'")?[0] ?? ""
            let file = path.split(separator: "/").last.map(String.init) ?? path
            title = file.isEmpty ? "The file was not found" : "“\(file)” was not found"
            if let close = ErrorNote.closest(to: file, in: context.files) {
                explanation = "The folder of this notebook has “\(close)”."
                change("Change to “\(close)”") { $0.replacingOccurrences(of: path, with: close) }
            } else {
                explanation = "Python looks in the folder of this notebook. Put the file there, or write the full path."
            }

        case "ZeroDivisionError":
            title = "Division by zero"
            explanation = "The number after the `/` is 0. Check where it comes from, or skip that case with an `if`."

        case "SyntaxError", "IndentationError", "TabError":
            explainSyntax(text, change: change)

        case "TypeError":
            explainType(text, context: context, swap: swap)

        case "ValueError", "InvalidArgumentError":
            explainValue(text)

        case "KeyboardInterrupt":
            title = "Stopped"
            explanation = "You stopped this cell while it was running."
            isStopped = true

        case "RecursionError":
            title = "The function calls itself without end"
            explanation = "It needs a case in which it returns without calling itself again."

        case "MemoryError":
            title = "Not enough memory"
            explanation = "Work with a part of the data, or a smaller batch size."

        case "AssertionError":
            title = "A check failed"
            explanation = text.isEmpty ? "The condition after `assert` is not true." : text

        case "NotFittedError":
            title = "The model is not trained yet"
            explanation = "Call `fit(…)` before using it."

        default:
            title = name
            explanation = String(text.prefix(400))
        }
        if explanation.isEmpty { explanation = String(text.prefix(400)) }
    }

    private mutating func explainSyntax(_ text: String, change: (String, (String) -> String?) -> Void) {
        let lower = text.lowercased()
        title = "Python cannot read this line"
        if lower.contains("expected ':'") {
            title = "A colon is missing"
            explanation = "Lines with `if`, `for`, `while`, `def` and `class` end with a colon."
            change("Add the colon") { $0.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) + ":" }
        } else if let part = ErrorNote.groups("'([(\\[{])' was never closed", text) {
            title = "A bracket is not closed"
            explanation = "The `\(part[0])` that is opened here has no partner."
        } else if lower.contains("unmatched") || lower.contains("does not match opening") {
            title = "The brackets do not match"
            explanation = "One closing bracket is too many, or of the wrong kind."
        } else if lower.contains("unterminated string") {
            title = "The text has no closing quote"
            explanation = "A text ends with the same quote it starts with."
        } else if lower.contains("missing parentheses in call to 'print'") {
            title = "print needs brackets"
            explanation = "Since Python 3, print is written `print(…)`."
            change("Add the brackets") { line in
                guard let part = ErrorNote.groups("^(\\s*)print\\s+(.+?)\\s*$", line) else { return nil }
                return part[0] + "print(" + part[1] + ")"
            }
        } else if lower.contains("instead of '='") {
            title = "One equals sign too few"
            explanation = "`=` gives a value; comparing two values is written `==`."
            change("Change = to ==") { line in
                guard let range = line.range(of: "(?<![=!<>:+\\-*/%])=(?!=)", options: .regularExpression) else { return nil }
                return line.replacingCharacters(in: range, with: "==")
            }
        } else if lower.contains("forgot a comma") {
            title = "A comma may be missing"
            explanation = "Entries of a list and arguments of a function are separated by commas."
        } else if lower.contains("expected an indented block") {
            title = "The next line has to be indented"
            explanation = "What belongs to `if`, `for`, `def` and the like stands four spaces further in."
        } else if lower.contains("unexpected indent") {
            title = "This line is indented too far"
            explanation = "It starts further in than the lines around it, without an `if`, `for` or `def` above."
            change("Remove the indent") { String($0.drop { $0 == " " || $0 == "\t" }) }
        } else if lower.contains("unindent does not match") || lower.contains("inconsistent use of tabs") {
            title = "The indentation does not line up"
            explanation = "Lines that belong together start at the same place. Use four spaces, not tabs."
        } else if lower.contains("'return' outside function") {
            title = "return stands outside a function"
            explanation = "It only works inside `def`. To show a value in a cell, write its name in the last line."
        } else if lower.contains("cannot assign to") {
            title = "This cannot be given a value"
            explanation = "On the left of `=` stands a name. To compare, write `==`."
        } else {
            explanation = "Look at the marked line and the one above it: a bracket, a comma or a quote is often missing."
        }
    }

    private mutating func explainType(_ text: String, context: Context, swap: (String, String) -> Void) {
        func on(_ pattern: String) -> [String]? { ErrorNote.groups(pattern, text) }
        if let part = on("([A-Za-z_.0-9]+)\\(\\) got an unexpected keyword argument '([^']+)'") {
            let function = part[0].split(separator: ".").last.map(String.init) ?? part[0]
            title = "\(function)() has no argument `\(part[1])`"
            let known = CompletionEngine.argumentNames(of: function, code: context.source, others: context.others)
            if let close = ErrorNote.closest(to: part[1], in: known) {
                explanation = "Did you mean `\(close)`?"
                swap(part[1], close)
            } else {
                explanation = "Check the spelling. Shift+Tab on the function name shows what it takes."
            }
        } else if let part = on("([A-Za-z_.0-9]+)\\(\\) missing (\\d+) required (?:positional|keyword-only) arguments?: (.+)$") {
            title = "\(part[0].split(separator: ".").last ?? "")() needs more"
            explanation = "It was called without: " + part[2].replacingOccurrences(of: "'", with: "`") + "."
        } else if let part = on("([A-Za-z_.0-9]+)\\(\\) takes (.+?) positional arguments? but (\\d+) (?:was|were) given") {
            title = "Too many arguments for \(part[0].split(separator: ".").last ?? "")()"
            explanation = "It takes \(part[1]), but \(part[2]) were given. Inside a class, `self` counts as one."
        } else if let part = on("'([^']+)' object is not callable") {
            title = "This is not a function"
            explanation = part[0] == "module"
                ? "A library was called like a function. Usually something inside it is meant, for example `time.time()`."
                : "The brackets after it call it, but it holds a value of type \(part[0]). Perhaps a variable has the same name as a function, or a `*` is missing."
        } else if let part = on("'([^']+)' object is not subscriptable") {
            title = "Square brackets do not work here"
            explanation = part[0] == "NoneType" ? "The value is None: whatever made it returned nothing."
                : "A value of type \(part[0]) has no entries. To call a function, use round brackets."
        } else if on("can only concatenate str|must be str, not") != nil {
            title = "Text and number cannot be added"
            explanation = "Turn the number into text with `str(…)`, or write an f-string: `f'loss {value}'`."
        } else if let part = on("unsupported operand type\\(s\\) for (.+?): '([^']+)' and '([^']+)'") {
            title = "`\(part[0])` does not work between \(part[1]) and \(part[2])"
            explanation = part[1] == "NoneType" || part[2] == "NoneType" ? "One of the two is None: whatever made it returned nothing."
                : "Convert one of them first, for example with `int(…)` or `float(…)`."
        } else if let part = on("'([^']+)' object is not iterable") {
            title = "There is nothing to go through"
            explanation = part[0] == "int" ? "A number cannot be looped over. Perhaps `range(…)` is missing."
                : "A value of type \(part[0]) cannot be looped over."
        } else {
            title = "This does not fit the type of the value"
            explanation = String(text.prefix(400))
        }
    }

    private mutating func explainValue(_ text: String) {
        func on(_ pattern: String) -> [String]? { ErrorNote.groups(pattern, text) }
        if let part = on("operands could not be broadcast together with shapes (\\([^)]*\\)) (\\([^)]*\\))") {
            title = "The shapes do not match"
            explanation = "One array is \(part[0]), the other \(part[1]). They need the same shape, or a 1 where they differ. For a matrix product use `@`."
        } else if on("matmul: .*mismatch|shapes .* not aligned|incompatible shapes|Matrix size-incompatible") != nil {
            title = "The shapes do not fit for a product"
            explanation = "The number of columns on the left has to equal the number of rows on the right. Print both with `.shape`; often one needs `.T`."
        } else if let part = on("expected (?:min_ndim=\\d+, found ndim=\\d+|shape=(\\([^)]*\\)), found shape=(\\([^)]*\\)))"), !part[0].isEmpty {
            title = "The data does not fit the model"
            explanation = "The model expects \(part[0]) and got \(part[1]). None stands for any number of rows; the rest has to agree."
        } else if on("Expected 2D array, got 1D array") != nil {
            title = "The data needs rows and columns"
            explanation = "It is a plain list of numbers. For one feature write `X.reshape(-1, 1)`, for one sample `X.reshape(1, -1)`."
        } else if let part = on("inconsistent numbers of samples: \\[(\\d+), (\\d+)\\]") {
            title = "X and y differ in length"
            explanation = "One has \(part[0]) rows, the other \(part[1]). Every row of X needs its value in y."
        } else if let part = on("could not convert string to float: '([^']*)'") {
            title = "“\(part[0])” is not a number"
            explanation = "The column or list holds text. Convert or remove it first; `pd.to_numeric(…, errors='coerce')` turns text into NaN."
        } else if let part = on("invalid literal for int\\(\\) with base 10: '([^']*)'") {
            title = "“\(part[0])” is not a whole number"
            explanation = "For numbers with a point, use `float(…)`."
        } else if let part = on("cannot reshape array of size (\\d+) into shape (\\([^)]*\\))") {
            title = "The new shape does not fit"
            explanation = "The array has \(part[0]) numbers, and \(part[1]) needs a different amount. A `-1` lets NumPy work out one side."
        } else if on("[Ii]nput .*contains NaN") != nil {
            title = "The data has gaps"
            explanation = "Some values are missing (NaN). Remove those rows with `dropna()` or fill them with `fillna(…)`."
        } else if on("truth value of (an array|a (Series|DataFrame))") != nil {
            title = "A whole column cannot be true or false"
            explanation = "Between conditions write `&` and `|` with brackets around each, or reduce it with `.any()` or `.all()`."
        } else if on("(not enough|too many) values to unpack") != nil {
            title = "The number of names does not fit"
            explanation = "On the left of `=` there are more or fewer names than values on the right."
        } else {
            title = "The value does not fit here"
            explanation = String(text.prefix(400))
        }
    }

    // MARK: Helpers

    static func replaceWord(_ old: String, with new: String, in line: String) -> String {
        line.replacingOccurrences(of: "(?<![A-Za-z0-9_])\(NSRegularExpression.escapedPattern(for: old))(?![A-Za-z0-9_])",
                                  with: NSRegularExpression.escapedTemplate(for: new), options: .regularExpression)
    }

    /// The most similar name, when it is similar enough to be a typing mistake.
    public static func closest(to word: String, in names: [String]) -> String? {
        let limit = max(1, min(3, word.count / 3))
        var best: (name: String, distance: Int)?
        for name in names where abs(name.count - word.count) <= limit && name != word {
            let distance = word.lowercased() == name.lowercased() ? 0 : distance(word.lowercased(), name.lowercased())
            if distance <= limit, distance < (best?.distance ?? .max) { best = (name: name, distance: distance) }
        }
        guard let best, word.count > 2 || best.distance == 0 else { return nil }
        return best.name
    }

    /// How many letters to change, add, remove or exchange with their neighbour.
    private static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        var rows = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { rows[i][0] = i }
        for j in 0...b.count { rows[0][j] = j }
        guard !a.isEmpty, !b.isEmpty else { return max(a.count, b.count) }
        for i in 1...a.count {
            for j in 1...b.count {
                rows[i][j] = min(rows[i - 1][j] + 1, rows[i][j - 1] + 1, rows[i - 1][j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { rows[i][j] = min(rows[i][j], rows[i - 2][j - 2] + 1) }
            }
        }
        return rows[a.count][b.count]
    }
}

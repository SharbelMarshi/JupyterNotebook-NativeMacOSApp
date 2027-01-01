import Foundation

/// Suggestions the app works out by itself, at once and without a kernel: from
/// the text of the notebook and from what people usually write with the common
/// libraries. Every suggestion is the whole line up to the end of the
/// suggestion, so a name, an argument and a complete line can stand in one list.
public enum CompletionEngine {
    public struct Result: Equatable {
        /// Where the line starts, in UTF-16 units.
        public var start: Int
        public var items: [String]
        /// The suggestions are attributes of something (`name.|`).
        public var isAttribute: Bool
        /// Where the name being typed starts.
        public var nameStart: Int
    }

    /// The user's data: columns of tables, keys of dictionaries, files.
    public struct DataHints {
        /// What the kernel holds, by the name of the variable.
        public var columns: [String: [String]]
        /// The column names of a data file, by the path written in the code.
        public var header: (String) -> [String]
        /// The entries of a folder, by the path written so far; folders end with a slash.
        public var files: (String) -> [String]

        public init(columns: [String: [String]] = [:], header: @escaping (String) -> [String] = { _ in [] },
                    files: @escaping (String) -> [String] = { _ in [] }) {
            self.columns = columns
            self.header = header
            self.files = files
        }
    }

    // MARK: Entry points

    public static func suggest(code: String, cursor: Int, others: [String], data: DataHints = DataHints()) -> Result? {
        guard let place = Place(code: code, cursor: cursor) else { return nil }
        let notebook = Notebook(code: code, others: others, currentLine: place.line)
        var items: [String] = []
        func add(_ text: String) {
            if text.count > place.head.count, text.hasPrefix(place.head), !items.contains(text) { items.append(text) }
        }

        if let quote = place.quote {
            // Inside a string only known values make sense: activation='sigmoid'.
            let inside = place.head[place.head.index(after: quote.index)...]
            let end = place.next == quote.mark ? "" : String(quote.mark)
            for column in notebook.columnsInString(place, data) where column.hasPrefix(inside) && !column.contains(quote.mark) {
                add(String(place.head[...quote.index]) + column + end)
            }
            if let call = place.call, let kinds = Library.fileFunctions[call.name.split(separator: ".").last.map(String.init) ?? ""],
               place.head[..<quote.index].last != "=" || call.arguments.contains("path"), !call.arguments.contains(",") {
                let folder = inside.lastIndex(of: "/").map { String(inside[...$0]) } ?? ""
                for entry in data.files(folder) where (folder + entry).hasPrefix(inside) {
                    let isFolder = entry.hasSuffix("/")
                    guard isFolder || kinds.isEmpty || kinds.contains(entry.split(separator: ".").last.map { $0.lowercased() } ?? "") else { continue }
                    add(String(place.head[...quote.index]) + folder + entry + (isFolder ? "" : end))
                }
            }
            for value in Library.values[argumentName(before: place.head[..<quote.index])] ?? [] where value.hasPrefix(inside) {
                let close = place.next == quote.mark ? "" : String(quote.mark)
                add(String(place.head[...quote.index]) + value + close)
            }
            return items.isEmpty ? nil : Result(start: place.lineStart, items: items, isAttribute: false,
                                                nameStart: place.lineStart + place.head[...quote.index].utf16.count)
        }

        let token = place.token
        let before = String(place.head.dropLast(token.count))
        let result = { (items: [String], name: Substring, attribute: Bool) -> Result in
            Result(start: place.lineStart, items: items, isAttribute: attribute,
                   nameStart: place.lineStart + place.head.utf16.count - name.utf16.count)
        }

        if let dot = token.lastIndex(of: ".") {
            let base = String(token[..<dot])
            let part = token[token.index(after: dot)...]
            guard !base.isEmpty, base.first?.isNumber == false else { return nil }
            for value in Library.values["=" + argumentName(before: Substring(before))] ?? [] where value.hasPrefix(token) {
                add(before + value)
            }
            if part.count >= 1 { lines(place, notebook, add) }
            let columns = notebook.columns(of: base, data).filter { column in
                column.first?.isNumber == false && column.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
            }
            for name in notebook.members(of: base) + (notebook.isTable(base) ? columns : []) where name.hasPrefix(part) {
                let short = place.next == "(" && name.hasSuffix("()") ? String(name.dropLast(2)) : name
                add(before + base + "." + short)
            }
            return result(items, part, true)
        }
        if token.first?.isNumber == true { return nil }

        let call = place.isDefinition ? nil : place.call
        if token.isEmpty {
            // Nothing typed yet: only offer what is very likely.
            if place.head.last == "[" {
                let name = String(place.head.dropLast().reversed().prefix { $0.isLetter || $0.isNumber || $0 == "_" }.reversed())
                for column in notebook.columns(of: name, data) where !column.contains("'") { add(place.head + "'" + column + "'") }
                return items.isEmpty ? nil : result(items, "", false)
            }
            if let call, place.head.last != nil {
                let last = place.head.reversed().first { $0 != " " } ?? "("
                if last == "(", call.arguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    for text in notebook.positional(for: call.name) { add(place.head + text) }
                    if Library.startsWithKeyword.contains(call.name.split(separator: ".").last.map(String.init) ?? "") {
                        for text in notebook.keywords(for: call) { add(place.head + text) }
                    }
                } else if last == "," || (last == "(" && place.head.allSatisfy { $0 == " " }) || place.head.allSatisfy({ $0 == " " }) {
                    let gap = place.head.last == "," ? " " : ""
                    for text in notebook.keywords(for: call) { add(place.head + gap + text) }
                }
            } else {
                let trimmed = place.head.trimmingCharacters(in: .whitespaces)
                if trimmed == "import" || trimmed == "from" || trimmed.hasPrefix("from ") || trimmed == "for" {
                    lines(place, notebook, add)
                }
            }
            return items.isEmpty ? nil : result(items, "", false)
        }

        if let call { for text in notebook.keywords(for: call) where text.hasPrefix(token) { add(before + text) } }
        if let value = Library.values["=" + argumentName(before: Substring(before))] {
            for text in value where text.hasPrefix(token) { add(before + text) }
        }
        if token.count >= 2 || before.trimmingCharacters(in: .whitespaces).hasSuffix("import") {
            lines(place, notebook, add)
        }
        // `from sklearn.metrics import mean…`
        let statement = place.head.trimmingCharacters(in: .whitespaces)
        if statement.hasPrefix("from "), let range = statement.range(of: " import ") {
            let module = statement[statement.index(statement.startIndex, offsetBy: 5)..<range.lowerBound]
                .trimmingCharacters(in: .whitespaces)
            for name in Library.members[module] ?? [] where name.hasPrefix(token) {
                add(before + name.replacingOccurrences(of: "()", with: ""))
            }
            return result(items, token, false)
        }
        guard token.count >= 2, !Library.keywords.contains(String(token)) else {
            return items.isEmpty ? nil : result(items, token, false)
        }
        for name in notebook.names(prefix: token) { add(before + name) }
        for name in Library.commonNames where name.hasPrefix(token) { add(before + name) }
        return result(items, token, false)
    }

    /// Puts names from the kernel or from code analysis behind the app's own
    /// suggestions. `names` are complete names which start at `start`.
    /// When the kernel knows the object, suggestions it does not know are dropped.
    public static func merge(_ local: Result?, names: [String], start: Int, code: String, cursor: Int,
                             others: [String], certain: Bool) -> Result? {
        guard let place = Place(code: code, cursor: cursor) else { return local }
        let offset = start - place.lineStart
        guard offset >= 0, offset <= place.head.utf16.count else { return local }
        let before = String(place.head.utf16.prefix(offset)) ?? ""
        let typed = String(place.head.dropFirst(before.count))
        func bare(_ text: String) -> String { text.hasSuffix("()") ? String(text.dropLast(2)) : text }

        var items = local?.items ?? []
        let known = Set(names.map { before + $0 })
        if certain, local?.isAttribute == true, !names.isEmpty {
            items = items.filter { item in
                let name = item.dropFirst(before.count)
                let isPlain = bare(String(name)).allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
                return !isPlain || known.contains(bare(item))
            }
        }
        let have = Set(items.map(bare))
        let count = Notebook(code: code, others: others, currentLine: place.line).frequency
        var rest = names.filter { $0.count > typed.count && !have.contains(before + $0) }
        let exact = rest.filter { $0.hasPrefix(typed) }
        rest = exact.isEmpty ? rest.filter { $0.lowercased().hasPrefix(typed.lowercased()) } : exact
        // Double underscores only when asked for.
        if !typed.hasPrefix("_") { rest = rest.filter { !$0.hasPrefix("_") } }
        rest.sort { a, b in
            func key(_ s: String) -> (Int, Int, Int, String) {
                (s.hasSuffix("=") ? 0 : 1, -(count[s] ?? 0), s.count, s)
            }
            return key(a) < key(b)
        }
        items += rest.map { before + $0 }
        guard !items.isEmpty else { return nil }
        return Result(start: place.lineStart, items: Array(items.prefix(200)),
                      isAttribute: local?.isAttribute ?? false, nameStart: start)
    }

    // MARK: What errors and hints ask

    /// The call around the cursor: its name, where the name ends, and what is written in the brackets.
    public static func call(code: String, cursor: Int) -> (name: String, nameEnd: Int, written: String)? {
        guard let place = Place(code: code, cursor: cursor), !place.isDefinition, let call = place.call else { return nil }
        let last = call.name.split(separator: ".").last.map(String.init) ?? call.name
        guard !Library.keywords.contains(last), !Library.plainFunctions.contains(call.name) else { return nil }
        return (call.name, cursor - call.arguments.utf16.count - 1, call.arguments)
    }

    /// The parameters of a function that is defined in the notebook.
    public static func ownSignature(of name: String, code: String, others: [String]) -> SignatureHint? {
        Notebook(code: code, others: others, currentLine: -1).signature(of: name)
    }

    static func names(code: String, others: [String]) -> [String] {
        let notebook = Notebook(code: code, others: others, currentLine: -1)
        return notebook.ownNames.sorted() + notebook.frequency.filter { $0.value > 1 }.keys.sorted() + Library.commonNames
    }

    static func defines(_ name: String, in code: String) -> Bool {
        let word = NSRegularExpression.escapedPattern(for: name)
        return code.range(of: "(?m)^(\\s*(def|class)\\s+\(word)\\b|[^#=\\n(]*(?<![A-Za-z0-9_.])\(word)\\s*(,[^=\\n]*)?=(?!=)|\\s*(import|from)\\s.*\\b\(word)\\b)",
                          options: .regularExpression) != nil
    }

    static func importLine(for name: String) -> String? {
        guard Library.usualAliases[name] != nil else {
            return ["os", "re", "json", "math", "random", "time"].contains(name) ? "import " + name : nil
        }
        return Library.lines.first { $0.hasPrefix("import ") && $0.hasSuffix(" as " + name) }
    }

    static func members(ofModule name: String) -> [String] {
        (Library.members[name] ?? Library.members["tensorflow." + name] ?? []).map { $0.replacingOccurrences(of: "()", with: "") }
    }

    static func members(of base: String, code: String, others: [String]) -> [String] {
        Notebook(code: code, others: others, currentLine: -1).members(of: base, onlyUsual: true)
            .map { $0.replacingOccurrences(of: "()", with: "") }
    }

    static func argumentNames(of function: String, code: String, others: [String]) -> [String] {
        Notebook(code: code, others: others, currentLine: -1).keywords(for: (name: function, arguments: ""))
            .map { String($0.prefix { $0 != "=" }) }
    }

    // MARK: Whole lines

    private static func lines(_ place: Place, _ notebook: Notebook, _ add: (String) -> Void) {
        let head = place.head
        let indent = String(head.prefix { $0 == " " })
        let typed = String(head.dropFirst(indent.count))
        guard typed.count >= 2 else { return }
        let isImport = "import ".hasPrefix(typed) || "from ".hasPrefix(typed) || typed.hasPrefix("import ") || typed.hasPrefix("from ")
        if !isImport, typed.count >= 5 {
            // A line like one that is already in the notebook, the latest first.
            for line in notebook.lines.reversed() where line.count > typed.count + 2 && line.count < 120 && line.hasPrefix(typed) {
                add(indent + line)
            }
        }
        for line in Library.lines where line.hasPrefix(typed) && line != typed {
            if isImport, notebook.hasLine(line) { continue }
            add(indent + line)
        }
    }

    /// The name of the argument a value belongs to: `activation` in `activation=`.
    private static func argumentName(before text: Substring) -> String {
        var rest = text
        while let last = rest.last, last == " " || last == "[" { rest = rest.dropLast() }
        // Later entries of a list: metrics=['accuracy', '…
        if let open = rest.lastIndex(of: "["), !rest[open...].contains("]"), rest[..<open].last == "=" { rest = rest[..<open] }
        guard rest.last == "=" else { return "" }
        rest = rest.dropLast()
        while rest.last == " " { rest = rest.dropLast() }
        return String(rest.reversed().prefix { $0.isLetter || $0.isNumber || $0 == "_" }.reversed())
    }
}

/// Where the cursor is.
private struct Place {
    var lineStart = 0
    var line = 0
    /// The line up to the cursor.
    var head = ""
    var next: Character?
    /// The dotted name in front of the cursor.
    var token: Substring = ""
    /// The string the cursor is in.
    var quote: (mark: Character, index: String.Index)?
    /// The call the cursor is in: its name and what is written in it so far.
    var call: (name: String, arguments: String)?
    var isDefinition = false

    init?(code: String, cursor: Int) {
        let ns = code as NSString
        guard cursor >= 0, cursor <= ns.length else { return nil }
        let before = ns.substring(to: cursor)
        next = ns.substring(from: cursor).first
        let parts = before.split(separator: "\n", omittingEmptySubsequences: false)
        head = String(parts.last ?? "")
        line = parts.count - 1
        lineStart = cursor - head.utf16.count
        let start = head.trimmingCharacters(in: .whitespaces)
        if start.hasPrefix("%") || start.hasPrefix("!") || start.hasPrefix("#") || code.hasPrefix("%%") { return nil }
        // Inside a text of several lines there is nothing to suggest.
        for mark in ["\"\"\"", "'''"] where before.components(separatedBy: mark).count % 2 == 0 { return nil }

        var open: (Character, String.Index)?
        var escaped = false
        for index in head.indices {
            let c = head[index]
            if let current = open {
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == current.0 { open = nil }
            } else if c == "\"" || c == "'" {
                open = (c, index)
            } else if c == "#" {
                return nil
            }
        }
        if let open { quote = (mark: open.0, index: open.1) }
        token = head[(head.lastIndex { !($0.isLetter || $0.isNumber || $0 == "_" || $0 == ".") }.map { head.index(after: $0) } ?? head.startIndex)...]
        isDefinition = start.hasPrefix("def ") || start.hasPrefix("class ")

        // Walk back to the bracket that is still open.
        var depth = 0
        var string: Character?
        let text = Array(before.suffix(3000))
        var i = text.count - 1 - (quote == nil ? 0 : head[quote!.index...].count)
        while i >= 0 {
            let c = text[i]
            if let mark = string {
                if c == mark, i == 0 || text[i - 1] != "\\" { string = nil }
            } else if c == "\"" || c == "'" {
                string = c
            } else if c == ")" || c == "]" || c == "}" {
                depth += 1
            } else if c == "[" || c == "{" || c == "(" {
                if depth == 0 {
                    guard c == "(" else { break }
                    var j = i - 1
                    while j >= 0, text[j].isLetter || text[j].isNumber || text[j] == "_" || text[j] == "." { j -= 1 }
                    let name = String(text[(j + 1)..<i])
                    if !name.isEmpty { call = (name: name, arguments: String(text[(i + 1)...])) }
                    break
                }
                depth -= 1
            }
            i -= 1
        }
    }
}

/// What the text of the notebook says about its names.
private struct Notebook {
    private(set) var lines: [String] = []
    private(set) var frequency: [String: Int] = [:]
    private var lastSeen: [String: Int] = [:]
    /// What a name stands for: `np` → `numpy`, `Dense` → `tensorflow.keras.layers.Dense`.
    private var modules: [String: String] = [:]
    private var assignments: [String: String] = [:]
    private var used: [String: [String]] = [:]
    private var functions: [String: [String]] = [:]
    private var definitions: [String: [String]] = [:]
    /// Columns made in the code: `table['new'] = …`.
    private var added: [String: [String]] = [:]

    init(code: String, others: [String], currentLine: Int) {
        // The other cells stay the same while one is typed in, so they are read once.
        Notebook.lock.lock()
        if let cached = Notebook.cache, cached.others == others {
            self = cached.notebook
        } else {
            for text in others { read(cell: text, skip: nil) }
            Notebook.cache = (others: others, notebook: self)
        }
        Notebook.lock.unlock()
        read(cell: code, skip: currentLine)
    }

    private static let lock = NSLock()
    private static var cache: (others: [String], notebook: Notebook)?
    private var position = 0

    private mutating func read(cell: String, skip: Int?) {
        guard !cell.hasPrefix("%%") else { return }
        for (number, raw) in cell.split(separator: "\n", omittingEmptySubsequences: false).enumerated() where number != skip {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("%") || line.hasPrefix("!") { continue }
            position += 1
            read(line, position)
        }
    }

    private mutating func read(_ line: String, _ position: Int) {
        if line.filter({ $0 == "(" }).count == line.filter({ $0 == ")" }).count { lines.append(line) }
        // Names, and what is written after their dots; not inside strings.
        var quote: Character?
        var word = ""
        var chain: [String] = []
        func isWord(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" }
        func finish(_ next: Character?) {
            if !word.isEmpty, word.first?.isNumber == false {
                if chain.isEmpty { frequency[word, default: 0] += 1; lastSeen[word] = position } else {
                    frequency[word, default: 0] += 1
                    let base = chain.joined(separator: ".")
                    if used[base]?.contains(word) != true { used[base, default: []].append(word) }
                }
                if next == "." { chain.append(word) } else { chain = [] }
            } else if next != "." { chain = [] }
            word = ""
        }
        for c in line {
            if let mark = quote { if c == mark { quote = nil }; continue }
            if c == "\"" || c == "'" { finish(nil); quote = c; continue }
            if c == "#" { break }
            if isWord(c) { word.append(c) } else { finish(c) }
        }
        finish(nil)

        if line.hasPrefix("import ") {
            for part in line.dropFirst(7).split(separator: ",") {
                let words = part.split(separator: " ").map(String.init)
                if words.count >= 3, words[1] == "as" { modules[words[2]] = words[0] } else if let name = words.first {
                    modules[String(name.split(separator: ".")[0])] = String(name.split(separator: ".")[0])
                }
            }
        } else if line.hasPrefix("from "), let range = line.range(of: " import ") {
            let module = line[line.index(line.startIndex, offsetBy: 5)..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            for part in line[range.upperBound...].split(separator: ",") {
                let words = part.split(whereSeparator: { " ()".contains($0) }).map(String.init)
                guard let name = words.first else { continue }
                modules[words.count >= 3 && words[1] == "as" ? words[2] : name] = module + "." + name
            }
        } else if line.hasPrefix("def "), let open = line.firstIndex(of: "("), let close = line.lastIndex(of: ")"), open < close {
            let name = line[line.index(line.startIndex, offsetBy: 4)..<open].trimmingCharacters(in: .whitespaces)
            definitions[name] = line[line.index(after: open)..<close].split(separator: ",").map(String.init)
            functions[name] = line[line.index(after: open)..<close].split(separator: ",").compactMap {
                let parameter = $0.split(whereSeparator: { ":= ".contains($0) }).first.map(String.init) ?? ""
                return parameter.isEmpty || parameter == "self" || parameter.hasPrefix("*") ? nil : parameter
            }
        } else if let equals = line.firstIndex(of: "="), line.index(after: equals) < line.endIndex,
                  line[line.index(after: equals)] != "=" {
            let left = line[..<equals].trimmingCharacters(in: .whitespaces)
            let right = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if left.allSatisfy({ isWord($0) || $0 == "." }) { assignments[left] = right } else if right.contains("subplots(") {
                let names = left.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                if names.count == 2 { assignments[names[0]] = "@figure"; assignments[names[1]] = "@axes" }
            } else if left.hasSuffix("]"), let open = left.firstIndex(of: "["), left[..<open].allSatisfy(isWord),
                      let key = Notebook.firstString(String(left[open...])), left.filter({ $0 == "[" }).count == 1 {
                added[String(left[..<open]), default: []].append(key)
            }
        }
    }

    func hasLine(_ line: String) -> Bool {
        if lines.contains(line) { return true }
        // `import numpy as np` is also there when numpy came in another way.
        let words = line.split(separator: " ").map(String.init)
        if words.count >= 2, words[0] == "import" { return modules.values.contains(words[1]) }
        if words.count >= 4, words[0] == "from" { return modules.values.contains(words[1] + "." + words[3]) }
        return false
    }

    /// The full name of a dotted name: `tf.keras` → `tensorflow.keras`.
    private func resolve(_ name: String) -> String {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard let first = parts.first else { return name }
        let module = modules[first] ?? Library.usualAliases[first] ?? first
        let full = ([module] + parts.dropFirst()).joined(separator: ".")
        return full.hasPrefix("keras") ? "tensorflow." + full : full
    }

    func members(of base: String, onlyUsual: Bool = false) -> [String] {
        var result = onlyUsual ? [] : used[base] ?? []
        result.sort { (frequency[$0] ?? 0) > (frequency[$1] ?? 0) }
        let usual = Library.members[resolve(base)] ?? type(of: base, depth: 0).flatMap { Library.members[$0] } ?? []
        // What this notebook already does with the object, then what is usual.
        for name in usual {
            let bare = name.hasSuffix("()") ? String(name.dropLast(2)) : name
            if let index = result.firstIndex(of: bare) { result[index] = name } else { result.append(name) }
        }
        return result
    }

    /// Names this notebook gives a meaning to.
    var ownNames: Set<String> { Set(assignments.keys).union(modules.keys).union(functions.keys) }

    func signature(of name: String) -> SignatureHint? {
        definitions[name].map { SignatureHint(name: name, parameters: $0) }
    }

    func isTable(_ name: String) -> Bool { type(of: name, depth: 0) == "@frame" }

    /// The columns of a table or the keys of a dictionary: from the kernel, or
    /// from the code when nothing has run yet.
    func columns(of name: String, _ data: CompletionEngine.DataHints, depth: Int = 0) -> [String] {
        guard depth < 5, !name.isEmpty else { return [] }
        var result = data.columns[name] ?? []
        if result.isEmpty, let value = assignments[name] {
            let callee = String(value.prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." })
            let full = resolve(callee)
            if full == "pandas.read_csv" || full == "pandas.read_table" {
                if let path = Notebook.firstString(value) { result = data.header(path) }
            } else if full == "pandas.DataFrame" || value.hasPrefix("{") {
                result = Notebook.keys(value)
            } else if !callee.isEmpty, callee != name {
                let base = String(callee.split(separator: ".").first ?? "")
                if base != name { result = columns(of: base, data, depth: depth + 1) }
            }
        }
        for extra in added[name] ?? [] where !result.contains(extra) { result.append(extra) }
        return result
    }

    /// The columns that fit the string the cursor is in.
    func columnsInString(_ place: Place, _ data: CompletionEngine.DataHints) -> [String] {
        guard let quote = place.quote else { return [] }
        let before = String(place.head[..<quote.index])
        // table['…, table[['a', '…, table.loc[rows, '…
        if let range = before.range(of: "[A-Za-z_][A-Za-z0-9_]*(\\.loc)?\\[(\\[[^\\]]*|[^\\[\\]]*,\\s*)?$", options: .regularExpression) {
            let name = String(before[range].prefix { $0.isLetter || $0.isNumber || $0 == "_" })
            let found = columns(of: name, data)
            if !found.isEmpty { return found }
        }
        guard let call = place.call else { return [] }
        let parts = call.name.split(separator: ".").map(String.init)
        if parts.count >= 2, Library.columnMethods.contains(parts[parts.count - 1]) || parts.contains("plot") {
            return columns(of: parts[0], data)
        }
        // seaborn: sns.scatterplot(data=table, x='…
        if let range = call.arguments.range(of: "data\\s*=\\s*[A-Za-z_][A-Za-z0-9_]*", options: .regularExpression) {
            return columns(of: String(call.arguments[range].split(separator: "=").last ?? "").trimmingCharacters(in: .whitespaces), data)
        }
        return []
    }

    private static func firstString(_ text: String) -> String? {
        guard let start = text.firstIndex(where: { $0 == "'" || $0 == "\"" }),
              let end = text[text.index(after: start)...].firstIndex(of: text[start]) else { return nil }
        return String(text[text.index(after: start)..<end])
    }

    private static func keys(_ text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: "['\"]([^'\"]+)['\"]\\s*:") else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
    }

    /// A rough type, from how the name was assigned or what it is called.
    private func type(of name: String, depth: Int) -> String? {
        guard depth < 4 else { return nil }
        guard let value = assignments[name] else {
            return modules[name] == nil ? Library.usualTypes[name] : nil
        }
        if value.hasPrefix("@") { return value }
        guard let first = value.first else { return nil }
        if first == "[" { return "@list" }
        if first == "{" { return value.contains(":") || value == "{}" ? "@dict" : nil }
        if "\"'".contains(first) || value.hasPrefix("f\"") || value.hasPrefix("f'") { return "@str" }
        let callee = String(value.prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." })
        guard !callee.isEmpty else { return nil }
        let rest = value.dropFirst(callee.count)
        guard rest.first == "(" else {
            return rest.isEmpty || "[".contains(rest.first!) ? type(of: callee, depth: depth + 1) : nil
        }
        let full = resolve(callee)
        if let known = Library.returns[full] { return known }
        let last = callee.split(separator: ".").last.map(String.init) ?? ""
        if full.hasPrefix("numpy.") { return "@array" }
        if full.hasPrefix("sklearn."), last.first?.isUppercase == true { return "@estimator" }
        if last == "Sequential", !full.hasPrefix("torch") { return "@model" }
        if full.hasPrefix("tensorflow.keras"), last == "Model" { return "@model" }
        if last == "fit", callee.contains(".") {
            return type(of: String(callee.dropLast(4)), depth: depth + 1) == "@model" ? "@history" : nil
        }
        if last == "predict" { return "@array" }
        if callee.contains("."), let owner = type(of: String(callee.dropLast(last.count + 1)), depth: depth + 1) {
            if owner == "@frame", Library.frameToFrame.contains(last) { return "@frame" }
            if owner == "@array" { return "@array" }
        }
        return nil
    }

    func names(prefix: Substring) -> [String] {
        let own = Set(assignments.keys).union(modules.keys).union(functions.keys)
        return lastSeen.keys
            .filter { $0.count > prefix.count && $0.hasPrefix(prefix) && !Library.keywords.contains($0) }
            .sorted { a, b in
                func key(_ s: String) -> (Int, Int, String) {
                    (own.contains(s) ? 0 : 1, -(min(frequency[s] ?? 0, 5) * 3 + (lastSeen[s] ?? 0)), s)
                }
                return key(a) < key(b)
            }
    }

    func keywords(for call: (name: String, arguments: String)) -> [String] {
        let last = call.name.split(separator: ".").last.map(String.init) ?? call.name
        let original = modules[last]?.split(separator: ".").last.map(String.init) ?? last
        var all = Library.arguments[original] ?? []
        if let own = functions[last] {
            // Arguments given by position are done.
            var depth = 0
            let given = call.arguments.reduce(0) { count, c in
                if "([{".contains(c) { depth += 1 } else if ")]}".contains(c) { depth -= 1 }
                return c == "," && depth == 0 ? count + 1 : count
            }
            all = own.dropFirst(given).map { $0 + "=" }
        }
        let first = call.arguments.prefix { $0 != "," }
        let hasFirst = call.arguments.contains(",") && !first.contains("=")
        return all.filter { item in
            let name = item.prefix { $0 != "=" }
            // The first argument is usually given without its name: sort_values('price', …
            if hasFirst, Library.firstArguments[original] == String(name) { return false }
            return call.arguments.range(of: "\\b\(name)\\s*=", options: .regularExpression) == nil
        }
    }

    /// The arguments nearly everybody gives first: `fit(X_train, y_train`.
    func positional(for name: String) -> [String] {
        let last = name.split(separator: ".").last.map(String.init) ?? name
        func first(_ pairs: [[String]]) -> [String] {
            pairs.first { $0.allSatisfy { assignments[$0] != nil || lastSeen[$0] != nil } }.map { [$0.joined(separator: ", ")] } ?? []
        }
        switch last {
        case "fit": return first([["X_train", "y_train"], ["x_train", "y_train"], ["X", "y"], ["x", "y"]])
        case "evaluate", "score": return first([["X_test", "y_test"], ["x_test", "y_test"], ["X", "y"], ["x", "y"]])
        case "predict": return first([["X_test"], ["x_test"], ["X"], ["x"]])
        case "train_test_split": return first([["X", "y"], ["x", "y"]])
        default: return []
        }
    }
}

/// What people usually write. The order is the order of the suggestions.
private enum Library {
    private static func list(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
    }

    static let keywords = Set(list("""
    False None True and as assert async await break class continue def del elif else except finally for from \
    global if import in is lambda nonlocal not or pass raise return try while with yield
    """))

    static let commonNames = list("""
    print range len enumerate return import isinstance sorted input open list dict tuple str int float bool set zip map filter \
    sum min max abs round reversed any all type super lambda continue break while with else elif except finally \
    raise yield assert global nonlocal class True False None hasattr getattr setattr format ValueError TypeError KeyError \
    IndexError RuntimeError Exception FileNotFoundError ZeroDivisionError NotImplementedError staticmethod classmethod property
    """)

    static let usualAliases = ["np": "numpy", "pd": "pandas", "plt": "matplotlib.pyplot", "tf": "tensorflow",
                               "sns": "seaborn", "keras": "tensorflow.keras", "nn": "torch.nn", "F": "torch.nn.functional"]

    static let usualTypes = ["df": "@frame", "model": "@model", "ax": "@axes", "axes": "@axes", "fig": "@figure",
                             "history": "@history"]

    static let lines = [
        "import numpy as np", "import pandas as pd", "import matplotlib.pyplot as plt", "import tensorflow as tf",
        "import seaborn as sns", "import torch", "import os", "import random", "import time", "import math", "import re", "import json",
        "from sklearn.model_selection import train_test_split", "from sklearn.metrics import accuracy_score",
        "from sklearn.metrics import mean_squared_error", "from sklearn.metrics import confusion_matrix",
        "from sklearn.preprocessing import StandardScaler", "from sklearn.linear_model import LinearRegression",
        "from sklearn.linear_model import LogisticRegression", "from sklearn.datasets import load_iris",
        "from sklearn.neighbors import KNeighborsClassifier", "from sklearn.tree import DecisionTreeClassifier",
        "from sklearn.ensemble import RandomForestClassifier", "from sklearn.cluster import KMeans",
        "from sklearn.decomposition import PCA", "from sklearn.svm import SVC",
        "from tensorflow.keras.models import Sequential", "from tensorflow.keras.layers import Dense",
        "from tensorflow.keras.optimizers import Adam", "from tensorflow.keras import layers",
        "from collections import defaultdict", "from collections import Counter", "from pathlib import Path",
        "X_train, X_test, y_train, y_test = train_test_split(X, y, test_size=0.2, random_state=42)",
        "for i in range(10):", "if __name__ == '__main__':", "while True:",
    ]

    static let members: [String: [String]] = [
        "numpy": list("""
        array arange linspace zeros ones random mean sum dot reshape exp sqrt std max min argmax argmin where concatenate \
        float32 float64 int32 abs round log sin cos pi eye full zeros_like ones_like empty transpose matmul linalg vstack hstack stack \
        unique sort argsort clip var median power maximum minimum newaxis expand_dims squeeze isnan nan inf cumsum diff meshgrid \
        allclose array_equal percentile tanh sign loadtxt savetxt load save
        """),
        "numpy.random": list("seed rand randn randint normal uniform choice shuffle permutation default_rng random"),
        "numpy.linalg": list("norm inv det eig solve svd pinv matrix_rank eigh"),
        "pandas": list("""
        read_csv DataFrame Series read_excel concat merge to_datetime get_dummies isna notna read_json read_parquet \
        cut date_range to_numeric pivot_table read_html read_sql qcut Timestamp set_option
        """),
        "matplotlib.pyplot": list("""
        plot show() figure xlabel ylabel title legend() grid(True) subplot subplots scatter hist bar imshow savefig axis \
        xlim ylim colorbar() tight_layout() axhline axvline xticks yticks plot_surface contourf contour errorbar fill_between \
        boxplot pie text annotate close() semilogy style suptitle
        """),
        "seaborn": list("heatmap pairplot scatterplot histplot lineplot barplot boxplot countplot set_theme() kdeplot violinplot load_dataset"),
        "tensorflow": list("""
        keras constant Variable reduce_mean reduce_sum GradientTape matmul random cast reshape data function nn zeros ones \
        float32 square convert_to_tensor argmax math config __version__
        """),
        "tensorflow.keras": list("Sequential layers Input Model optimizers losses datasets utils models callbacks activations metrics regularizers applications preprocessing"),
        "tensorflow.keras.models": list("Sequential Model load_model"),
        "tensorflow.keras.layers": list("""
        Dense Dropout Conv2D Flatten MaxPooling2D Input LSTM BatchNormalization Embedding GRU Activation GlobalAveragePooling2D \
        AveragePooling2D Reshape Conv1D SimpleRNN Bidirectional Concatenate Add Conv2DTranspose Rescaling RandomFlip LeakyReLU
        """),
        "tensorflow.keras.optimizers": list("Adam SGD RMSprop Adagrad AdamW Nadam Adadelta"),
        "tensorflow.keras.losses": list("BinaryCrossentropy MeanSquaredError CategoricalCrossentropy SparseCategoricalCrossentropy MeanAbsoluteError Huber"),
        "tensorflow.keras.callbacks": list("EarlyStopping ModelCheckpoint ReduceLROnPlateau TensorBoard LearningRateScheduler"),
        "tensorflow.keras.datasets": list("mnist fashion_mnist cifar10 cifar100 imdb california_housing"),
        "tensorflow.keras.datasets.mnist": ["load_data()"],
        "tensorflow.keras.utils": list("to_categorical plot_model image_dataset_from_directory set_random_seed"),
        "tensorflow.keras.regularizers": list("l2 l1 l1_l2"),
        "sklearn": list("model_selection metrics preprocessing linear_model datasets tree ensemble cluster decomposition svm neighbors pipeline"),
        "sklearn.model_selection": list("train_test_split GridSearchCV cross_val_score KFold StratifiedKFold RandomizedSearchCV learning_curve"),
        "sklearn.metrics": list("""
        accuracy_score mean_squared_error confusion_matrix classification_report r2_score f1_score precision_score recall_score \
        mean_absolute_error roc_auc_score roc_curve ConfusionMatrixDisplay silhouette_score log_loss auc
        """),
        "sklearn.preprocessing": list("StandardScaler MinMaxScaler OneHotEncoder LabelEncoder PolynomialFeatures normalize OrdinalEncoder RobustScaler"),
        "sklearn.linear_model": list("LinearRegression LogisticRegression Ridge Lasso Perceptron SGDClassifier SGDRegressor ElasticNet"),
        "sklearn.datasets": list("load_iris load_digits make_blobs make_moons make_classification make_regression load_wine load_breast_cancer fetch_california_housing make_circles fetch_openml"),
        "sklearn.tree": list("DecisionTreeClassifier plot_tree DecisionTreeRegressor export_text"),
        "sklearn.ensemble": list("RandomForestClassifier RandomForestRegressor GradientBoostingClassifier AdaBoostClassifier VotingClassifier BaggingClassifier"),
        "sklearn.cluster": list("KMeans DBSCAN AgglomerativeClustering"),
        "sklearn.decomposition": list("PCA TruncatedSVD NMF"),
        "sklearn.svm": list("SVC SVR LinearSVC"),
        "sklearn.neighbors": list("KNeighborsClassifier KNeighborsRegressor NearestNeighbors"),
        "sklearn.pipeline": list("Pipeline make_pipeline"),
        "torch": list("tensor nn optim no_grad() zeros ones randn rand device cuda save load float32 manual_seed from_numpy cat stack mean sum matmul relu sigmoid utils"),
        "torch.nn": list("Module Linear ReLU Sequential Conv2d CrossEntropyLoss MSELoss BCELoss Dropout Sigmoid MaxPool2d Flatten BatchNorm2d Softmax LSTM Embedding functional"),
        "torch.optim": list("Adam SGD AdamW RMSprop"),
        "os": list("path listdir makedirs getcwd() environ join remove mkdir rename walk system"),
        "os.path": list("join exists basename dirname isfile isdir splitext abspath getsize"),
        "random": list("randint random() choice shuffle seed uniform sample gauss"),
        "time": list("time() sleep perf_counter() strftime"),
        "math": list("sqrt pi sin cos exp log floor ceil pow e fabs tan log2 log10 inf factorial gcd isclose"),
        "json": list("load dump loads dumps"),
        "re": list("sub findall match search compile split fullmatch"),
        "@frame": list("""
        head() describe() info() columns shape iloc loc groupby drop dropna() fillna plot isnull() values merge apply sort_values \
        value_counts() corr() to_csv dtypes copy() mean() sum() reset_index() set_index rename astype index tail() hist() sample \
        query pivot_table nunique() unique() T max() min() std() duplicated() drop_duplicates() iterrows() to_numpy() select_dtypes
        """),
        "@array": list("shape reshape mean() sum() max() min() T dtype astype argmax() argmin() std() flatten() copy() dot ndim size tolist() ravel() transpose() squeeze() round"),
        "@model": list("fit compile predict summary() evaluate add layers get_weights() save weights set_weights load_weights trainable_variables"),
        "@estimator": list("fit predict score coef_ intercept_ transform fit_transform predict_proba classes_ feature_importances_ get_params()"),
        "@history": list("history epoch params"),
        "@axes": list("plot set_title set_xlabel set_ylabel legend() grid(True) scatter bar hist imshow set_xlim set_ylim set_xticks axhline axvline text annotate axis"),
        "@figure": list("suptitle savefig add_subplot colorbar tight_layout() show()"),
        "@list": list("append extend pop() insert remove sort() index reverse() count copy() clear()"),
        "@dict": list("items() keys() values() get update pop setdefault copy() clear()"),
        "@str": list("split() strip() replace join lower() upper() format startswith endswith find isdigit() count title() splitlines()"),
    ]

    static let returns = [
        "pandas.read_csv": "@frame", "pandas.DataFrame": "@frame", "pandas.read_excel": "@frame", "pandas.concat": "@frame",
        "pandas.merge": "@frame", "pandas.read_json": "@frame", "pandas.read_parquet": "@frame", "pandas.get_dummies": "@frame",
        "matplotlib.pyplot.figure": "@figure", "matplotlib.pyplot.subplot": "@axes", "matplotlib.pyplot.gca": "@axes",
        "list": "@list", "sorted": "@list", "dict": "@dict", "str": "@str", "input": "@str", "seaborn.load_dataset": "@frame",
        "tensorflow.keras.models.load_model": "@model",
    ]

    static let frameToFrame = Set(list("head tail drop dropna fillna copy merge sort_values reset_index set_index rename astype query sample describe corr apply drop_duplicates select_dtypes"))

    static let columnMethods = Set(list("""
    groupby sort_values drop set_index pivot pivot_table merge dropna drop_duplicates value_counts agg hist boxplot \
    get pop rename fillna astype nlargest nsmallest corrwith insert melt
    """))

    /// Functions that take the path of a file, and the kinds they read.
    static let fileFunctions: [String: [String]] = [
        "read_csv": ["csv", "tsv", "txt"], "read_table": ["tsv", "txt", "csv"], "read_excel": ["xlsx", "xls"], "read_json": ["json"],
        "read_parquet": ["parquet"], "open": [], "loadtxt": ["txt", "csv", "dat"], "genfromtxt": ["txt", "csv", "dat"],
        "load": ["npy", "npz", "json", "pt", "pth", "pkl"], "load_model": ["keras", "h5"], "imread": ["png", "jpg", "jpeg", "tif", "bmp"],
        "Path": [], "listdir": [], "read_html": ["html"], "load_weights": ["h5", "keras"],
    ]

    /// Functions everybody knows; a hint would only be in the way.
    static let plainFunctions = Set(list("print len str int float bool list set tuple dict type range abs min max sum input super isinstance"))

    static let firstArguments = [
        "sort_values": "by", "Dense": "units", "Conv2D": "filters", "LSTM": "units", "Adam": "learning_rate", "SGD": "learning_rate",
        "RMSprop": "learning_rate", "PCA": "n_components", "KMeans": "n_clusters", "KNeighborsClassifier": "n_neighbors",
        "normal": "loc", "uniform": "low", "scatter": "", "make_blobs": "n_samples", "make_moons": "n_samples", "SVC": "C",
        "figure": "", "compile": "optimizer", "RandomForestClassifier": "n_estimators", "Input": "shape", "drop": "", "EarlyStopping": "monitor",
    ]

    static let startsWithKeyword = Set(["compile", "figure", "savefig"])

    /// Named arguments in the order they are usually given.
    static let arguments: [String: [String]] = [
        "Dense": ["activation='", "units=", "input_shape=", "kernel_regularizer=", "use_bias=", "kernel_initializer=", "name="],
        "Conv2D": ["filters=", "kernel_size=(3, 3)", "activation='relu'", "padding='same'", "strides=", "input_shape="],
        "LSTM": ["return_sequences=True", "units=", "dropout=", "activation="],
        "Input": ["shape="],
        "compile": ["optimizer='adam'", "loss='", "metrics=['accuracy']"],
        "fit": ["epochs=", "verbose=0", "batch_size=32", "validation_data=", "validation_split=0.2", "callbacks=", "shuffle="],
        "evaluate": ["verbose=0", "batch_size="], "predict": ["verbose=0", "batch_size="],
        "Adam": ["learning_rate=0.001", "beta_1=", "beta_2="],
        "SGD": ["learning_rate=0.01", "momentum=0.9", "nesterov=True"],
        "RMSprop": ["learning_rate=0.001", "rho="],
        "EarlyStopping": ["monitor='val_loss'", "patience=5", "restore_best_weights=True", "min_delta="],
        "train_test_split": ["test_size=0.2", "random_state=42", "stratify=y", "shuffle=True"],
        "plot": ["label='", "color='", "marker='o'", "linestyle='--'", "linewidth=2", "alpha=0.5"],
        "scatter": ["c=", "s=", "alpha=0.5", "label='", "color='", "cmap='viridis'", "marker='o'"],
        "hist": ["bins=30", "alpha=0.5", "color='", "label='", "density=True", "edgecolor='black'"],
        "bar": ["color='", "width=", "label='", "alpha="],
        "figure": ["figsize=(8, 5)", "dpi="], "subplots": ["figsize=(10, 4)", "nrows=", "ncols=", "sharex=True", "sharey=True"],
        "imshow": ["cmap='gray'", "interpolation='nearest'", "aspect='auto'"],
        "savefig": ["dpi=300", "bbox_inches='tight'"], "legend": ["loc='best'"], "grid": ["alpha=0.3"],
        "xlabel": ["fontsize="], "ylabel": ["fontsize="], "title": ["fontsize="],
        "array": ["dtype="], "zeros": ["dtype="], "ones": ["dtype="], "linspace": ["num="], "arange": ["dtype="],
        "sum": ["axis=0"], "mean": ["axis=0"], "max": ["axis=0"], "min": ["axis=0"], "std": ["axis=0"], "argmax": ["axis=1"],
        "concatenate": ["axis=0"], "normal": ["loc=0", "scale=1", "size="], "uniform": ["low=0", "high=1", "size="], "randint": ["size="],
        "read_csv": ["sep=','", "header=None", "names=", "index_col=0", "usecols=", "encoding='utf-8'", "parse_dates="],
        "DataFrame": ["columns=", "index="], "drop": ["columns=", "axis=1", "inplace=True"], "to_csv": ["index=False"],
        "sort_values": ["by='", "ascending=False"], "merge": ["on='", "how='left'"], "concat": ["axis=0", "ignore_index=True"],
        "LogisticRegression": ["max_iter=1000", "C=1.0", "random_state=42"],
        "RandomForestClassifier": ["n_estimators=100", "max_depth=", "random_state=42"],
        "DecisionTreeClassifier": ["max_depth=3", "random_state=42", "criterion='gini'"],
        "KNeighborsClassifier": ["n_neighbors=5"], "KMeans": ["n_clusters=3", "random_state=42", "n_init=10"],
        "PCA": ["n_components=2"], "SVC": ["kernel='rbf'", "C=1.0", "gamma='scale'"],
        "GridSearchCV": ["cv=5", "scoring='accuracy'", "n_jobs=-1"], "make_blobs": ["n_samples=100", "centers=3", "random_state=42"],
        "make_moons": ["n_samples=100", "noise=0.1", "random_state=42"], "heatmap": ["annot=True", "cmap='coolwarm'", "fmt='.2f'"],
        "print": ["end=''", "sep=', '"], "open": ["encoding='utf-8'"], "sorted": ["key=lambda x: x", "reverse=True"],
        "round": ["decimals="], "dump": ["indent=2"], "dumps": ["indent=2"],
    ]

    /// The values of an argument; with "=" in front, values that are not strings.
    static let values: [String: [String]] = [
        "activation": ["relu", "sigmoid", "softmax", "tanh", "linear", "elu", "gelu"],
        "optimizer": ["adam", "sgd", "rmsprop", "adamw"],
        "loss": ["binary_crossentropy", "mse", "sparse_categorical_crossentropy", "categorical_crossentropy", "mean_squared_error", "mae"],
        "metrics": ["accuracy", "mae", "mse"], "padding": ["same", "valid"], "monitor": ["val_loss", "val_accuracy", "loss"],
        "kernel": ["rbf", "linear", "poly"], "cmap": ["viridis", "gray", "coolwarm", "plasma", "Blues"],
        "color": ["blue", "red", "green", "orange", "black", "gray", "purple"], "c": ["blue", "red", "green", "black"],
        "linestyle": ["--", "-", ":", "-."], "marker": ["o", "x", "s", "^", "."], "loc": ["best", "upper right", "lower right", "upper left"],
        "how": ["left", "inner", "outer", "right"], "kernel_initializer": ["he_normal", "glorot_uniform", "zeros", "random_normal"],
        "encoding": ["utf-8", "latin-1"], "criterion": ["gini", "entropy"], "scoring": ["accuracy", "f1", "neg_mean_squared_error"],
        "=dtype": ["np.float32", "np.int32", "np.float64", "float", "int"],
        "=inplace": ["True"], "=shuffle": ["True", "False"], "=use_bias": ["False", "True"], "=ascending": ["False", "True"],
    ]
}

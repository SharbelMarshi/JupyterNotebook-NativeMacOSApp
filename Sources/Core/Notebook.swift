import Foundation

public enum CellKind: String {
    case code
    case markdown
    case raw
}

/// One cell of a notebook file.
public struct CellData: Equatable {
    public var id: String
    public var kind: CellKind
    public var source: String
    public var metadata: [String: JSONValue]
    public var outputs: [JSONValue]
    public var executionCount: Int?
    public var attachments: JSONValue?

    public init(kind: CellKind, source: String = "") {
        self.id = CellData.newID()
        self.kind = kind
        self.source = source
        self.metadata = [:]
        self.outputs = []
        self.executionCount = nil
        self.attachments = nil
    }

    public static func newID() -> String {
        let raw = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        return String(raw.prefix(8)) + "-" + String(raw.dropFirst(8).prefix(4)) + "-"
            + String(raw.dropFirst(12).prefix(4)) + "-" + String(raw.dropFirst(16).prefix(4)) + "-"
            + String(raw.dropFirst(20).prefix(12))
    }
}

public struct NotebookError: Error, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

/// A notebook as it is stored in an .ipynb file (nbformat 4).
public struct NotebookFile: Equatable {
    public var cells: [CellData]
    public var metadata: [String: JSONValue]
    public var nbformat: Int
    public var nbformatMinor: Int

    /// The key under which the Markdown as it was typed is kept for cells that
    /// are saved in the portable right-to-left form.
    public static let nativeMetadataKey = "jupyter_native"

    public init() {
        cells = [CellData(kind: .code)]
        metadata = [:]
        nbformat = 4
        nbformatMinor = 5
    }

    public var kernelName: String? {
        metadata["kernelspec"]?["name"]?.stringValue
    }

    public var kernelDisplayName: String? {
        metadata["kernelspec"]?["display_name"]?.stringValue
    }

    public var language: String {
        metadata["language_info"]?["name"]?.stringValue
            ?? metadata["kernelspec"]?["language"]?.stringValue
            ?? "python"
    }

    // MARK: Reading

    public static func parse(_ data: Data) throws -> NotebookFile {
        if data.isEmpty { return NotebookFile() }
        let root = try JSONParser.parse(data)
        guard case .object(let dict) = root else { throw NotebookError("The file is not a notebook.") }
        var nb = NotebookFile()
        nb.nbformat = dict["nbformat"]?.intValue ?? 4
        nb.nbformatMinor = dict["nbformat_minor"]?.intValue ?? 0
        if nb.nbformat < 4 {
            throw NotebookError("This notebook uses the old format \(nb.nbformat). Open it once in Jupyter to convert it.")
        }
        nb.metadata = dict["metadata"]?.objectValue ?? [:]
        nb.cells = []
        var seen = Set<String>()
        for item in dict["cells"]?.arrayValue ?? [] {
            guard case .object(let c) = item else { continue }
            let kind = CellKind(rawValue: c["cell_type"]?.stringValue ?? "code") ?? .raw
            var cell = CellData(kind: kind, source: c["source"]?.joinedText ?? "")
            if let id = c["id"]?.stringValue, !id.isEmpty, !seen.contains(id) { cell.id = id }
            seen.insert(cell.id)
            cell.metadata = c["metadata"]?.objectValue ?? [:]
            cell.attachments = c["attachments"]
            if kind == .code {
                cell.executionCount = c["execution_count"]?.intValue
                cell.outputs = (c["outputs"]?.arrayValue ?? []).map(joinOutput)
            }
            if kind == .markdown {
                cell = restoreTypedMarkdown(cell)
            }
            nb.cells.append(cell)
        }
        return nb
    }

    /// Bring back the Markdown as it was typed for a cell saved in the
    /// portable right-to-left form.
    private static func restoreTypedMarkdown(_ input: CellData) -> CellData {
        var cell = input
        if let typed = cell.metadata[nativeMetadataKey]?["markdown"]?.stringValue {
            cell.metadata[nativeMetadataKey] = nil
            // Only trust the stored text when the cell was not edited elsewhere.
            if PortableDirection.toPortable(typed) == cell.source {
                cell.source = typed
                return cell
            }
        }
        cell.source = PortableDirection.fromPortable(cell.source)
        return cell
    }

    private static func joinOutput(_ output: JSONValue) -> JSONValue {
        guard case .object(var o) = output else { return output }
        if let text = o["text"]?.joinedText { o["text"] = .string(text) }
        if case .object(var data)? = o["data"] {
            for (key, value) in data where !isJSONMime(key) {
                if case .array = value, let joined = value.joinedText { data[key] = .string(joined) }
            }
            o["data"] = .object(data)
        }
        return .object(o)
    }

    // MARK: Writing

    /// - Parameter portableDirection: save right-to-left Markdown so that it
    ///   also displays right-to-left in other Jupyter apps.
    public func serialized(portableDirection: Bool = true) -> Data {
        var root: [String: JSONValue] = [:]
        root["nbformat"] = .int(4)
        root["nbformat_minor"] = .int(max(nbformatMinor, 5))
        root["metadata"] = .object(metadata)
        root["cells"] = .array(cells.map { NotebookFile.cellJSON($0, portableDirection: portableDirection) })
        return Data(JSONWriter.jupyterString(.object(root)).utf8)
    }

    private static func cellJSON(_ cell: CellData, portableDirection: Bool) -> JSONValue {
        var c: [String: JSONValue] = [:]
        var metadata = cell.metadata
        var source = cell.source
        metadata[nativeMetadataKey] = nil
        if cell.kind == .markdown, portableDirection {
            let portable = PortableDirection.toPortable(source)
            if portable != source {
                metadata[nativeMetadataKey] = .object(["markdown": .string(source)])
                source = portable
            }
        }
        c["cell_type"] = .string(cell.kind.rawValue)
        c["id"] = .string(cell.id)
        c["metadata"] = .object(metadata)
        c["source"] = splitLines(source)
        if let attachments = cell.attachments, !attachments.isNull { c["attachments"] = attachments }
        if cell.kind == .code {
            c["execution_count"] = cell.executionCount.map { .int($0) } ?? .null
            c["outputs"] = .array(cell.outputs.map(splitOutput))
        }
        return .object(c)
    }

    private static func splitOutput(_ output: JSONValue) -> JSONValue {
        guard case .object(var o) = output else { return output }
        o["transient"] = nil
        if case .string(let text)? = o["text"] { o["text"] = splitLines(text) }
        if case .object(var data)? = o["data"] {
            for (key, value) in data {
                if case .string(let s) = value, key.hasPrefix("text/") || splitMimes.contains(key) {
                    data[key] = splitLines(s)
                }
            }
            o["data"] = .object(data)
        }
        return .object(o)
    }

    private static let splitMimes: Set<String> = ["application/javascript", "image/svg+xml"]

    static func isJSONMime(_ mime: String) -> Bool {
        mime == "application/json" || (mime.hasPrefix("application/") && mime.hasSuffix("+json"))
    }

    /// Split a text into lines which keep their line ending, as Jupyter does.
    static func splitLines(_ text: String) -> JSONValue {
        if text.isEmpty { return .array([]) }
        var lines: [JSONValue] = []
        var current = ""
        for ch in text {
            current.append(ch)
            if ch == "\n" || ch == "\r\n" {
                lines.append(.string(current))
                current = ""
            }
        }
        if !current.isEmpty { lines.append(.string(current)) }
        return .array(lines)
    }
}

import SwiftUI

/// A cell of an open notebook.
@MainActor
final class CellModel: ObservableObject, Identifiable {
    enum RunState {
        case idle, queued, running
    }

    struct InputRequest {
        var prompt: String
        var password: Bool
        var message: JupyterMessage
    }

    nonisolated let id: String
    @Published var kind: CellKind
    @Published var source: String
    @Published var outputs: [JSONValue]
    @Published var executionCount: Int?
    @Published var isRendered: Bool
    @Published var runState: RunState = .idle
    @Published var sourceCollapsed = false
    @Published var outputsCollapsed = false
    @Published var inputRequest: InputRequest?
    @Published var breakpoints: Set<Int> = []
    @Published var debugLine: Int?
    var metadata: [String: JSONValue]
    var attachments: JSONValue?

    /// Outputs are cleared when the next one arrives (clear_output(wait=True)).
    var pendingClear = false
    /// The editor takes the keyboard focus as soon as it is on screen.
    var wantsFocus = false
    /// A range to select once the editor has the focus (used by Find).
    var pendingSelection: NSRange?
    weak var textView: CellTextView?

    init(_ data: CellData) {
        id = data.id
        kind = data.kind
        source = data.source
        outputs = data.outputs
        executionCount = data.executionCount
        metadata = data.metadata
        attachments = data.attachments
        isRendered = data.kind == .markdown && !data.source.isEmpty
        sourceCollapsed = data.metadata["jupyter"]?["source_hidden"]?.boolValue ?? false
        outputsCollapsed = data.metadata["jupyter"]?["outputs_hidden"]?.boolValue ?? false
    }

    var data: CellData {
        var cell = CellData(kind: kind, source: source)
        cell.id = id
        var meta = metadata
        var jupyter = meta["jupyter"]?.objectValue ?? [:]
        jupyter["source_hidden"] = sourceCollapsed ? .bool(true) : nil
        jupyter["outputs_hidden"] = outputsCollapsed ? .bool(true) : nil
        meta["jupyter"] = jupyter.isEmpty ? nil : .object(jupyter)
        cell.metadata = meta
        cell.attachments = kind == .code ? nil : attachments
        if kind == .code {
            cell.outputs = outputs
            cell.executionCount = executionCount
        }
        return cell
    }

    /// The headings of a Markdown cell, for the outline.
    var headings: [(level: Int, title: String)] {
        guard kind == .markdown else { return [] }
        var result: [(level: Int, title: String)] = []
        for block in MarkdownParser.parse(source) {
            if case .heading(let level, let inlines) = block {
                result.append((level: level, title: MarkdownInline.plainText(inlines)))
            }
        }
        return result
    }
}

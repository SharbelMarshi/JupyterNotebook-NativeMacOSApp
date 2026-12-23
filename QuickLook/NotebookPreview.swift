import SwiftUI

/// A notebook drawn for reading only: Markdown, code and the saved outputs.
struct NotebookPreview: View {
    let notebook: NotebookFile
    let baseURL: URL

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(notebook.cells.indices, id: \.self) { index in
                    cellView(notebook.cells[index])
                }
            }
            .padding(24)
            .frame(maxWidth: 980, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    @ViewBuilder
    private func cellView(_ cell: CellData) -> some View {
        switch cell.kind {
        case .markdown:
            MarkdownView(cell.source, context: MarkdownContext(fontSize: 14, baseURL: baseURL,
                                                               attachments: cell.attachments))
                .frame(maxWidth: .infinity, alignment: .leading)
        case .code:
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    Text(cell.executionCount.map { "[\($0)]" } ?? "[ ]")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .frame(width: 44, alignment: .trailing)
                        .padding(.top, 9)
                    Text(StyledText.code(cell.source, language: notebook.language, size: 12.5))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(9)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: Palette.editorBackground)))
                        .environment(\.layoutDirection, .leftToRight)
                }
                ForEach(cell.outputs.indices, id: \.self) { index in
                    PreviewOutput(output: cell.outputs[index]).padding(.leading, 52)
                }
            }
        case .raw:
            Text(cell.source)
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// One saved output. Pictures and text are shown; web-type outputs fall back to their text form.
struct PreviewOutput: View {
    let output: JSONValue

    private func image(_ mime: String) -> NSImage? {
        guard let encoded = output["data"]?[mime]?.joinedText,
              let data = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters) else { return nil }
        return NSImage(data: data)
    }

    private func text(_ value: String, error: Bool = false) -> some View {
        let trimmed = value.hasSuffix("\n") ? String(value.dropLast()) : value
        let shown = trimmed.count > 20_000 ? String(trimmed.prefix(20_000)) + "\n…" : trimmed
        return Text(StyledText.ansi(shown, size: 12))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(error ? 9 : 0)
            .background(RoundedRectangle(cornerRadius: 8).fill(error ? Color(nsColor: Palette.errorBackground) : Color.clear))
            .environment(\.layoutDirection, .leftToRight)
    }

    var body: some View {
        switch output["output_type"]?.stringValue {
        case "stream":
            text(output["text"]?.joinedText ?? "")
        case "error":
            let lines = (output["traceback"]?.arrayValue ?? []).compactMap { $0.stringValue }
            text(lines.joined(separator: "\n"), error: true)
        case "display_data", "execute_result":
            if let picture = image("image/png") ?? image("image/jpeg") {
                Image(nsImage: picture)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: picture.size.width)
            } else if let plain = output["data"]?["text/plain"]?.joinedText {
                text(plain)
            } else {
                EmptyView()
            }
        default:
            EmptyView()
        }
    }
}

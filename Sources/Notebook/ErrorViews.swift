import SwiftUI

/// An error in plain words: what went wrong, the line, and a fix where the app
/// has one. The full traceback is one click away.
struct ErrorCard: View {
    let name: String
    let message: String
    let traceback: String
    let fontSize: CGFloat
    @Environment(\.outputCell) private var cell
    @Environment(\.notebookDocument) private var document

    var body: some View {
        if name == "KernelDied" {
            TextOutputView(text: traceback, fontSize: fontSize, isError: true)
        } else if let cell, let document {
            ErrorCardContent(cell: cell, document: document, name: name, message: message, traceback: traceback, fontSize: fontSize)
        } else {
            TextOutputView(text: traceback, fontSize: fontSize, isError: true)
        }
    }
}

private struct ErrorCardContent: View {
    @ObservedObject var cell: CellModel
    let document: NotebookDocument
    let name: String
    let message: String
    let traceback: String
    let fontSize: CGFloat
    /// Made once: when the code is changed afterwards, the note still tells what happened.
    @State private var note: ErrorNote?
    @State private var applied = false
    @State private var showDetails = false

    private var plainMessage: String { ANSIParser.strip(message) }

    private func styled(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    private func make() -> ErrorNote {
        ErrorNote.make(name: name, message: plainMessage, traceback: ANSIParser.strip(traceback), context: document.errorContext(for: cell))
    }

    /// The cell the failing line is in; an error can come from a function defined elsewhere.
    private func target(_ note: ErrorNote) -> CellModel? {
        guard let number = note.cellNumber, number != cell.executionCount else { return cell }
        return document.cells.first { $0.executionCount == number } ?? nil
    }

    var body: some View {
        let note = self.note ?? make()
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: note.isStopped ? "stop.circle" : "xmark.octagon.fill")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(note.isStopped ? Color.secondary : Color.red)
                .frame(width: 18)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 7) {
                Text(styled(note.title)).font(.callout.weight(.semibold)).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let line = note.line, let text = note.lineText?.trimmingCharacters(in: .whitespaces), !text.isEmpty {
                    lineButton(note, line, text)
                }
                Text(styled(note.explanation)).font(.callout).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if !note.isStopped, name != "SyntaxError", !plainMessage.isEmpty, !note.explanation.hasPrefix(plainMessage.prefix(40)) {
                    Text("\(name): \(String(plainMessage.prefix(300)))")
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 12) {
                    if applied {
                        Label("Changed.", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.secondary)
                        Button("Run Again") { document.run(cell) }.controlSize(.small)
                    } else {
                        ForEach(Array(note.fixes.enumerated()), id: \.offset) { _, fix in
                            Button(fix.label) {
                                // The code may have changed since the error.
                                let now = make().fixes.first { $0.label == fix.label } ?? fix
                                document.replaceSource(of: cell, with: now.source)
                                applied = true
                            }
                            .controlSize(.small)
                        }
                    }
                    if !note.isStopped {
                        Button(showDetails ? "Hide Details" : "Details") { showDetails.toggle() }
                            .buttonStyle(.link).font(.caption)
                    }
                }
                if showDetails { TextOutputView(text: traceback, fontSize: fontSize - 1) }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: showDetails ? .infinity : 640, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color(nsColor: note.isStopped ? Palette.panelBackground : Palette.errorBackground)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
        .environment(\.layoutDirection, .leftToRight)
        .onAppear { if self.note == nil { self.note = note } }
        .onChange(of: traceback) { _ in
            self.note = make()
            applied = false
        }
    }

    private func lineButton(_ note: ErrorNote, _ line: Int, _ text: String) -> some View {
        let place = target(note)
        return Button {
            if let place { document.reveal(line: line, in: place) }
        } label: {
            HStack(spacing: 10) {
                Text(place === cell ? "\(line)" : "Cell [\(note.cellNumber ?? 0)], line \(line)").foregroundStyle(.tertiary)
                Text(text).lineLimit(1).truncationMode(.tail)
            }
            .font(.system(size: fontSize, design: .monospaced))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.06)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(place == nil)
        .help("Go to this line")
    }
}

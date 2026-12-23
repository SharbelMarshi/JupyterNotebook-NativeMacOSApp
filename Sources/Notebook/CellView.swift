import SwiftUI

/// One cell: the prompt on the left, the editor or the rendered Markdown, and
/// the outputs below.
struct CellView: View {
    @ObservedObject var cell: CellModel
    @ObservedObject var document: NotebookDocument
    @EnvironmentObject private var settings: AppSettings
    @State private var hovering = false

    private var isActive: Bool { document.activeID == cell.id }
    private var isSelected: Bool { document.selection.contains(cell.id) }
    private var isEditing: Bool { isActive && document.mode == .edit }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            RoundedRectangle(cornerRadius: 2)
                .fill(isActive ? Color.accentColor : (isSelected ? Color.accentColor.opacity(0.45) : Color.clear))
                .frame(width: 3)
                .padding(.vertical, 2)
            prompt
                .frame(width: 58, alignment: .trailing)
                .padding(.trailing, 8)
                .padding(.top, 8)
            VStack(alignment: .leading, spacing: 8) {
                input
                if cell.kind == .code, !cell.outputs.isEmpty || cell.inputRequest != nil {
                    if cell.outputsCollapsed {
                        collapsedMark("Output hidden") { cell.outputsCollapsed = false }
                    } else {
                        OutputAreaView(cell: cell, document: document, fontSize: CGFloat(settings.editorFontSize) - 0.5)
                            .padding(.leading, 2)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            cellMenu
                .frame(width: 30)
                .padding(.top, 5)
                .opacity(isActive || hovering ? 1 : 0)
        }
        .padding(.vertical, 5)
        .padding(.trailing, 4)
        .background(RoundedRectangle(cornerRadius: 10).fill(isSelected && document.selection.count > 1
                                                           ? Color.accentColor.opacity(0.08) : Color.clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .simultaneousGesture(TapGesture().onEnded { _ in
            let flags = NSEvent.modifierFlags
            document.activate(cell.id, extend: flags.contains(.shift), toggle: flags.contains(.command))
            let editorHasFocus = cell.textView != nil && cell.textView?.window?.firstResponder === cell.textView
            if !editorHasFocus { document.enterCommandMode() }
        })
        .contextMenu { menuItems }
    }

    // MARK: Parts

    @ViewBuilder
    private var prompt: some View {
        if cell.kind == .code {
            if cell.runState != .idle {
                HStack(spacing: 4) {
                    if cell.runState == .running { ProgressView().controlSize(.small).scaleEffect(0.7) }
                    Text("[*]")
                }
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.secondary)
            } else if hovering || isActive {
                Button { document.activate(cell.id); document.run(cell) } label: {
                    Image(systemName: "play.fill").font(.system(size: 11))
                }
                .buttonStyle(.borderless)
                .help("Run this cell (⇧↩)")
            } else {
                Text(cell.executionCount.map { "[\($0)]" } ?? "[ ]")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
        } else {
            Color.clear.frame(height: 1)
        }
    }

    @ViewBuilder
    private var input: some View {
        if cell.sourceCollapsed {
            collapsedMark("Cell hidden") { cell.sourceCollapsed = false }
        } else if cell.kind == .markdown, cell.isRendered {
            MarkdownView(cell.source, context: MarkdownContext(fontSize: CGFloat(settings.textFontSize),
                                                               baseURL: document.directory,
                                                               attachments: cell.attachments))
                .padding(.vertical, 6)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .simultaneousGesture(TapGesture(count: 2).onEnded { _ in
                    document.activate(cell.id)
                    document.enterEditMode()
                })
        } else {
            VStack(alignment: .leading, spacing: 0) {
                CodeEditor(cell: cell, document: document,
                           language: cell.kind == .markdown ? "markdown" : (cell.kind == .raw ? "text" : document.language),
                           font: cell.kind == .markdown
                               ? NSFont.systemFont(ofSize: CGFloat(settings.textFontSize))
                               : settings.codeFont,
                           lineNumbers: settings.showLineNumbers, gutterKey: document.showDebugger)
                if cell.kind == .markdown, settings.livePreview,
                   !cell.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    // What the cell will look like, redrawn as you type.
                    Divider()
                    MarkdownView(cell.source, context: MarkdownContext(fontSize: CGFloat(settings.textFontSize),
                                                                       baseURL: document.directory,
                                                                       attachments: cell.attachments))
                        .padding(.vertical, 10)
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .textBackgroundColor))
                }
            }
            .background(Color(nsColor: Palette.editorBackground))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isEditing ? Color.accentColor.opacity(0.9) : Color.primary.opacity(0.08),
                              lineWidth: isEditing ? 1.5 : 1))
        }
    }

    private func collapsedMark(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: "ellipsis").font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(Capsule().fill(Color.secondary.opacity(0.12)))
        }
        .buttonStyle(.plain)
    }

    private var cellMenu: some View {
        Menu {
            menuItems
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    @ViewBuilder
    private var menuItems: some View {
        Group {
            Button("Run Cell") { document.activate(cell.id); document.run(cell) }
            Divider()
            Button("Insert Cell Above") { document.activate(cell.id); document.insertCell(below: false) }
            Button("Insert Cell Below") { document.activate(cell.id); document.insertCell(below: true) }
            Button("Move Up") { document.activate(cell.id); document.moveSelected(by: -1) }
            Button("Move Down") { document.activate(cell.id); document.moveSelected(by: 1) }
        }
        Divider()
        Group {
            Button("Cut Cell") { document.activate(cell.id); document.cutSelected() }
            Button("Copy Cell") { document.activate(cell.id); document.copySelected() }
            Button("Paste Cell Below") { document.activate(cell.id); document.paste() }
            Button("Duplicate") {
                document.activate(cell.id)
                document.copySelected()
                document.paste()
            }
        }
        Divider()
        Group {
            Menu("Change To") {
                Button("Code") { document.activate(cell.id); document.setKind(.code) }
                Button("Markdown") { document.activate(cell.id); document.setKind(.markdown) }
                Button("Raw") { document.activate(cell.id); document.setKind(.raw) }
            }
            if cell.kind == .code {
                Button("Clear Output") { document.activate(cell.id); document.clearOutputs(all: false) }
                Button(cell.outputsCollapsed ? "Show Output" : "Hide Output") { cell.outputsCollapsed.toggle() }
            }
            Button(cell.sourceCollapsed ? "Show Cell" : "Hide Cell") { cell.sourceCollapsed.toggle() }
        }
        Divider()
        Button("Delete Cell", role: .destructive) { document.activate(cell.id); document.deleteSelected() }
    }
}

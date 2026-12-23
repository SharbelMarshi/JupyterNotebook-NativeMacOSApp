import SwiftUI

/// A text editor which fills its window, for files that are not notebooks.
struct FileEditor: NSViewRepresentable {
    @Binding var text: String
    var language: String
    var font: NSFont
    var lineNumbers: Bool

    func makeNSView(context: Context) -> NSScrollView {
        let view = CellTextView.make()
        view.isVerticallyResizable = true
        view.string = text
        view.configure(language: language, font: font, lineNumbers: lineNumbers)
        view.textContainerInset = NSSize(width: 10, height: 12)
        let binding = $text
        view.onTextChange = { value in
            if binding.wrappedValue != value { binding.wrappedValue = value }
        }
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? CellTextView else { return }
        view.setText(text)
        view.configure(language: language, font: font, lineNumbers: lineNumbers)
    }
}

@MainActor
final class TextFileModel: ObservableObject {
    enum Kind {
        case text, image, unreadable
    }

    let url: URL
    @Published var text = ""
    @Published var isDirty = false
    @Published var kind: Kind = .text
    @Published var errorMessage: String?
    private var saved = ""

    init(url: URL) {
        self.url = url
        let ext = url.pathExtension.lowercased()
        if ["png", "jpg", "jpeg", "gif", "tiff", "bmp", "heic", "webp", "pdf", "svg", "icns"].contains(ext) {
            kind = .image
            return
        }
        if let data = try? Data(contentsOf: url), data.count < 20_000_000,
           let string = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
           !data.prefix(4000).contains(0) {
            text = string
            saved = string
        } else {
            kind = .unreadable
        }
    }

    var language: String {
        switch url.pathExtension.lowercased() {
        case "py", "pyw", "ipy": return "python"
        case "md", "markdown": return "markdown"
        case "r": return "r"
        case "jl": return "julia"
        case "js", "ts", "json", "jsx", "tsx": return "javascript"
        case "sh", "bash", "zsh": return "shell"
        case "txt", "csv", "tsv", "log": return "text"
        default: return "plain"
        }
    }

    func textChanged() {
        isDirty = text != saved
    }

    func save() {
        guard kind == .text else { return }
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            saved = text
            isDirty = false
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// The window of a file that is not a notebook: text with syntax colours, a
/// Markdown preview, a table for CSV, or an image.
struct TextFileView: View {
    @StateObject private var model: TextFileModel
    @EnvironmentObject private var settings: AppSettings
    @State private var preview = false
    @State private var watcher = WindowWatcher()

    init(url: URL) {
        _model = StateObject(wrappedValue: TextFileModel(url: url))
        // Data files open as a table; the toolbar switches to the text.
        _preview = State(initialValue: ["csv", "tsv"].contains(url.pathExtension.lowercased()))
    }

    private var isMarkdown: Bool { model.language == "markdown" }
    private var isTable: Bool { ["csv", "tsv"].contains(model.url.pathExtension.lowercased()) }

    var body: some View {
        Group {
            switch model.kind {
            case .image:
                if let image = NSImage(contentsOf: model.url) {
                    ScrollView([.horizontal, .vertical]) {
                        Image(nsImage: image).padding(20)
                    }
                } else {
                    unreadable
                }
            case .unreadable:
                unreadable
            case .text:
                if preview, isMarkdown {
                    ScrollView {
                        MarkdownView(model.text, context: MarkdownContext(fontSize: CGFloat(settings.textFontSize),
                                                                          baseURL: model.url.deletingLastPathComponent()))
                            .padding(24)
                            .frame(maxWidth: 900, alignment: .leading)
                            .frame(maxWidth: .infinity)
                    }
                } else if preview, isTable {
                    CSVFileView(text: model.text, separator: model.url.pathExtension.lowercased() == "tsv" ? "\t" : ",")
                } else {
                    FileEditor(text: $model.text, language: model.language,
                               font: isMarkdown ? NSFont.systemFont(ofSize: CGFloat(settings.textFontSize)) : settings.codeFont,
                               lineNumbers: settings.showLineNumbers)
                }
            }
        }
        .frame(minWidth: 480, minHeight: 320)
        .background(Color(nsColor: .textBackgroundColor))
        .navigationTitle(model.url.lastPathComponent)
        .navigationSubtitle(model.isDirty ? "Edited" : "")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if model.kind == .text {
                    if isMarkdown || isTable {
                        Toggle(isOn: $preview) {
                            Label(isTable ? "Table" : "Preview", systemImage: isTable ? "tablecells" : "eye")
                        }
                        .help(isTable ? "Show as a table, or as text to edit it" : "Show the rendered Markdown")
                    }
                    Button { model.save() } label: { Label("Save", systemImage: "square.and.arrow.down") }
                        .help("Save (⌘S)")
                        .disabled(!model.isDirty)
                }
            }
        }
        .focusedSceneValue(\.saveAction, { model.save() })
        .onChange(of: model.text) { _ in model.textChanged() }
        .background(WindowAccessor { window in
            window.representedURL = model.url
            let file = model
            watcher.attach(to: window, onKey: { _ in false }, onClose: { if file.isDirty { file.save() } })
        })
        .alert("Jupyter Notebook", isPresented: Binding(get: { model.errorMessage != nil },
                                                        set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var unreadable: some View {
        VStack(spacing: 12) {
            Image(systemName: "doc").font(.largeTitle).foregroundStyle(.secondary)
            Text("This file cannot be shown as text.")
            Button("Open with the Default App") { NSWorkspace.shared.open(model.url) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

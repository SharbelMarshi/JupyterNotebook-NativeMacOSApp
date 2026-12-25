import SwiftUI
import UniformTypeIdentifiers

/// The menus of the app.
struct AppCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @FocusedObject private var document: NotebookDocument?
    @FocusedValue(\.saveAction) private var saveAction
    @ObservedObject private var server = JupyterServer.shared
    @ObservedObject private var settings = AppSettings.shared

    private func chooseAndOpen(folders: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = !folders
        panel.canChooseDirectories = folders
        panel.allowsMultipleSelection = !folders
        panel.directoryURL = document?.directory ?? settings.startFolder
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { openWindow(value: url) }
    }

    private func newNotebook(_ spec: KernelSpec?) {
        let model = FileBrowserModel(folder: document?.directory ?? settings.startFolder)
        if let url = model.newNotebook(kernel: spec) { openWindow(value: url) }
    }

    private func saveAs() {
        guard let document else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = document.url.lastPathComponent
        panel.directoryURL = document.directory
        if panel.runModal() == .OK, let url = panel.url { document.saveAs(url) }
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Menu("New Notebook With Kernel") {
                if server.kernelSpecs.isEmpty {
                    Button("Notebook") { newNotebook(nil) }
                }
                ForEach(server.kernelSpecs) { spec in
                    Button(spec.displayName) { newNotebook(spec) }
                }
            }
            Button("New Notebook") { newNotebook(server.kernelSpecs.first { $0.name == server.defaultKernel }) }
                .keyboardShortcut("n")
            Button("New Browser Window") { openWindow(value: document?.directory ?? settings.startFolder) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("New Terminal") { openWindow(value: TerminalLink.url(for: document?.directory ?? settings.startFolder)) }
                .keyboardShortcut("t", modifiers: [.command, .option])
            Divider()
            Button("Open…") { chooseAndOpen(folders: false) }.keyboardShortcut("o")
            Button("Open Folder…") { chooseAndOpen(folders: true) }.keyboardShortcut("o", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save") { saveAction?() }.keyboardShortcut("s").disabled(saveAction == nil)
            Button("Save As…") { saveAs() }.keyboardShortcut("s", modifiers: [.command, .shift]).disabled(document == nil)
            Button("Rename…") { NotificationCenter.default.post(name: .renameNotebook, object: document) }
                .disabled(document == nil)
            Button("Revert to Last Checkpoint") { document?.revertToCheckpoint() }
                .disabled(!(document?.hasCheckpoint ?? false))
            Divider()
            Menu("Export As") {
                ForEach(Exporter.formats) { format in
                    Button(format.title) { if let document { Exporter.export(document, format: format) } }
                }
            }
            .disabled(document == nil)
            Button("Print…") { if let document { Exporter.printNotebook(document) } }
                .keyboardShortcut("p").disabled(document == nil)
        }
        CommandGroup(after: .textEditing) {
            Button("Find and Replace in Notebook") {
                document?.showFind = true
                document?.refreshFind()
            }
            .keyboardShortcut("f").disabled(document == nil)
            Button("Find Next") { document?.findStep(1) }.keyboardShortcut("g").disabled(document == nil)
            Button("Find Previous") { document?.findStep(-1) }
                .keyboardShortcut("g", modifiers: [.command, .shift]).disabled(document == nil)
        }
        CommandGroup(after: .sidebar) {
            Button(document?.showOutline == true ? "Hide Outline" : "Show Outline") { document?.showOutline.toggle() }
                .keyboardShortcut("k", modifiers: [.command, .shift]).disabled(document == nil)
            Button(document?.showDebugger == true ? "Hide Debugger" : "Show Debugger") { document?.showDebugger.toggle() }
                .keyboardShortcut("e", modifiers: [.command, .shift]).disabled(document == nil)
            Toggle("Line Numbers", isOn: $settings.showLineNumbers)
            Toggle("Full Width", isOn: $settings.wideLayout)
            Divider()
        }
        CommandMenu("Cell") {
            Group {
                Button("Insert Cell Above") { document?.insertCell(below: false) }
                Button("Insert Cell Below") { document?.insertCell(below: true) }
                Divider()
                Button("Cut Cells") { document?.cutSelected() }
                Button("Copy Cells") { document?.copySelected() }
                Button("Paste Cells Below") { document?.paste() }
                Button("Paste Cells Above") { document?.paste(below: false) }
                Button("Delete Cells") { document?.deleteSelected() }
                Button("Undo Delete Cells") { document?.undoDelete() }
            }
            Divider()
            Group {
                Button("Move Up") { document?.moveSelected(by: -1) }.keyboardShortcut(.upArrow, modifiers: [.command, .shift])
                Button("Move Down") { document?.moveSelected(by: 1) }.keyboardShortcut(.downArrow, modifiers: [.command, .shift])
                Button("Split Cell at Cursor") { document?.splitActive() }
                Button("Merge Selected Cells") { document?.mergeSelected() }
            }
            Divider()
            Group {
                Button("Change to Code") { document?.setKind(.code) }
                Button("Change to Markdown") { document?.setKind(.markdown) }
                Button("Change to Raw") { document?.setKind(.raw) }
                Divider()
                Button("Clear Output") { document?.clearOutputs(all: false) }
                Button("Clear All Outputs") { document?.clearOutputs(all: true) }
            }
        }
        CommandMenu("Run") {
            Button("Run Selected Cells") { document?.runSelected(advance: false) }
            Button("Run and Select Next") { document?.runSelected(advance: true) }
            Button("Run and Insert Below") { document?.runSelected(advance: false, insertBelow: true) }
            Divider()
            Button("Run All Cells") { document?.runAll() }
            Button("Run All Above") { document?.runAbove() }
            Button("Run Selected and All Below") { document?.runBelow() }
            Divider()
            Button("Toggle Breakpoint on Current Line") { document?.toggleBreakpoint() }
                .keyboardShortcut("\\", modifiers: [.command])
        }
        CommandMenu("Kernel") {
            Group {
                Button("Interrupt") { document?.interruptKernel() }.keyboardShortcut(".", modifiers: [.command])
                Button("Restart") { document?.restartKernel() }
                Button("Restart and Clear Outputs") { document?.restartKernel(clearOutputs: true) }
                Button("Restart and Run All Cells") { document?.restartKernel(clearOutputs: true, runAll: true) }
                Button("Shut Down") { document?.shutdownKernel() }
            }
            Divider()
            Menu("Change Kernel") {
                ForEach(server.kernelSpecs) { spec in
                    Button(spec.displayName) {
                        if let document { Task { await document.startKernel(named: spec.name) } }
                    }
                }
            }
            Divider()
            Group {
                Button("New Environment…") {
                    if let document { document.offerEnvironment() } else { openWindow(id: "libraries") }
                }
                Button("Install Package…") {
                    if let document { document.pythonSheet = .install([]) } else { openWindow(id: "libraries") }
                }
                Button("Manage Libraries…") { openWindow(id: "libraries") }
                Divider()
            }
            Button("Show Server Log") { openWindow(id: "server-log") }
            Button("Restart Jupyter Server") { Task { await server.restart() } }
        }
    }
}

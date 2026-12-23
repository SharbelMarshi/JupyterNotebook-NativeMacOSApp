import SwiftUI

/// The window of a notebook.
struct NotebookView: View {
    @StateObject private var document: NotebookDocument
    @EnvironmentObject private var settings: AppSettings
    @State private var watcher = WindowWatcher()
    @State private var renaming = false
    @AppStorage("outlineWidth") private var outlineWidth = 230.0
    @AppStorage("debuggerWidth") private var debuggerWidth = 290.0
    @State private var newName = ""

    init(url: URL) {
        _document = StateObject(wrappedValue: NotebookDocument(url: url))
    }

    var body: some View {
        VStack(spacing: 0) {
            if document.showFind {
                FindBar(document: document)
                Divider()
            }
            if let message = document.loadError {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.secondary)
                    Text(message).multilineTextAlignment(.center).textSelection(.enabled)
                }
                .padding(40)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // The panels float beside the notebook as rounded cards; no line splits the window.
                HStack(spacing: 0) {
                    if document.showOutline {
                        SidePanel(side: .leading, width: $outlineWidth, range: 190...380) {
                            OutlineView(document: document)
                        }
                    }
                    cellList.frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                    if document.showDebugger {
                        SidePanel(side: .trailing, width: $debuggerWidth, range: 250...460) {
                            DebuggerPanel(session: document.debugger, document: document)
                        }
                    }
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .navigationTitle(document.title)
        .navigationSubtitle(document.isDirty ? "Edited" : "")
        .toolbar { toolbar }
        .focusedSceneObject(document)
        .background(WindowAccessor { window in
            document.window = window
            window.representedURL = document.url
            let doc = document
            watcher.attach(to: window, onKey: { event in
                guard !(window.firstResponder is NSText) else { return false }
                return doc.handleCommandKey(event)
            }, onClose: { doc.close() })
            if !doc.didInitialFocus {
                // Open in command mode, with no editor holding the keyboard.
                doc.didInitialFocus = true
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    if window.firstResponder is CellTextView { window.makeFirstResponder(nil) }
                    doc.mode = .command
                    if let first = doc.cells.first { doc.activate(first.id) }
                }
            }
        })
        .task {
            guard !document.didAutoStart else { return }
            document.didAutoStart = true
            await document.startKernel()
        }
        .focusedSceneValue(\.saveAction, { document.save() })
        .onChange(of: document.isDirty) { dirty in document.window?.isDocumentEdited = dirty }
        .alert("Jupyter Notebook", isPresented: Binding(get: { document.errorMessage != nil },
                                                        set: { if !$0 { document.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(document.errorMessage ?? "")
        }
        .alert("Rename Notebook", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Rename") { document.rename(to: newName) }
            Button("Cancel", role: .cancel) {}
        }
        .onReceive(NotificationCenter.default.publisher(for: .renameNotebook)) { note in
            guard (note.object as? NotebookDocument) === document else { return }
            newName = document.title
            renaming = true
        }
    }

    private var cellList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(document.cells) { cell in
                        CellView(cell: cell, document: document).id(cell.id)
                    }
                    Button {
                        document.insertCell(kind: .code, at: document.cells.count)
                    } label: {
                        Label("Add Cell", systemImage: "plus")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(Color.secondary.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, 69)
                    .padding(.trailing, 34)
                    .padding(.top, 10)
                    Color.clear.frame(height: 160)
                }
                .frame(maxWidth: settings.wideLayout ? .infinity : 1060)
                .padding(.horizontal, 14)
                .padding(.top, 14)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: document.scrollTarget) { target in
                guard let target else { return }
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(target) }
                document.scrollTarget = nil
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { document.save() } label: { Label("Save", systemImage: "square.and.arrow.down") }
                .help("Save (⌘S)")
        }
        ToolbarItemGroup(placement: .principal) {
            Button { document.insertCell(below: true) } label: { Label("Add Cell", systemImage: "plus") }
                .help("Insert a cell below (B)")
            Button { document.cutSelected() } label: { Label("Cut", systemImage: "scissors") }.help("Cut cells (X)")
            Button { document.copySelected() } label: { Label("Copy", systemImage: "doc.on.doc") }.help("Copy cells (C)")
            Button { document.paste() } label: { Label("Paste", systemImage: "doc.on.clipboard") }.help("Paste cells (V)")
            Button { document.runSelected(advance: true) } label: { Label("Run", systemImage: "play.fill") }
                .help("Run and go to the next cell (⇧↩)")
            Button { document.interruptKernel() } label: { Label("Interrupt", systemImage: "stop.fill") }
                .help("Interrupt the kernel (I, I)")
            Button { document.restartKernel() } label: { Label("Restart", systemImage: "arrow.clockwise") }
                .help("Restart the kernel (0, 0)")
            Button { document.restartKernel(clearOutputs: true, runAll: true) } label: {
                Label("Restart and Run All", systemImage: "forward.fill")
            }
            .help("Restart the kernel and run all cells")
            Picker("Cell Type", selection: Binding(get: { document.activeCell?.kind ?? .code },
                                                   set: { document.setKind($0) })) {
                Text("Code").tag(CellKind.code)
                Text("Markdown").tag(CellKind.markdown)
                Text("Raw").tag(CellKind.raw)
            }
            .pickerStyle(.menu)
            .help("Type of the selected cell")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { document.showFind.toggle() } label: { Label("Find", systemImage: "magnifyingglass") }
                .help("Find and replace (⌘F)")
            Button { document.showOutline.toggle() } label: { Label("Outline", systemImage: "list.bullet.indent") }
                .help("Outline")
            Button { document.showDebugger.toggle() } label: { Label("Debugger", systemImage: "ladybug") }
                .help("Debugger and variables")
            KernelMenu(document: document)
        }
    }
}

extension Notification.Name {
    static let renameNotebook = Notification.Name("JupyterNotebook.rename")
    static let openURLRequest = Notification.Name("JupyterNotebook.open")
}

/// The name and the state of the kernel, with a menu to change it.
struct KernelMenu: View {
    @ObservedObject var document: NotebookDocument
    @ObservedObject private var server = JupyterServer.shared

    var body: some View {
        Menu {
            Section("Change Kernel") {
                ForEach(server.kernelSpecs) { spec in
                    Button(spec.displayName) { Task { await document.startKernel(named: spec.name) } }
                }
            }
            Divider()
            Button("Interrupt Kernel") { document.interruptKernel() }
            Button("Restart Kernel") { document.restartKernel() }
            Button("Shut Down Kernel") { document.shutdownKernel() }
        } label: {
            if let kernel = document.kernel {
                KernelStatusLabel(kernel: kernel)
            } else {
                HStack(spacing: 6) {
                    Circle().fill(Color.secondary.opacity(0.5)).frame(width: 8, height: 8)
                    Text(document.kernelMessage)
                }
            }
        }
        .help("Kernel")
    }
}

struct KernelStatusLabel: View {
    @ObservedObject var kernel: KernelSession

    private var color: Color {
        switch kernel.status {
        case .idle: return .green
        case .busy: return .orange
        case .starting, .restarting: return .yellow
        case .dead, .disconnected: return .red
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(kernel.displayName)
        }
        .help("Kernel: \(kernel.status.rawValue)")
    }
}

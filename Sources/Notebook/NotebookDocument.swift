import SwiftUI
import Combine

/// An open notebook: its cells, its kernel and everything that can be done to it.
@MainActor
final class NotebookDocument: ObservableObject {
    enum Mode {
        case command, edit
    }

    struct FindMatch: Equatable {
        var cellID: String
        var range: NSRange
    }

    @Published var url: URL
    @Published var cells: [CellModel] = []
    @Published var activeID: String?
    @Published var selection: Set<String> = []
    @Published var mode: Mode = .command
    @Published var isDirty = false
    @Published var kernel: KernelSession?
    @Published var kernelMessage = "No Kernel"
    @Published var errorMessage: String?
    @Published var showOutline = false
    @Published var showDebugger = false
    @Published var showFind = false
    @Published var scrollTarget: String?
    @Published var findQuery = ""
    @Published var replaceText = ""
    @Published var findCaseSensitive = false
    @Published var findMatches: [FindMatch] = []
    @Published var findIndex = 0
    @Published var loadError: String?
    /// The sheet for making an environment or installing libraries.
    @Published var pythonSheet: PythonSheet?
    /// The library being installed under an error.
    @Published private(set) var inlineInstall: InlineInstall?
    enum SaveProgress { case idle, saving, saved }
    /// What the save button shows after the user saved.
    @Published private(set) var saveProgress = SaveProgress.idle
    private var saveFeedback: Task<Void, Never>?
    private var analysis: (kernel: String, python: String)?
    /// The columns of tables and the keys of dictionaries the kernel holds.
    private(set) var kernelColumns: [String: [String]] = [:]
    private var headers: [String: (changed: Date, names: [String])] = [:]

    private(set) var metadata: [String: JSONValue] = [:]
    private var nbformatMinor = 5
    private var executing: [String: String] = [:]
    /// Requests which were answered, and requests whose output has all arrived.
    /// The answer and the output travel on different channels, so either may
    /// come first; a request is over when both are here.
    private var answered: Set<String> = []
    private var drained: Set<String> = []
    private var deleted: [(index: Int, cell: CellData)] = []
    private var autosave: AnyCancellable?
    private var lastKey: (character: String, time: Date)?
    lazy var debugger = DebugSession(document: self)
    /// The window which shows the notebook.
    weak var window: NSWindow?
    /// The kernel is started once, when the notebook opens.
    var didAutoStart = false
    var didInitialFocus = false

    /// The notebooks that are open, so they can be saved when the app quits.
    static let open = NSHashTable<NotebookDocument>.weakObjects()

    static var clipboard: [CellData] = []

    var title: String { url.deletingPathExtension().lastPathComponent }
    var directory: URL { url.deletingLastPathComponent() }
    var language: String {
        kernel?.language ?? metadata["language_info"]?["name"]?.stringValue
            ?? metadata["kernelspec"]?["language"]?.stringValue ?? "python"
    }

    init(url: URL) {
        self.url = url
        load()
        NotebookDocument.open.add(self)
        let seconds = AppSettings.shared.autosaveSeconds
        if seconds >= 5 {
            autosave = Timer.publish(every: seconds, on: .main, in: .common).autoconnect().sink { [weak self] _ in
                guard let self, self.isDirty else { return }
                self.save(checkpoint: false)
            }
        }
    }

    // MARK: Loading and saving

    private func load() {
        do {
            let data = try Data(contentsOf: url)
            let file = try NotebookFile.parse(data)
            metadata = file.metadata
            nbformatMinor = file.nbformatMinor
            cells = file.cells.map { CellModel($0) }
            if cells.isEmpty { cells = [CellModel(CellData(kind: .code))] }
            activeID = cells.first?.id
            selection = activeID.map { [$0] } ?? []
        } catch {
            loadError = "This notebook could not be opened.\n\(error)"
            cells = []
        }
    }

    var file: NotebookFile {
        var file = NotebookFile()
        file.metadata = metadata
        file.nbformatMinor = nbformatMinor
        file.cells = cells.map { $0.data }
        return file
    }

    @discardableResult
    func save(checkpoint: Bool = true) -> Bool {
        guard loadError == nil else { return false }
        do {
            let data = file.serialized(portableDirection: AppSettings.shared.portableDirection)
            try data.write(to: url, options: .atomic)
            isDirty = false
            if checkpoint {
                try? writeCheckpoint(data)
                saveFeedback?.cancel()
                saveProgress = .saving
                saveFeedback = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 600_000_000)
                    guard !Task.isCancelled else { return }
                    self?.saveProgress = .saved
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    guard !Task.isCancelled else { return }
                    self?.saveProgress = .idle
                }
            }
            return true
        } catch {
            errorMessage = "The notebook could not be saved: \(error.localizedDescription)"
            return false
        }
    }

    private var checkpointURL: URL {
        directory.appendingPathComponent(".ipynb_checkpoints", isDirectory: true)
            .appendingPathComponent(title + "-checkpoint.ipynb")
    }

    private func writeCheckpoint(_ data: Data) throws {
        try FileManager.default.createDirectory(at: checkpointURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try data.write(to: checkpointURL, options: .atomic)
    }

    var hasCheckpoint: Bool { FileManager.default.fileExists(atPath: checkpointURL.path) }

    func revertToCheckpoint() {
        guard let data = try? Data(contentsOf: checkpointURL), let file = try? NotebookFile.parse(data) else { return }
        metadata = file.metadata
        cells = file.cells.map { CellModel($0) }
        activeID = cells.first?.id
        selection = activeID.map { [$0] } ?? []
        markDirty()
    }

    func saveAs(_ newURL: URL) {
        let old = url
        url = newURL
        if !save() { url = old }
    }

    func rename(to name: String) {
        let clean = name.hasSuffix(".ipynb") ? name : name + ".ipynb"
        let target = directory.appendingPathComponent(clean)
        guard target != url, !clean.isEmpty else { return }
        if FileManager.default.fileExists(atPath: target.path) {
            errorMessage = "A file named \(clean) already exists."
            return
        }
        save(checkpoint: false)
        do {
            try FileManager.default.moveItem(at: url, to: target)
            url = target
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func markDirty() {
        if !isDirty { isDirty = true }
        if showFind { refreshFind() }
    }

    // MARK: Cells

    func cell(_ id: String?) -> CellModel? {
        guard let id else { return nil }
        return cells.first { $0.id == id }
    }

    var activeCell: CellModel? { cell(activeID) }

    /// Set or clear a breakpoint on the line the cursor is on, opening the debugger if needed.
    func toggleBreakpoint() {
        guard let cell = activeCell, cell.kind == .code else { return }
        let line = cell.textView?.currentLine ?? 1
        if cell.breakpoints.contains(line) { cell.breakpoints.remove(line) } else { cell.breakpoints.insert(line) }
        if !showDebugger { showDebugger = true }
        if !debugger.isActive { Task { await debugger.enable() } }
        cell.textView?.needsDisplay = true
    }

    func index(of id: String?) -> Int? {
        guard let id else { return nil }
        return cells.firstIndex { $0.id == id }
    }

    var selectedCells: [CellModel] {
        let chosen = cells.filter { selection.contains($0.id) }
        if chosen.isEmpty, let active = activeCell { return [active] }
        return chosen
    }

    func activate(_ id: String, extend: Bool = false, toggle: Bool = false) {
        if extend, let from = index(of: activeID), let to = index(of: id) {
            selection = Set(cells[min(from, to)...max(from, to)].map { $0.id })
        } else if toggle {
            if selection.contains(id), selection.count > 1 { selection.remove(id) } else { selection.insert(id) }
        } else {
            selection = [id]
        }
        activeID = id
    }

    func moveActive(by delta: Int, extend: Bool = false) {
        guard let current = index(of: activeID) else { return }
        let target = min(max(current + delta, 0), cells.count - 1)
        guard target != current else { return }
        let id = cells[target].id
        if extend {
            selection.insert(id)
            activeID = id
        } else {
            activate(id)
        }
        scrollTarget = id
    }

    func selectAll() {
        selection = Set(cells.map { $0.id })
    }

    @discardableResult
    func insertCell(kind: CellKind = .code, source: String = "", at position: Int? = nil, below: Bool = true) -> CellModel {
        let new = CellModel(CellData(kind: kind, source: source))
        new.isRendered = false
        var target = position ?? (index(of: activeID).map { below ? $0 + 1 : $0 } ?? cells.count)
        target = min(max(target, 0), cells.count)
        cells.insert(new, at: target)
        activate(new.id)
        scrollTarget = new.id
        markDirty()
        return new
    }

    func deleteSelected() {
        let doomed = selectedCells
        guard !doomed.isEmpty else { return }
        let firstIndex = index(of: doomed[0].id) ?? 0
        for cell in doomed.reversed() {
            if let i = index(of: cell.id) {
                deleted.append((i, cell.data))
                cells.remove(at: i)
            }
        }
        if cells.isEmpty { cells = [CellModel(CellData(kind: .code))] }
        let next = cells[min(firstIndex, cells.count - 1)]
        activate(next.id)
        markDirty()
    }

    func undoDelete() {
        guard let last = deleted.popLast() else { return }
        let restored = CellModel(last.cell)
        cells.insert(restored, at: min(last.index, cells.count))
        activate(restored.id)
        markDirty()
    }

    func copySelected() {
        NotebookDocument.clipboard = selectedCells.map { $0.data }
    }

    func cutSelected() {
        copySelected()
        deleteSelected()
    }

    func paste(below: Bool = true) {
        guard !NotebookDocument.clipboard.isEmpty else { return }
        var position = index(of: activeID).map { below ? $0 + 1 : $0 } ?? cells.count
        var lastID: String?
        for data in NotebookDocument.clipboard {
            var copy = data
            copy.id = CellData.newID()
            let model = CellModel(copy)
            cells.insert(model, at: position)
            position += 1
            lastID = model.id
        }
        if let lastID { activate(lastID) }
        markDirty()
    }

    func moveSelected(by delta: Int) {
        let moving = selectedCells
        guard let first = index(of: moving.first?.id), let last = index(of: moving.last?.id) else { return }
        if delta < 0, first > 0 {
            let above = cells.remove(at: first - 1)
            cells.insert(above, at: last)
        } else if delta > 0, last < cells.count - 1 {
            let below = cells.remove(at: last + 1)
            cells.insert(below, at: first)
        } else {
            return
        }
        scrollTarget = activeID
        markDirty()
    }

    func setKind(_ kind: CellKind) {
        for cell in selectedCells where cell.kind != kind {
            cell.kind = kind
            cell.isRendered = false
            if kind != .code {
                cell.outputs = []
                cell.executionCount = nil
            }
        }
        markDirty()
    }

    func makeHeading(_ level: Int) {
        guard let cell = activeCell else { return }
        cell.kind = .markdown
        let text = cell.source.drop(while: { $0 == "#" || $0 == " " })
        cell.source = String(repeating: "#", count: level) + " " + text
        cell.isRendered = false
        markDirty()
    }

    func mergeSelected() {
        var group = selectedCells
        if group.count < 2, let i = index(of: activeID), i + 1 < cells.count { group = [cells[i], cells[i + 1]] }
        guard group.count >= 2, let first = group.first else { return }
        first.source = group.map { $0.source }.joined(separator: "\n\n")
        for cell in group.dropFirst() {
            if let i = index(of: cell.id) { cells.remove(at: i) }
        }
        first.isRendered = false
        activate(first.id)
        markDirty()
    }

    /// Split the active cell at the cursor of its editor.
    func splitActive() {
        guard let cell = activeCell, let view = cell.textView, let i = index(of: cell.id) else { return }
        let text = view.string as NSString
        let location = min(view.selectedRange().location, text.length)
        let head = text.substring(to: location).trimmingCharacters(in: .newlines)
        let tail = text.substring(from: location).trimmingCharacters(in: .newlines)
        cell.source = head
        let new = CellModel(CellData(kind: cell.kind, source: tail))
        new.isRendered = false
        cells.insert(new, at: i + 1)
        activate(new.id)
        new.wantsFocus = true
        markDirty()
    }

    func clearOutputs(all: Bool) {
        for cell in all ? cells : selectedCells where cell.kind == .code {
            cell.outputs = []
            cell.executionCount = nil
        }
        markDirty()
    }

    func toggleOutputCollapsed() {
        for cell in selectedCells { cell.outputsCollapsed.toggle() }
        markDirty()
    }

    // MARK: Modes and focus

    func enterEditMode() {
        guard let cell = activeCell else { return }
        if cell.kind == .markdown { cell.isRendered = false }
        cell.sourceCollapsed = false
        mode = .edit
        if let view = cell.textView, view.window != nil {
            view.window?.makeFirstResponder(view)
        } else {
            cell.wantsFocus = true
            cell.objectWillChange.send()
        }
        scrollTarget = cell.id
    }

    func enterCommandMode() {
        if mode != .command { mode = .command }
        if window?.firstResponder is CellTextView {
            window?.makeFirstResponder(nil)
        }
    }

    func editorFocused(_ cell: CellModel) {
        if activeID != cell.id { activate(cell.id) }
        if mode != .edit { mode = .edit }
    }

    /// Move the cursor into the cell above or below, at its nearest edge.
    func focusNeighbour(of cell: CellModel, delta: Int) {
        guard let i = index(of: cell.id), cells.indices.contains(i + delta) else { return }
        let target = cells[i + delta]
        activate(target.id)
        if target.kind == .markdown, target.isRendered {
            enterCommandMode()
            scrollTarget = target.id
            return
        }
        let length = (target.source as NSString).length
        target.pendingSelection = NSRange(location: delta < 0 ? length : 0, length: 0)
        enterEditMode()
    }

    // MARK: Kernel

    func startKernel(named name: String? = nil) async {
        if let old = kernel {
            kernel = nil
            forgetRunning()
            await old.shutdown()
        }
        kernelMessage = "Starting…"
        let server = JupyterServer.shared
        do {
            try await server.ensureRunning()
            var chosen = name ?? metadata[NotebookDocument.environmentKey]?["environment"]?.stringValue
                ?? metadata["kernelspec"]?["name"]?.stringValue ?? server.defaultKernel
            if !server.kernelSpecs.isEmpty, !server.kernelSpecs.contains(where: { $0.name == chosen }) {
                chosen = server.defaultKernel
            }
            let session = KernelSession(kernelName: chosen)
            session.onIOPub = { [weak self] message in self?.handleIOPub(message) }
            session.onInputRequest = { [weak self] message in self?.handleInputRequest(message) }
            session.onKernelLost = { [weak self] restarted in self?.kernelLost(restarted: restarted) }
            try await session.start(notebook: url)
            kernel = session
            kernelMessage = session.displayName
            let before = metadata
            NotebookDocument.record(kernel: session.kernelName, displayName: session.displayName,
                                    language: session.language, in: &metadata)
            if metadata != before, name != nil { markDirty() }
        } catch {
            kernelMessage = "No Kernel"
            // While Python is not set up, the window says so already.
            if server.state != .needsInstall, server.state != .installing { errorMessage = error.localizedDescription }
        }
    }

    static let environmentKey = "jupyter_notebook_mac"

    /// Writes the kernel into the metadata of a notebook. An environment of
    /// this app exists on this Mac only, so the notebook names the standard
    /// Python kernel, which every other Jupyter has, and remembers the
    /// environment in a key of its own.
    static func record(kernel name: String, displayName: String, language: String, in metadata: inout [String: JSONValue]) {
        let local = name.hasPrefix(AppPython.kernelPrefix)
        metadata["kernelspec"] = .object([
            "name": .string(local ? "python3" : name),
            "display_name": .string(local ? "Python 3 (ipykernel)" : displayName),
            "language": .string(language),
        ])
        metadata[environmentKey] = local ? .object(["environment": .string(name)]) : nil
    }

    /// Whatever ran in the old kernel is over.
    private func forgetRunning() {
        kernelColumns = [:]
        for cell in cells where cell.runState != .idle || cell.inputRequest != nil {
            cell.runState = .idle
            cell.inputRequest = nil
            cell.debugLine = nil
        }
        executing.removeAll()
        answered.removeAll()
        drained.removeAll()
        debugger.reset()
        forgetWidgets()
    }

    // MARK: Libraries

    enum PythonSheet: Identifiable {
        case newEnvironment(name: String, libraries: [String])
        case install([String])

        var id: String {
            switch self {
            case .newEnvironment: return "environment"
            case .install: return "install"
            }
        }
    }

    /// Offer a new environment with the libraries this notebook imports.
    func offerEnvironment() {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let local = Set(files.map { ($0 as NSString).deletingPathExtension })
        let sources = cells.filter { $0.kind == .code }.map(\.source)
        pythonSheet = .newEnvironment(name: title, libraries: PythonPackages.required(by: sources, local: local))
    }

    struct InlineInstall {
        var cellID: String
        /// Something went wrong before pip could start.
        var problem: String?
        var isOver = false
    }

    /// Installs what a cell could not import, then runs the cell again.
    func installMissing(_ package: String, for cell: CellModel) {
        let manager = PythonManager.shared
        guard !manager.isWorking else { return }
        manager.clearMessages()
        inlineInstall = InlineInstall(cellID: cell.id)
        Task {
            do {
                if kernel == nil { await startKernel() }
                let python = try await kernelPython()
                guard await manager.install([package], python: python) else {
                    inlineInstall?.isOver = true
                    return
                }
                inlineInstall = nil
                // A failed import can leave an empty shell of the module
                // behind, which would hide the one that is there now.
                if let kernel {
                    let code = """
                    def _clean():
                        import sys, importlib
                        importlib.invalidate_caches()
                        for top in {m.split('.')[0] for m in list(sys.modules)}:
                            module = sys.modules.get(top)
                            if type(getattr(module, '__loader__', None)).__name__ in ('NamespaceLoader', '_NamespaceLoader'):
                                for m in [m for m in list(sys.modules) if m == top or m.startswith(top + '.')]:
                                    del sys.modules[m]
                    _clean()
                    del _clean
                    """
                    _ = await kernel.ask(JupyterMessage.make(type: "execute_request", content: [
                        "code": .string(code), "silent": .bool(true), "store_history": .bool(false),
                        "user_expressions": .object([:]), "allow_stdin": .bool(false), "stop_on_error": .bool(false),
                    ], session: kernel.clientSession))
                }
                if cells.contains(where: { $0.id == cell.id }) { run(cell) }
            } catch {
                inlineInstall?.problem = error.localizedDescription
                inlineInstall?.isOver = true
            }
        }
    }

    /// The Python the kernel of this notebook runs in. Libraries go there and
    /// nowhere else.
    func kernelPython() async throws -> String {
        if let known = PythonManager.shared.environment(forKernel: kernel?.kernelName) { return known.python }
        guard let kernel else { throw ServerError(message: "Start the kernel first: libraries are installed into the Python it runs in.") }
        guard language.lowercased() == "python" else { throw ServerError(message: "This notebook does not use Python.") }
        let question = JupyterMessage.make(type: "execute_request", content: [
            "code": .string(""), "silent": .bool(true), "store_history": .bool(false),
            "user_expressions": .object(["python": .string("__import__('sys').executable")]),
            "allow_stdin": .bool(false), "stop_on_error": .bool(false),
        ], session: kernel.clientSession)
        let reply = await kernel.ask(question)
        let text = reply?.content["user_expressions"]?["python"]?["data"]?["text/plain"]?.stringValue ?? ""
        let path = text.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
        guard path.hasPrefix("/") else {
            throw ServerError(message: "The kernel did not answer. Wait until the running cell is done, or interrupt it.")
        }
        return path
    }

    /// The Python that reads the code for completion, looked up once per kernel.
    func analysisPython() async -> String? {
        guard let kernel else {
            return AppPython.isReady(AppPython.defaultEnvironment) && AppSettings.shared.useOwnPython
                ? AppPython.defaultEnvironment.appendingPathComponent("bin/python").path : nil
        }
        if let known = analysis, known.kernel == kernel.kernelID { return known.python }
        guard let python = try? await kernelPython() else { return nil }
        analysis = (kernel: kernel.kernelID, python: python)
        return python
    }

    // MARK: The user's data, for completion and error notes

    /// Asks the kernel, once the cells are done, for the names in its tables and dictionaries.
    private func refreshColumns() {
        guard let kernel, language.lowercased() == "python" else { return }
        let code = "(lambda g: __import__('base64').b64encode(__import__('json').dumps({k: [c for c in list(v)[:300] if isinstance(c, str)] "
            + "for k, v in g if not k.startswith('_') and (type(v) is dict or type(v).__name__ == 'DataFrame')}).encode()).decode())"
            + "(list(globals().items()))"
        let question = JupyterMessage.make(type: "execute_request", content: [
            "code": .string(""), "silent": .bool(true), "store_history": .bool(false),
            "user_expressions": .object(["columns": .string(code)]),
            "allow_stdin": .bool(false), "stop_on_error": .bool(false),
        ], session: kernel.clientSession)
        kernel.send(question) { [weak self, weak kernel] reply in
            guard let self, self.kernel === kernel,
                  let text = reply.content["user_expressions"]?["columns"]?["data"]?["text/plain"]?.stringValue,
                  let data = Data(base64Encoded: text.trimmingCharacters(in: CharacterSet(charactersIn: "'"))),
                  let found = (try? JSONParser.parse(data))?.objectValue else { return }
            self.kernelColumns = found.mapValues { ($0.arrayValue ?? []).compactMap { $0.stringValue } }
        }
    }

    var dataHints: CompletionEngine.DataHints {
        CompletionEngine.DataHints(columns: kernelColumns, header: { [weak self] path in
            MainActor.assumeIsolated { self?.header(of: path) ?? [] }
        }, files: { [weak self] folder in
            MainActor.assumeIsolated { self?.files(in: folder) ?? [] }
        })
    }

    private func resolve(_ path: String) -> URL {
        path.hasPrefix("~") || path.hasPrefix("/") ? URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            : directory.appendingPathComponent(path)
    }

    /// The first line of a data file, so its columns are known before anything has run.
    private func header(of path: String) -> [String] {
        guard !path.contains("://") else { return [] }
        let file = resolve(path)
        guard let changed = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date else { return [] }
        if let known = headers[file.path], known.changed == changed { return known.names }
        guard let handle = try? FileHandle(forReadingFrom: file) else { return [] }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: 65_536)) ?? Data()
        let line = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\u{FEFF}", with: "")
            .split(whereSeparator: { $0.isNewline }).first.map(String.init) ?? ""
        let mark: Character = [",", ";", "\t"].max { a, b in line.filter { $0 == a }.count < line.filter { $0 == b }.count } ?? ","
        var names = [""]
        var quoted = false
        for c in line {
            if c == "\"" { quoted.toggle() } else if c == mark, !quoted { names.append("") } else { names[names.count - 1].append(c) }
        }
        names = names.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        // A first line of numbers is data, not names.
        if names.allSatisfy({ Double($0) != nil }) { names = [] }
        headers[file.path] = (changed: changed, names: names)
        return names
    }

    /// Files first, then folders; hidden ones are left out.
    private func files(in folder: String) -> [String] {
        let place = folder.isEmpty ? directory : resolve(folder)
        let found = (try? FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: [.isDirectoryKey],
                                                                  options: .skipsHiddenFiles)) ?? []
        let entries = found.prefix(2000).map { url -> (name: String, folder: Bool) in
            (url.lastPathComponent, (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false)
        }
        return entries.filter { !$0.folder }.map(\.name).sorted() + entries.filter(\.folder).map { $0.name + "/" }.sorted()
    }

    func errorContext(for cell: CellModel) -> ErrorNote.Context {
        ErrorNote.Context(source: cell.source, others: cells.filter { $0.kind == .code && $0 !== cell }.map(\.source),
                          files: files(in: "").filter { !$0.hasSuffix("/") }, columns: kernelColumns)
    }

    /// Selects the line an error points at.
    func reveal(line: Int, in cell: CellModel) {
        activate(cell.id)
        cell.sourceCollapsed = false
        let lines = cell.source.components(separatedBy: "\n")
        guard line >= 1, line <= lines.count else { return }
        let start = lines[..<(line - 1)].reduce(0) { $0 + $1.utf16.count + 1 }
        let indent = lines[line - 1].prefix { $0 == " " }.count
        cell.pendingSelection = NSRange(location: start + indent, length: lines[line - 1].utf16.count - indent)
        if let view = cell.textView, view.window != nil {
            view.applyPendingSelection()
        } else {
            cell.objectWillChange.send()
        }
        mode = .edit
        scrollTarget = cell.id
    }

    /// Changes the text of a cell in a way that can be undone while its editor is open.
    func replaceSource(of cell: CellModel, with text: String) {
        if let view = cell.textView, view.window != nil {
            let all = NSRange(location: 0, length: (view.string as NSString).length)
            if view.shouldChangeText(in: all, replacementString: text) {
                view.replaceCharacters(in: all, with: text)
                view.didChangeText()
            }
        }
        if cell.source != text {
            cell.source = text
            markDirty()
        }
    }

    func interruptKernel() {
        Task { await kernel?.interrupt() }
    }

    func restartKernel(clearOutputs: Bool = false, runAll: Bool = false) {
        Task {
            guard let kernel else {
                await startKernel()
                if runAll { self.runAll() }
                return
            }
            forgetRunning()
            await kernel.restart()
            if clearOutputs { self.clearOutputs(all: true) }
            if runAll { self.runAll() }
        }
    }

    /// The kernel process stopped without being asked to. Python had no
    /// chance to report anything, so say it here; otherwise the cell would
    /// look as if it were still running.
    private func kernelLost(restarted: Bool) {
        let waiting = cells.filter { $0.runState != .idle }
        let culprit = waiting.first(where: { $0.runState == .running }) ?? waiting.first
        forgetRunning()

        let outcome = restarted
            ? "Jupyter started a new kernel, so variables and imports are gone; run the earlier cells again."
            : "Jupyter could not start it again. Use Kernel ▸ Restart to try once more."
        guard let culprit else {
            errorMessage = "The kernel stopped unexpectedly. " + outcome
            return
        }
        let lines = [
            "The kernel died while this cell was running.",
            outcome,
            "",
            "Python itself crashed, so there is no traceback. The usual reason is two libraries that do not",
            "fit together. A clean environment with only the libraries of this notebook often solves it.",
        ]
        culprit.outputs.append(.object([
            "output_type": .string("error"),
            "ename": .string("KernelDied"),
            "evalue": .string("The kernel died while this cell was running."),
            "traceback": .array(lines.map { JSONValue.string($0) }),
        ]))
        scrollTarget = culprit.id
        markDirty()
    }

    func shutdownKernel() {
        Task {
            await kernel?.shutdown()
            kernel = nil
            kernelMessage = "No Kernel"
        }
    }

    /// Called when the window of the notebook closes.
    func close() {
        autosave?.cancel()
        if isDirty { save(checkpoint: false) }
        let session = kernel
        kernel = nil
        if AppSettings.shared.keepKernelsAlive {
            // The kernel stays; opening the notebook again connects to it.
            session?.disconnect()
        } else {
            Task { await session?.shutdown() }
        }
    }

    // MARK: Running

    func run(_ cell: CellModel) {
        switch cell.kind {
        case .markdown:
            cell.isRendered = true
        case .raw:
            break
        case .code:
            guard !cell.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            if inlineInstall?.cellID == cell.id, inlineInstall?.isOver == true { inlineInstall = nil }
            cell.outputs = []
            cell.executionCount = nil
            cell.inputRequest = nil
            cell.pendingClear = false
            cell.runState = .queued
            markDirty()
            Task {
                if kernel == nil { await startKernel() }
                guard let kernel else {
                    cell.runState = .idle
                    return
                }
                await debugger.prepare(cell)
                let message = JupyterMessage.execute(code: cell.source, session: kernel.clientSession)
                executing[message.id] = cell.id
                kernel.send(message) { [weak self] reply in self?.handleExecuteReply(reply, messageID: message.id) }
            }
        }
    }

    func runSelected(advance: Bool, insertBelow: Bool = false) {
        let targets = selectedCells
        for cell in targets { run(cell) }
        guard let last = targets.last, let i = index(of: last.id) else { return }
        if insertBelow {
            let new = insertCell(kind: .code, at: i + 1)
            new.wantsFocus = true
            mode = .edit
        } else if advance {
            if i + 1 < cells.count {
                activate(cells[i + 1].id)
                scrollTarget = cells[i + 1].id
                enterCommandMode()
            } else {
                let new = insertCell(kind: .code, at: i + 1)
                new.wantsFocus = true
                mode = .edit
            }
        } else {
            enterCommandMode()
        }
    }

    func runAll() {
        for cell in cells { run(cell) }
    }

    func runAbove() {
        guard let i = index(of: activeID) else { return }
        for cell in cells[..<i] { run(cell) }
    }

    func runBelow() {
        guard let i = index(of: activeID) else { return }
        for cell in cells[i...] { run(cell) }
    }

    private func handleExecuteReply(_ reply: JupyterMessage, messageID: String) {
        guard let cell = cell(executing[messageID]) else { return }
        // Output of this request may still be on its way: keep the request
        // until the kernel reports that it is idle again.
        if drained.remove(messageID) != nil {
            executing[messageID] = nil
        } else {
            answered.insert(messageID)
        }
        cell.runState = .idle
        cell.inputRequest = nil
        if let count = reply.content["execution_count"]?.intValue, reply.content["status"]?.stringValue != "aborted" {
            cell.executionCount = count
        }
        cell.debugLine = nil
        if executing.keys.allSatisfy({ answered.contains($0) }) {
            debugger.executionFinished()
            refreshColumns()
        }
        for payload in reply.content["payload"]?.arrayValue ?? [] {
            switch payload["source"]?.stringValue {
            case "page":
                if let text = payload["data"]?["text/plain"]?.stringValue {
                    cell.outputs.append(.object([
                        "output_type": .string("display_data"),
                        "data": .object(["text/plain": .string(text)]),
                        "metadata": .object([:]),
                    ]))
                }
            case "set_next_input":
                if let text = payload["text"]?.stringValue, let i = index(of: cell.id) {
                    insertCell(kind: .code, source: text, at: i + 1)
                }
            default:
                break
            }
        }
    }

    // MARK: Widgets

    /// What every Output widget holds, by the id of its model, and which
    /// request each of them is capturing the output of.
    private var widgetOutputs: [String: [JSONValue]] = [:]
    private var widgetCaptures: [String: String] = [:]
    private var widgetClearPending: Set<String> = []
    /// The pages which show widgets of this notebook.
    let widgetPages = NSHashTable<WidgetPage>.weakObjects()

    private func forgetWidgets() {
        widgetOutputs = [:]
        widgetCaptures = [:]
        widgetClearPending = []
    }

    /// ipywidgets leaves it to the notebook app to collect what is printed
    /// inside an Output widget (`interact`, `with out:`). Returns true when the
    /// message was such output and must not go to the cell.
    private func handleWidgetMessage(_ message: JupyterMessage) -> Bool {
        switch message.type {
        case "comm_open":
            let state = message.content["data"]?["state"]
            if state?["_model_name"]?.stringValue == "OutputModel", let id = message.content["comm_id"]?.stringValue {
                widgetOutputs[id] = state?["outputs"]?.arrayValue ?? []
                if let parent = state?["msg_id"]?.stringValue, !parent.isEmpty { widgetCaptures[parent] = id }
            }
            return true
        case "comm_msg":
            guard let id = message.content["comm_id"]?.stringValue,
                  message.content["data"]?["method"]?.stringValue == "update",
                  let state = message.content["data"]?["state"]?.objectValue else { return true }
            if let parent = state["msg_id"]?.stringValue {
                for (key, value) in widgetCaptures where value == id { widgetCaptures[key] = nil }
                if !parent.isEmpty {
                    widgetCaptures[parent] = id
                    if widgetOutputs[id] == nil { widgetOutputs[id] = [] }
                }
            }
            if let outputs = state["outputs"]?.arrayValue, widgetOutputs[id] != nil {
                widgetOutputs[id] = outputs
                widgetClearPending.remove(id)
            }
            return true
        case "comm_close":
            if let id = message.content["comm_id"]?.stringValue {
                widgetOutputs[id] = nil
                for (key, value) in widgetCaptures where value == id { widgetCaptures[key] = nil }
            }
            return true
        case "stream", "display_data", "execute_result", "error", "clear_output":
            guard let id = widgetCaptures[message.parentID] else { return false }
            var outputs = widgetOutputs[id] ?? []
            if message.type == "clear_output" {
                if message.content["wait"]?.boolValue == true {
                    widgetClearPending.insert(id)
                    return true
                }
                outputs = []
            } else {
                if widgetClearPending.remove(id) != nil { outputs = [] }
                OutputReducer.append(message, to: &outputs)
            }
            widgetOutputs[id] = outputs
            // The kernel keeps the outputs with the widget; the pages on screen get them right away.
            if let kernel {
                kernel.send(JupyterMessage.make(type: "comm_msg", content: [
                    "comm_id": .string(id),
                    "data": .object(["method": .string("update"), "state": .object(["outputs": .array(outputs)]),
                                     "buffer_paths": .array([])]),
                ], session: kernel.clientSession))
            }
            let json = JSONWriter.compactString(.array(outputs))
            for page in widgetPages.allObjects { page.setOutputs(json, of: id) }
            return true
        default:
            return false
        }
    }

    private func handleIOPub(_ message: JupyterMessage) {
        if message.type == "debug_event" {
            debugger.handleEvent(message.content)
            return
        }
        if handleWidgetMessage(message) { return }
        if message.type == "update_display_data" {
            if let id = message.content["transient"]?["display_id"]?.stringValue {
                for cell in cells where cell.kind == .code {
                    OutputReducer.update(displayID: id, with: message, in: &cell.outputs)
                }
            }
            return
        }
        guard let cell = cell(executing[message.parentID]) else { return }
        switch message.type {
        case "status":
            let state = message.content["execution_state"]?.stringValue
            if state == "busy", !answered.contains(message.parentID) { cell.runState = .running }
            if state == "idle" {
                // The last message of a request.
                if answered.remove(message.parentID) != nil {
                    executing[message.parentID] = nil
                } else {
                    drained.insert(message.parentID)
                }
            }
        case "execute_input":
            if !answered.contains(message.parentID) { cell.runState = .running }
        case "stream", "display_data", "execute_result", "error":
            if cell.pendingClear {
                cell.outputs = []
                cell.pendingClear = false
            }
            OutputReducer.append(message, to: &cell.outputs)
            if message.type == "execute_result", let count = message.content["execution_count"]?.intValue {
                cell.executionCount = count
            }
        case "clear_output":
            if message.content["wait"]?.boolValue == true {
                cell.pendingClear = true
            } else {
                cell.outputs = []
            }
        default:
            break
        }
    }

    private func handleInputRequest(_ message: JupyterMessage) {
        guard let cell = cell(executing[message.parentID]) else { return }
        cell.inputRequest = CellModel.InputRequest(prompt: message.content["prompt"]?.stringValue ?? "",
                                                   password: message.content["password"]?.boolValue ?? false,
                                                   message: message)
        scrollTarget = cell.id
    }

    func answerInput(_ value: String, for cell: CellModel) {
        guard let request = cell.inputRequest else { return }
        kernel?.sendInputReply(value, to: request.message)
        let shown = request.password ? String(repeating: "•", count: value.count) : value
        cell.outputs.append(.object([
            "output_type": .string("stream"), "name": .string("stdout"),
            "text": .string(request.prompt + shown + "\n"),
        ]))
        cell.inputRequest = nil
    }

    // MARK: Find and replace

    func refreshFind() {
        var matches: [FindMatch] = []
        if !findQuery.isEmpty {
            let options: NSString.CompareOptions = findCaseSensitive ? [] : [.caseInsensitive]
            for cell in cells {
                let text = cell.source as NSString
                var range = NSRange(location: 0, length: text.length)
                while range.length > 0 {
                    let found = text.range(of: findQuery, options: options, range: range)
                    if found.location == NSNotFound { break }
                    matches.append(FindMatch(cellID: cell.id, range: found))
                    let next = found.location + max(found.length, 1)
                    range = NSRange(location: next, length: text.length - next)
                }
            }
        }
        if matches != findMatches { findMatches = matches }
        if findIndex >= matches.count { findIndex = 0 }
    }

    func findStep(_ delta: Int) {
        refreshFind()
        guard !findMatches.isEmpty else { return }
        findIndex = (findIndex + delta + findMatches.count) % findMatches.count
        revealCurrentMatch()
    }

    func revealCurrentMatch() {
        guard findMatches.indices.contains(findIndex), let cell = cell(findMatches[findIndex].cellID) else { return }
        activate(cell.id)
        cell.pendingSelection = findMatches[findIndex].range
        if let view = cell.textView, view.window != nil, !(cell.kind == .markdown && cell.isRendered) {
            view.applyPendingSelection()
        } else {
            if cell.kind == .markdown { cell.isRendered = false }
            cell.objectWillChange.send()
        }
        scrollTarget = cell.id
    }

    func replaceCurrent() {
        refreshFind()
        guard findMatches.indices.contains(findIndex), let cell = cell(findMatches[findIndex].cellID) else { return }
        let text = cell.source as NSString
        cell.source = text.replacingCharacters(in: findMatches[findIndex].range, with: replaceText)
        markDirty()
        refreshFind()
        if !findMatches.isEmpty { revealCurrentMatch() }
    }

    func replaceAll() {
        refreshFind()
        let options: NSString.CompareOptions = findCaseSensitive ? [] : [.caseInsensitive]
        for cell in cells where findMatches.contains(where: { $0.cellID == cell.id }) {
            cell.source = cell.source.replacingOccurrences(of: findQuery, with: replaceText, options: options)
        }
        markDirty()
        refreshFind()
    }

    // MARK: Keyboard shortcuts of command mode

    /// Handle a key pressed while no editor has the focus. Returns whether the
    /// key was used.
    func handleCommandKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) { return false }
        let shift = flags.contains(.shift)
        let control = flags.contains(.control)
        let option = flags.contains(.option)
        switch event.keyCode {
        case 36, 76:
            if shift { runSelected(advance: true) }
            else if control { runSelected(advance: false) }
            else if option { runSelected(advance: false, insertBelow: true) }
            else { enterEditMode() }
            return true
        case 126: moveActive(by: -1, extend: shift); return true
        case 125: moveActive(by: 1, extend: shift); return true
        case 53: selection = activeID.map { [$0] } ?? []; return true
        default: break
        }
        guard !control, !option, let key = event.charactersIgnoringModifiers?.lowercased(), key.count == 1 else {
            return false
        }
        let previous = lastKey
        lastKey = (key, Date())
        let doubled = previous?.character == key && Date().timeIntervalSince(previous!.time) < 0.8
        switch key {
        case "a": insertCell(below: false)
        case "b": insertCell(below: true)
        case "k": moveActive(by: -1, extend: shift)
        case "j": moveActive(by: 1, extend: shift)
        case "x": cutSelected()
        case "c": copySelected()
        case "v": paste(below: !shift)
        case "z": undoDelete()
        case "d": if doubled { deleteSelected(); lastKey = nil }
        case "i": if doubled { interruptKernel(); lastKey = nil }
        case "0": if doubled { restartKernel(); lastKey = nil }
        case "m": if shift { mergeSelected() } else { setKind(.markdown) }
        case "y": setKind(.code)
        case "r": setKind(.raw)
        case "1", "2", "3", "4", "5", "6": makeHeading(Int(key) ?? 1)
        case "l": AppSettings.shared.showLineNumbers.toggle(); objectWillChange.send()
        case "o": toggleOutputCollapsed()
        case "f": showFind = true
        case "s": save()
        default: return false
        }
        return true
    }
}

import SwiftUI
import UniformTypeIdentifiers

struct FileItem: Identifiable, Hashable {
    var url: URL
    var name: String
    var isDirectory: Bool
    var modified: Date
    var size: Int64
    var id: String { url.path }
}

@MainActor
final class FileBrowserModel: ObservableObject {
    @Published var folder: URL
    @Published var items: [FileItem] = []
    @Published var showHidden = false
    @Published var filter = ""
    @Published var sortOrder = [KeyPathComparator(\FileItem.name, comparator: .localizedStandard)]
    @Published var errorMessage: String?

    init(folder: URL) {
        self.folder = folder
        reload()
    }

    var visibleItems: [FileItem] {
        let filtered = filter.isEmpty ? items : items.filter { $0.name.localizedCaseInsensitiveContains(filter) }
        let sorted = filtered.sorted(using: sortOrder)
        // Folders first, as in Jupyter.
        return sorted.filter { $0.isDirectory } + sorted.filter { !$0.isDirectory }
    }

    func go(to url: URL) {
        folder = url.standardizedFileURL
        AppSettings.shared.lastFolder = folder.path
        filter = ""
        reload()
    }

    func reload() {
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey]
        let options: FileManager.DirectoryEnumerationOptions = showHidden ? [] : [.skipsHiddenFiles]
        do {
            let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: options)
            items = urls.map { url in
                let values = try? url.resourceValues(forKeys: Set(keys))
                return FileItem(url: url, name: url.lastPathComponent, isDirectory: values?.isDirectory ?? false,
                                modified: values?.contentModificationDate ?? .distantPast,
                                size: Int64(values?.fileSize ?? 0))
            }
        } catch {
            items = []
            errorMessage = "This folder could not be read: \(error.localizedDescription)"
        }
    }

    private func freeName(_ base: String, ext: String) -> URL {
        var candidate = folder.appendingPathComponent(ext.isEmpty ? base : "\(base).\(ext)")
        var counter = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent(ext.isEmpty ? "\(base)\(counter)" : "\(base)\(counter).\(ext)")
            counter += 1
        }
        return candidate
    }

    func newNotebook(kernel: KernelSpec?) -> URL? {
        var file = NotebookFile()
        if let kernel {
            file.metadata["kernelspec"] = .object([
                "name": .string(kernel.name), "display_name": .string(kernel.displayName),
                "language": .string(kernel.language),
            ])
        }
        let url = freeName("Untitled", ext: "ipynb")
        do {
            try file.serialized().write(to: url)
            reload()
            return url
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func newFile(ext: String) -> URL? {
        let url = freeName("untitled", ext: ext)
        guard FileManager.default.createFile(atPath: url.path, contents: Data()) else {
            errorMessage = "The file could not be created."
            return nil
        }
        reload()
        return url
    }

    func newFolder() {
        do {
            try FileManager.default.createDirectory(at: freeName("Untitled Folder", ext: ""), withIntermediateDirectories: false)
            reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func rename(_ item: FileItem, to name: String) {
        let clean = name.trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty, clean != item.name, !clean.contains("/") else { return }
        do {
            try FileManager.default.moveItem(at: item.url, to: folder.appendingPathComponent(clean))
            reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func duplicate(_ item: FileItem) {
        let base = item.url.deletingPathExtension().lastPathComponent + "-Copy"
        do {
            try FileManager.default.copyItem(at: item.url, to: freeName(base, ext: item.url.pathExtension))
            reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func trash(_ items: [FileItem]) {
        for item in items {
            do {
                try FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        reload()
    }

    func importFiles(_ urls: [URL]) {
        for url in urls where url.deletingLastPathComponent().standardizedFileURL != folder.standardizedFileURL {
            let target = freeName(url.deletingPathExtension().lastPathComponent, ext: url.pathExtension)
            do {
                try FileManager.default.copyItem(at: url, to: target)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        reload()
    }
}

/// The file browser: the first window of the app, like the Jupyter tree page.
struct FileBrowserView: View {
    @StateObject private var model: FileBrowserModel
    @ObservedObject private var server = JupyterServer.shared
    @Environment(\.openWindow) private var openWindow
    @State private var selection = Set<FileItem.ID>()
    @State private var tab = 0
    @State private var renaming: FileItem?
    @State private var newName = ""
    @State private var importing = false

    init(folder: URL) {
        _model = StateObject(wrappedValue: FileBrowserModel(folder: folder))
    }

    private var selectedItems: [FileItem] { model.items.filter { selection.contains($0.id) } }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if tab == 0 { fileTable } else { RunningView() }
        }
        .navigationTitle(model.folder.lastPathComponent.isEmpty ? "/" : model.folder.lastPathComponent)
        .navigationSubtitle(model.folder.path)
        .toolbar { toolbar }
        .background(WindowAccessor { window in
            window.tabbingMode = .preferred
            window.representedURL = model.folder
        })
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { model.importFiles(urls) }
        }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") {
                if let item = renaming { model.rename(item, to: newName) }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .alert("Jupyter Notebook", isPresented: Binding(get: { model.errorMessage != nil },
                                                        set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.reload()
        }
    }

    // MARK: Header

    private var pathParts: [(name: String, url: URL)] {
        var parts: [(name: String, url: URL)] = []
        var url = model.folder.standardizedFileURL
        while url.path != "/" {
            parts.insert((name: url.lastPathComponent, url: url), at: 0)
            url = url.deletingLastPathComponent()
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        if let index = parts.firstIndex(where: { $0.url == home }) {
            return [(name: "Home", url: home)] + Array(parts[(index + 1)...])
        }
        return [(name: "/", url: URL(fileURLWithPath: "/"))] + parts
    }

    private var header: some View {
        HStack(spacing: 10) {
            Picker("", selection: $tab) {
                Text("Files").tag(0)
                Text("Running").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 3) {
                    ForEach(Array(pathParts.enumerated()), id: \.offset) { index, part in
                        if index > 0 { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary) }
                        Button(part.name) { model.go(to: part.url) }
                            .buttonStyle(.plain)
                            .foregroundStyle(index == pathParts.count - 1 ? Color.primary : Color.secondary)
                            .fontWeight(index == pathParts.count - 1 ? .semibold : .regular)
                    }
                }
            }
            Spacer(minLength: 8)
            TextField("Filter", text: $model.filter)
                .textFieldStyle(.roundedBorder)
                .frame(width: 160)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                Section("Notebook") {
                    if server.kernelSpecs.isEmpty {
                        Button("Notebook") { create(model.newNotebook(kernel: nil)) }
                    }
                    ForEach(server.kernelSpecs) { spec in
                        Button(spec.displayName) { create(model.newNotebook(kernel: spec)) }
                    }
                }
                Divider()
                Button("Terminal") { openWindow(value: TerminalLink.url(for: model.folder)) }
                Button("Text File") { create(model.newFile(ext: "txt")) }
                Button("Markdown File") { create(model.newFile(ext: "md")) }
                Button("Python File") { create(model.newFile(ext: "py")) }
                Button("Folder") { model.newFolder() }
            } label: {
                Label("New", systemImage: "plus")
            }
            .help("New notebook, file, folder or terminal")
            Button { importing = true } label: { Label("Upload", systemImage: "square.and.arrow.up") }
                .help("Copy files into this folder")
            Button { model.reload() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                .help("Refresh")
            Toggle(isOn: Binding(get: { model.showHidden }, set: { model.showHidden = $0; model.reload() })) {
                Label("Hidden Files", systemImage: "eye")
            }
            .help("Show hidden files")
        }
    }

    private func create(_ url: URL?) {
        if let url { openWindow(value: url) }
    }

    // MARK: Files

    private func open(_ item: FileItem) {
        if item.isDirectory {
            selection = []
            model.go(to: item.url)
        } else {
            openWindow(value: item.url)
        }
    }

    private var fileTable: some View {
        Table(model.visibleItems, selection: $selection, sortOrder: $model.sortOrder) {
            TableColumn("Name", value: \.name) { item in
                HStack(spacing: 8) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.path))
                        .resizable()
                        .frame(width: 18, height: 18)
                    Text(item.name)
                        .lineLimit(1)
                }
            }
            TableColumn("Last Modified", value: \.modified) { item in
                Text(item.modified == .distantPast ? "" : item.modified.formatted(.relative(presentation: .named)))
                    .foregroundStyle(.secondary)
            }
            .width(min: 110, ideal: 150, max: 220)
            TableColumn("Size", value: \.size) { item in
                Text(item.isDirectory ? "" : ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .width(min: 70, ideal: 90, max: 130)
        }
        .contextMenu(forSelectionType: FileItem.ID.self) { ids in
            let chosen = model.items.filter { ids.contains($0.id) }
            if let first = chosen.first {
                Button("Open") { chosen.forEach(open) }
                if chosen.count == 1 {
                    Button("Rename…") {
                        newName = first.name
                        renaming = first
                    }
                    Button("Duplicate") { model.duplicate(first) }
                }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(chosen.map { $0.url }) }
                Button("Copy Path") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(first.url.path, forType: .string)
                }
                Divider()
                Button("Move to Trash", role: .destructive) { model.trash(chosen) }
            } else {
                Button("New Folder") { model.newFolder() }
                Button("Refresh") { model.reload() }
            }
        } primaryAction: { ids in
            model.items.filter { ids.contains($0.id) }.forEach(open)
        }
        .onDeleteCommand { model.trash(selectedItems) }
        .dropDestination(for: URL.self) { urls, _ in
            model.importFiles(urls)
            return true
        }
    }
}

/// The kernels that are running, with a button to shut each one down.
struct RunningView: View {
    @ObservedObject private var server = JupyterServer.shared
    @State private var sessions: [JupyterServer.RunningSession] = []

    var body: some View {
        List {
            Section("Kernels") {
                if sessions.isEmpty {
                    Text("No kernel is running.").foregroundStyle(.secondary)
                }
                ForEach(sessions) { session in
                    HStack {
                        Image(systemName: "book.closed")
                        VStack(alignment: .leading) {
                            Text((session.path as NSString).lastPathComponent)
                            Text("\(session.kernelName) · \(session.state)").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Shut Down") {
                            Task {
                                await server.shutdownSession(session.id)
                                sessions = await server.runningSessions()
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .task {
            while !Task.isCancelled {
                sessions = await server.runningSessions()
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }
}

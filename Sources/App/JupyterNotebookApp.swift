import SwiftUI

@main
struct JupyterNotebookApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var settings = AppSettings.shared

    var body: some Scene {
        WindowGroup(for: URL.self) { $url in
            RootView(url: url ?? settings.startFolder)
                .environmentObject(settings)
        }
        .defaultSize(width: 1080, height: 760)
        .commands { AppCommands() }

        Window("Server Log", id: "server-log") {
            ServerLogView()
        }
        .defaultSize(width: 720, height: 420)

        Window("Libraries", id: "libraries") {
            LibraryManagerView()
        }
        .defaultSize(width: 760, height: 520)

        Settings {
            SettingsView().environmentObject(settings)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = true
        AppSettings.shared.applyAppearance()
        Task { try? await JupyterServer.shared.ensureRunning() }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        OpenRequests.shared.open(urls)
    }

    func applicationWillTerminate(_ notification: Notification) {
        for document in NotebookDocument.open.allObjects where document.isDirty {
            document.save(checkpoint: false)
        }
        JupyterServer.shared.stop()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

/// Files and folders the system asks the app to open (a double click in
/// Finder, a drop on the Dock icon). They wait here until a window can open them.
@MainActor
final class OpenRequests {
    static let shared = OpenRequests()
    private var pending: [URL] = []
    private var opener: ((URL) -> Void)?

    func open(_ urls: [URL]) {
        if let opener {
            urls.forEach(opener)
        } else {
            pending.append(contentsOf: urls)
        }
    }

    func register(_ opener: @escaping (URL) -> Void) {
        self.opener = opener
        let waiting = pending
        pending = []
        waiting.forEach(opener)
    }
}

struct SaveActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

extension FocusedValues {
    /// Saves whatever the front window shows.
    var saveAction: (() -> Void)? {
        get { self[SaveActionKey.self] }
        set { self[SaveActionKey.self] = newValue }
    }
}

/// Every window shows one URL: a folder, a notebook, another file or a terminal.
struct RootView: View {
    let url: URL
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var server = JupyterServer.shared

    private var isDirectory: Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
    }

    var body: some View {
        VStack(spacing: 0) {
            if case .failed(let message) = server.state {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                    Text(message).font(.callout).lineLimit(2)
                    Spacer()
                    Button("Try Again") { Task { await server.restart() } }
                    Button("Show Log") { openWindow(id: "server-log") }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color.yellow.opacity(0.12))
                Divider()
            }
            // The setup screen covers the window and does not replace what it
            // shows, so edits in an open notebook stay.
            ZStack {
                let covered = server.state == .needsInstall || server.state == .installing
                content
                    .opacity(covered ? 0 : 1)
                    .disabled(covered)
                if covered {
                    SetUpPythonView(server: server)
                }
            }
        }
        .onAppear {
            let action = openWindow
            OpenRequests.shared.register { url in action(value: url) }
        }
    }

    @ViewBuilder
    private var content: some View {
        if url.scheme == TerminalLink.scheme {
            TerminalWindowView(folder: TerminalLink.folder(of: url))
        } else if isDirectory {
            FileBrowserView(folder: url)
        } else if url.pathExtension.lowercased() == "ipynb" {
            NotebookView(url: url)
        } else if FileManager.default.fileExists(atPath: url.path) {
            TextFileView(url: url)
        } else {
            VStack(spacing: 10) {
                Image(systemName: "questionmark.folder").font(.largeTitle).foregroundStyle(.secondary)
                Text("\(url.lastPathComponent) is no longer there.")
                Button("Open Home Folder") { openWindow(value: FileManager.default.homeDirectoryForCurrentUser) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct ServerLogView: View {
    @ObservedObject private var server = JupyterServer.shared

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(server.log.isEmpty ? "The Jupyter server has not written anything yet." : server.log)
                    .font(.system(size: 11.5, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .id("log")
            }
            .onChange(of: server.log) { _ in proxy.scrollTo("log", anchor: .bottom) }
        }
        .frame(minWidth: 480, minHeight: 240)
        .toolbar {
            Button("Restart Server") { Task { await server.restart() } }
        }
    }
}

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
            if server.state == .needsInstall || server.state == .installing {
                InstallJupyterView(server: server)
            } else {
                content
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


/// Shown instead of the window's content when the Mac has no Jupyter: the app
/// installs Jupyter and the Python kernel itself, so nobody has to open Terminal.
struct InstallJupyterView: View {
    @ObservedObject var server: JupyterServer

    private var installing: Bool { server.state == .installing }

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "shippingbox").font(.system(size: 40, weight: .light)).foregroundStyle(.secondary)
            Text(installing ? "Installing Jupyter…" : "Jupyter is not installed yet").font(.title2.weight(.semibold))
            Text("Notebooks run on Jupyter and a Python kernel. The app can install both for you (`pip install notebook ipykernel`) into its own folder, so nothing else on your Mac changes.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 460)
                .fixedSize(horizontal: false, vertical: true)
            if let error = server.installError, !installing {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: 460)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if installing || !server.installLog.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        Text(server.installLog.isEmpty ? "Starting…" : server.installLog)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .id("end")
                    }
                    .frame(maxWidth: 520)
                    .frame(height: 150)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
                    .onChange(of: server.installLog) { _ in proxy.scrollTo("end", anchor: .bottom) }
                }
            }
            if installing {
                ProgressView().controlSize(.small)
                Text("This takes a minute or two.").font(.caption).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 10) {
                    Button("Try Again") { Task { await server.restart() } }
                    Button(server.installError == nil ? "Install Jupyter" : "Install Again") {
                        Task { await server.installJupyter() }
                    }
                    .keyboardShortcut(.defaultAction)
                }
                .controlSize(.large)
                Text("Already have Jupyter somewhere else? Put its full path in Settings ▸ Jupyter and press Try Again.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
            }
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }
}

import SwiftUI
import SwiftTerm

/// Windows of the app are opened for a URL; a terminal uses its own scheme.
enum TerminalLink {
    static let scheme = "jupyter-terminal"

    static func url(for folder: URL) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "local"
        components.path = folder.path
        // A different URL each time, so several terminals can be open in one folder.
        components.queryItems = [URLQueryItem(name: "id", value: UUID().uuidString)]
        return components.url ?? URL(string: "\(scheme)://local/")!
    }

    static func folder(of url: URL) -> URL {
        let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.path ?? ""
        return URL(fileURLWithPath: path.isEmpty ? NSHomeDirectory() : path, isDirectory: true)
    }
}

/// A native terminal which runs the login shell in a folder.
struct TerminalScreen: NSViewRepresentable {
    let folder: URL
    @Binding var title: String

    func makeCoordinator() -> Coordinator { Coordinator(title: $title) }

    func makeNSView(context: Context) -> LocalProcessTerminalView {
        let view = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        view.processDelegate = context.coordinator
        view.font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
        view.nativeBackgroundColor = .textBackgroundColor
        view.nativeForegroundColor = .textColor
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let quoted = "'" + folder.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        view.startProcess(executable: "/bin/zsh", args: ["-c", "cd \(quoted) && exec \(shell) -l"])
        if AppSettings.shared.useOwnPython, AppPython.isReady(AppPython.defaultEnvironment) {
            // `python` and `pip` typed here mean the app's Python, whatever the
            // login files of the shell put first.
            let activate = shell.hasSuffix("fish") ? "activate.fish" : "activate"
            view.send(txt: " source '\(AppPython.defaultEnvironment.path)/bin/\(activate)'; clear\n")
        }
        return view
    }

    func updateNSView(_ view: LocalProcessTerminalView, context: Context) {
        view.nativeBackgroundColor = .textBackgroundColor
        view.nativeForegroundColor = .textColor
    }

    final class Coordinator: NSObject, LocalProcessTerminalViewDelegate {
        var title: Binding<String>

        init(title: Binding<String>) { self.title = title }

        func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

        func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
            let binding = self.title
            Task { @MainActor in binding.wrappedValue = title }
        }

        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

        func processTerminated(source: TerminalView, exitCode: Int32?) {
            Task { @MainActor in source.window?.performClose(nil) }
        }
    }
}

struct TerminalWindowView: View {
    let folder: URL
    @State private var title = "Terminal"

    var body: some View {
        TerminalScreen(folder: folder, title: $title)
            .padding(6)
            .background(SwiftUI.Color(nsColor: .textBackgroundColor))
            .frame(minWidth: 520, minHeight: 300)
            .navigationTitle(title.isEmpty ? "Terminal" : title)
            .navigationSubtitle(folder.path)
            .background(WindowAccessor { $0.tabbingMode = .preferred })
    }
}

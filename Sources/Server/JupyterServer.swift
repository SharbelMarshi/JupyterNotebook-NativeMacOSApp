import Foundation
import Combine
import Darwin

struct ServerError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct KernelSpec: Identifiable, Hashable {
    var name: String
    var displayName: String
    var language: String
    var id: String { name }
}

/// The Jupyter server that runs the kernels. The app starts one in the
/// background and talks to it over its local web API; no web page is shown.
@MainActor
final class JupyterServer: ObservableObject {
    static let shared = JupyterServer()

    enum State: Equatable {
        case stopped
        case starting
        case running
        case failed(String)
        /// No Jupyter was found on this Mac; the app offers to install its own.
        case needsInstall
        case installing
    }

    @Published private(set) var state: State = .stopped
    @Published private(set) var log = ""
    /// What the installer printed, and why it stopped when it failed.
    @Published private(set) var installLog = ""
    @Published private(set) var installError: String?
    @Published private(set) var kernelSpecs: [KernelSpec] = []
    @Published private(set) var defaultKernel = "python3"

    private(set) var port = 0
    private(set) var token = ""
    private var process: Process?
    private var serverPID: Int32 = 0
    private var startTask: Task<Void, Error>?

    var baseURL: URL { URL(string: "http://127.0.0.1:\(port)")! }

    // MARK: Starting and stopping

    /// Wait until the server answers; start it when it is not running.
    func ensureRunning() async throws {
        if state == .running { return }
        if let task = startTask {
            try await task.value
            return
        }
        let task = Task { try await self.start() }
        startTask = task
        defer { startTask = nil }
        try await task.value
    }

    private func start() async throws {
        state = .starting
        port = JupyterServer.freePort()
        token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()

        let settings = AppSettings.shared
        let typed = settings.jupyterCommand.trimmingCharacters(in: .whitespaces)
        var command = typed.isEmpty ? "jupyter" : typed
        // Jupyter from the user's own Python first; then the copy the app installed for itself.
        if await runShell("command -v \(command) >/dev/null 2>&1") != 0 {
            let own = JupyterServer.ownEnvironment.appendingPathComponent("bin/jupyter").path
            if typed.isEmpty, FileManager.default.isExecutableFile(atPath: own) {
                command = "'\(own)'"
            } else if typed.isEmpty {
                state = .needsInstall
                throw ServerError(message: "Jupyter is not installed yet.")
            } else {
                let hint = "`\(typed)` was not found. Check the Jupyter command in Settings ▸ Jupyter."
                state = .failed(hint)
                throw ServerError(message: hint)
            }
        }
        let arguments = [
            "--no-browser", "--port=\(port)", "--ServerApp.port_retries=0",
            "--IdentityProvider.token=\(token)", "--ServerApp.token=\(token)",
            "--ServerApp.root_dir=/", "--ContentsManager.allow_hidden=True",
            "--ServerApp.open_browser=False",
        ].joined(separator: " ") + " " + settings.serverFlags
        // A login shell, so that conda, pyenv and Homebrew are on the path
        // exactly as they are in Terminal. The script also stops servers left
        // behind by an earlier run of the app that was killed, and stops this
        // server as soon as the app is gone.
        let appPID = ProcessInfo.processInfo.processIdentifier
        let script = """
        for p in $(pgrep -f -- 'ServerApp.port_retries=0 .*ServerApp.root_dir=/ '); do \
        [ "$(ps -o ppid= -p $p | tr -d ' ')" = "1" ] && kill $p; done 2>/dev/null
        if \(command) server --version >/dev/null 2>&1; then \(command) server \(arguments) & \
        else \(command) notebook \(arguments) & fi
        pid=$!
        echo "JUPYTER_NATIVE_PID=$pid"
        trap "kill $pid 2>/dev/null" TERM INT HUP
        ( while kill -0 \(appPID) 2>/dev/null && kill -0 $pid 2>/dev/null; do sleep 2; done; kill $pid 2>/dev/null ) &
        wait $pid
        """

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-l", "-i", "-c", script]
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        var environment = ProcessInfo.processInfo.environment
        environment["PYTHONUNBUFFERED"] = "1"
        environment["TERM"] = "dumb"
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            let text = String(decoding: data, as: UTF8.self)
            Task { @MainActor in self?.appendLog(text) }
        }
        process.terminationHandler = { [weak self] finished in
            Task { @MainActor in
                guard let self, self.process === finished else { return }
                self.process = nil
                if self.state == .running || self.state == .starting {
                    self.state = .failed("The Jupyter server stopped (exit code \(finished.terminationStatus)).")
                }
            }
        }
        appendLog("$ \(command) server (port \(port))\n")
        do {
            try process.run()
        } catch {
            state = .failed("Could not start the shell: \(error.localizedDescription)")
            throw ServerError(message: "Could not start the Jupyter server.")
        }
        self.process = process

        // Wait for the server to answer.
        let deadline = Date().addingTimeInterval(90)
        while Date() < deadline {
            if self.process == nil {
                let hint = "Jupyter did not start. Check that `\(command) --version` works in Terminal, then see Server ▸ Show Server Log."
                state = .failed(hint)
                throw ServerError(message: hint)
            }
            if (try? await request("GET", "/api/status")) != nil {
                state = .running
                await loadKernelSpecs()
                return
            }
            try await Task.sleep(nanoseconds: 300_000_000)
        }
        stop()
        state = .failed("The Jupyter server did not answer in time.")
        throw ServerError(message: "The Jupyter server did not answer in time.")
    }

    // MARK: Installing Jupyter

    /// The Python environment the app keeps for itself when the Mac has no Jupyter.
    /// The path has no spaces, which keeps every Python tool happy.
    static var ownEnvironment: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/JupyterNotebook/python", isDirectory: true)
    }

    /// Run a line in the user's login shell and wait for it. Returns the exit code.
    @discardableResult
    private func runShell(_ script: String, output: ((String) -> Void)? = nil) async -> Int32 {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-l", "-i", "-c", script]
            process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
            var environment = ProcessInfo.processInfo.environment
            environment["TERM"] = "dumb"
            environment["PYTHONUNBUFFERED"] = "1"
            environment["PIP_DISABLE_PIP_VERSION_CHECK"] = "1"
            process.environment = environment
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            process.standardInput = FileHandle.nullDevice
            pipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty, let output else { return }
                let text = String(decoding: data, as: UTF8.self)
                Task { @MainActor in output(text) }
            }
            process.terminationHandler = { finished in
                pipe.fileHandleForReading.readabilityHandler = nil
                continuation.resume(returning: finished.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                pipe.fileHandleForReading.readabilityHandler = nil
                continuation.resume(returning: -1)
            }
        }
    }

    /// Install Jupyter and the Python kernel into the app's own folder
    /// (`pip install notebook ipykernel` in a virtual environment), then start the server.
    func installJupyter() async {
        guard state != .installing else { return }
        stop()
        state = .installing
        installError = nil
        installLog = ""
        let folder = JupyterServer.ownEnvironment
        try? FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        let env = folder.path
        let script = """
        PY="$(command -v python3)"
        if [ -z "$PY" ] || ! "$PY" -c 'import venv, ensurepip' >/dev/null 2>&1; then echo JUPYTER_NATIVE_NO_PYTHON; exit 3; fi
        echo "Python: $("$PY" --version 2>&1) ($PY)"
        echo "Creating the environment in \(env)"
        "$PY" -m venv '\(env)' || exit 4
        '\(env)/bin/python' -m pip install --upgrade pip || exit 5
        echo "pip install notebook ipykernel ipywidgets"
        '\(env)/bin/python' -m pip install notebook ipykernel ipywidgets || exit 6
        '\(env)/bin/jupyter' --version || exit 7
        echo JUPYTER_NATIVE_INSTALLED
        """
        let code = await runShell(script) { [weak self] text in
            guard let self else { return }
            self.installLog += ANSIParser.strip(text)
            if self.installLog.count > 60_000 { self.installLog = String(self.installLog.suffix(40_000)) }
        }
        appendLog("--- Installing Jupyter ---\n" + installLog + "\n")
        if code == 0, installLog.contains("JUPYTER_NATIVE_INSTALLED") {
            state = .stopped
            try? await ensureRunning()
            return
        }
        if installLog.contains("JUPYTER_NATIVE_NO_PYTHON") {
            installError = "Python 3 was not found on this Mac. Install it from python.org (or accept the developer tools window if macOS opened one), then press Install again."
        } else if code == 5 || code == 6 {
            installError = "pip could not download the packages. Check the internet connection and press Install again."
        } else {
            installError = "The installation stopped (step \(code)). The lines above say why."
        }
        state = .needsInstall
    }

    func stop() {
        guard let process else { return }
        self.process = nil
        if serverPID > 0 { kill(serverPID, SIGTERM) }
        serverPID = 0
        process.terminate()
        state = .stopped
    }

    func restart() async {
        stop()
        try? await Task.sleep(nanoseconds: 500_000_000)
        try? await ensureRunning()
    }

    private func appendLog(_ text: String) {
        if serverPID == 0, let marker = text.range(of: "JUPYTER_NATIVE_PID=") {
            serverPID = Int32(text[marker.upperBound...].prefix(while: { $0.isNumber })) ?? 0
        }
        log += ANSIParser.strip(text)
        if log.count > 200_000 { log = String(log.suffix(150_000)) }
    }

    private static func freePort() -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return 8899 }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0 else { return 8899 }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        guard named == 0 else { return 8899 }
        return Int(UInt16(bigEndian: address.sin_port))
    }

    // MARK: Web API

    func urlRequest(_ method: String, _ path: String) -> URLRequest {
        var request = URLRequest(url: URL(string: baseURL.absoluteString + path)!)
        request.httpMethod = method
        request.setValue("token \(token)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 60
        return request
    }

    @discardableResult
    func request(_ method: String, _ path: String, body: JSONValue? = nil) async throws -> JSONValue {
        let data = try await requestData(method, path, body: body)
        if data.isEmpty { return .null }
        return (try? JSONParser.parse(data)) ?? .null
    }

    func requestData(_ method: String, _ path: String, body: JSONValue? = nil) async throws -> Data {
        var request = urlRequest(method, path)
        if let body {
            request.httpBody = Data(JSONWriter.compactString(body).utf8)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            let message = (try? JSONParser.parse(data))?["message"]?.stringValue
                ?? String(decoding: data.prefix(300), as: UTF8.self)
            throw ServerError(message: "Jupyter answered \(http.statusCode): \(message)")
        }
        return data
    }

    /// A path of the file system written the way the server wants it in a URL.
    static func apiPath(_ url: URL) -> String {
        let trimmed = url.path.hasPrefix("/") ? String(url.path.dropFirst()) : url.path
        return trimmed.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? trimmed
    }

    func loadKernelSpecs() async {
        guard let result = try? await request("GET", "/api/kernelspecs") else { return }
        defaultKernel = result["default"]?.stringValue ?? "python3"
        var specs: [KernelSpec] = []
        for (name, value) in result["kernelspecs"]?.objectValue ?? [:] {
            let spec = value["spec"]
            specs.append(KernelSpec(name: name, displayName: spec?["display_name"]?.stringValue ?? name,
                                    language: spec?["language"]?.stringValue ?? ""))
        }
        kernelSpecs = specs.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    struct RunningSession: Identifiable, Hashable {
        var id: String
        var path: String
        var kernelID: String
        var kernelName: String
        var state: String
    }

    func runningSessions() async -> [RunningSession] {
        guard state == .running, let result = try? await request("GET", "/api/sessions") else { return [] }
        return (result.arrayValue ?? []).map { item in
            RunningSession(id: item["id"]?.stringValue ?? "", path: "/" + (item["path"]?.stringValue ?? ""),
                           kernelID: item["kernel"]?["id"]?.stringValue ?? "",
                           kernelName: item["kernel"]?["name"]?.stringValue ?? "",
                           state: item["kernel"]?["execution_state"]?.stringValue ?? "")
        }
    }

    func shutdownSession(_ id: String) async {
        _ = try? await request("DELETE", "/api/sessions/\(id)")
    }
}

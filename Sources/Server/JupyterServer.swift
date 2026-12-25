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
        /// The app has no Python yet and offers to install its own.
        case needsInstall
        case installing
    }

    @Published private(set) var state: State = .stopped
    @Published private(set) var log = ""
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
        if state == .installing { throw ServerError(message: "Python is still being set up.") }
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
        let own = settings.useOwnPython
        let typed = settings.jupyterCommand.trimmingCharacters(in: .whitespaces)
        var command = typed.isEmpty ? "jupyter" : typed
        if own {
            // The app's own Python; nothing from Terminal is involved.
            guard AppPython.isReady(AppPython.defaultEnvironment) else {
                state = .needsInstall
                throw ServerError(message: "Python is not set up yet.")
            }
            command = "'\(AppPython.defaultEnvironment.path)/bin/jupyter'"
        } else if await runShell("command -v \(command) >/dev/null 2>&1") != 0 {
            let hint = "`\(command)` was not found in Terminal's Python. Choose the app's own Python in Settings ▸ Python, or correct the command there."
            state = .failed(hint)
            throw ServerError(message: hint)
        }
        let arguments = [
            "--no-browser", "--port=\(port)", "--ServerApp.port_retries=0",
            "--IdentityProvider.token=\(token)", "--ServerApp.token=\(token)",
            "--ServerApp.root_dir=/", "--ContentsManager.allow_hidden=True",
            "--ServerApp.open_browser=False",
        ].joined(separator: " ") + " " + settings.serverFlags
        // The app's own Python gets a plain shell, so that a conda set up in
        // .zshrc cannot get in between. Terminal's Python gets a login shell,
        // which finds what Terminal finds. The script also stops servers left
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
        process.arguments = own ? ["-f", "-c", script] : ["-l", "-i", "-c", script]
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        if own {
            process.environment = AppPython.processEnvironment()
        } else {
            var environment = ProcessInfo.processInfo.environment
            environment["PYTHONUNBUFFERED"] = "1"
            environment["TERM"] = "dumb"
            environment["JUPYTER_PATH"] = AppPython.share.path
            process.environment = environment
        }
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
                let hint = own ? "Jupyter did not start. Kernel ▸ Show Server Log says why."
                    : "Jupyter did not start. Check that `\(command) --version` works in Terminal, then see Kernel ▸ Show Server Log."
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

    /// Run a line in the user's login shell and wait for it. Returns the exit code.
    private func runShell(_ script: String) async -> Int32 {
        var environment = ProcessInfo.processInfo.environment
        environment["TERM"] = "dumb"
        return await CommandRun().run("/bin/zsh", ["-l", "-i", "-c", script], environment: environment).code
    }

    /// Install Python, Jupyter and the kernel into the app's own folder, then
    /// start the server and give every open notebook its kernel.
    func installJupyter(libraries: [String]) async {
        guard state != .installing else { return }
        stop()
        state = .installing
        AppSettings.shared.useOwnPython = true
        let done = await PythonManager.shared.setUpDefault(libraries: libraries)
        appendLog("--- Setting up Python ---\n" + PythonManager.shared.log + "\n")
        state = done ? .stopped : .needsInstall
        if done { await startAndReconnect() }
    }

    /// Start the server; notebooks that are open get a new kernel, because the
    /// old ones stopped with the old server.
    private func startAndReconnect() async {
        guard (try? await ensureRunning()) != nil else { return }
        for document in NotebookDocument.open.allObjects where document.didAutoStart {
            await document.startKernel()
        }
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
        await startAndReconnect()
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

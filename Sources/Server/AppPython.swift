import Foundation

/// The Python that belongs to the app. It is a complete, separate copy, so it
/// shares nothing with Anaconda, Homebrew or the Python of the system.
/// It lives in the Library folder and not inside the app itself, because
/// adding libraries to a signed app would break its signature.
enum AppPython {
    /// The path has no spaces, which keeps every Python tool happy.
    static var root: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/JupyterNotebook", isDirectory: true)
    }

    static let version = "3.13"
    static var runtime: URL { root.appendingPathComponent("runtime/python-\(version)", isDirectory: true) }
    static var environments: URL { root.appendingPathComponent("environments", isDirectory: true) }
    /// The environment the Jupyter server and the standard kernel run in.
    static var defaultEnvironment: URL { environments.appendingPathComponent("default", isDirectory: true) }
    /// Kernels of the other environments. Only this app looks here.
    static var share: URL { root.appendingPathComponent("share/jupyter", isDirectory: true) }
    static var kernels: URL { share.appendingPathComponent("kernels", isDirectory: true) }

    static let kernelPrefix = "app-"
    static let scientific = ["numpy", "pandas", "matplotlib", "scipy", "scikit-learn"]
    /// Without these the app could not run notebooks any more.
    static let essential: Set<String> = ["pip", "notebook", "ipykernel", "ipywidgets", "jupyter-server",
                                         "jupyter-client", "jupyter-core", "jupyterlab", "nbconvert", "debugpy"]

    static func isReady(_ environment: URL) -> Bool {
        FileManager.default.fileExists(atPath: environment.appendingPathComponent(".ready").path)
    }

    // The builds come from python-build-standalone, the ones uv installs. The
    // checksums are the published ones of this release.
    private static let release = "20261215"
    private static let build = "3.13.18"
    #if arch(arm64)
    private static let platform = "aarch64-apple-darwin"
    private static let checksum = "d48c41b0e03bb060c3a87e18b00e4b1947671fb0286fa6c9066e1637f40c82c8"
    #else
    private static let platform = "x86_64-apple-darwin"
    private static let checksum = "f42a1c210e73a27dcbecb5bafc0ef6733b5d9f2606c73fc714ecef3e3428cfc0"
    #endif

    /// The variables for everything that runs in the app's own Python: a
    /// search path without conda, and nothing that points Python elsewhere.
    static func processEnvironment(for environment: URL = defaultEnvironment) -> [String: String] {
        var result = ProcessInfo.processInfo.environment.filter { key, _ in
            !["PYTHON", "CONDA", "_CONDA", "_CE_", "PIP_", "VIRTUAL_ENV", "DYLD_", "__XPC", "JUPYTER"]
                .contains { key.hasPrefix($0) }
        }
        result["PATH"] = [environment.appendingPathComponent("bin").path, "/Library/TeX/texbin", "/opt/homebrew/bin",
                          "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"].joined(separator: ":")
        result["VIRTUAL_ENV"] = environment.path
        result["PYTHONUNBUFFERED"] = "1"
        result["PIP_DISABLE_PIP_VERSION_CHECK"] = "1"
        result["PIP_NO_INPUT"] = "1"
        result["JUPYTER_PATH"] = share.path
        result["JUPYTER_PREFER_ENV_PATH"] = "1"
        result["TERM"] = "dumb"
        if result["LANG"] == nil { result["LANG"] = "en_US.UTF-8" }
        return result
    }

    /// Gets Python when it is not there yet, makes an environment and installs
    /// the packages. The packages are the arguments of the script.
    static func createScript(environment: URL) -> String {
        """
        ROOT='\(root.path)'
        RUNTIME='\(runtime.path)'
        ENVIRONMENT='\(environment.path)'
        URL='https://github.com/astral-sh/python-build-standalone/releases/download/\(release)/cpython-\(build)%2B\(release)-\(platform)-install_only_stripped.tar.gz'
        SHA='\(checksum)'
        \(createSteps)
        """
    }

    static let createSteps = #"""
    if ! "$RUNTIME/bin/python3" -c 'import ssl, venv' >/dev/null 2>&1; then
      echo "Downloading Python…"
      PART="$ROOT/download"
      rm -rf "$PART" "$RUNTIME"
      mkdir -p "$PART" "$(dirname "$RUNTIME")" || exit 9
      curl -fsSL --retry 2 -o "$PART/python.tar.gz" "$URL" || exit 10
      echo "$SHA  $PART/python.tar.gz" | shasum -a 256 -c - >/dev/null || exit 11
      tar -xzf "$PART/python.tar.gz" -C "$PART" || exit 12
      mv "$PART/python" "$RUNTIME" || exit 12
      rm -rf "$PART"
    fi
    "$RUNTIME/bin/python3" --version
    echo "Creating the environment…"
    mkdir -p "$(dirname "$ENVIRONMENT")" || exit 9
    "$RUNTIME/bin/python3" -m venv --clear "$ENVIRONMENT" || exit 13
    "$ENVIRONMENT/bin/python" -m pip install --upgrade pip || exit 14
    echo "pip install $*"
    "$ENVIRONMENT/bin/python" -m pip install --progress-bar raw "$@" || exit 15
    touch "$ENVIRONMENT/.ready"
    """#

    static func explain(_ code: Int32) -> String {
        switch code {
        case 9: return "The folder ~/Library/JupyterNotebook could not be written."
        case 10: return "Python could not be downloaded. Check the internet connection and try again."
        case 11: return "The downloaded Python was damaged. Try again."
        case 14: return "pip could not be reached. Check the internet connection and try again."
        case 15: return "pip could not install these libraries. Often a name is misspelled, or a library has no version for this Python."
        case 16...: return "The installation was stopped."
        default: return "The installation stopped (step \(code))."
        }
    }
}

/// Runs a program to its end and collects what it prints.
final class CommandRun {
    private let process = Process()

    func cancel() {
        guard process.isRunning else { return }
        // The shell alone would leave curl or pip running.
        let children = Process()
        children.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        children.arguments = ["-TERM", "-P", "\(process.processIdentifier)"]
        try? children.run()
        children.waitUntilExit()
        if process.isRunning { process.terminate() }
    }

    func run(_ executable: String, _ arguments: [String], environment: [String: String], mergeErrors: Bool = true,
             output: (@MainActor (String) -> Void)? = nil) async -> (code: Int32, text: String) {
        let process = self.process
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = mergeErrors ? pipe : FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: (-1, error.localizedDescription))
                    return
                }
                // Read until the program closes its output, so no line is lost.
                var all = Data()
                while true {
                    let data = pipe.fileHandleForReading.availableData
                    if data.isEmpty { break }
                    all.append(data)
                    if let output {
                        let text = String(decoding: data, as: UTF8.self)
                        Task { @MainActor in output(text) }
                    }
                }
                process.waitUntilExit()
                continuation.resume(returning: (process.terminationStatus, String(decoding: all, as: UTF8.self)))
            }
        }
    }
}

struct PythonEnvironment: Identifiable, Hashable {
    var kernelName: String
    var displayName: String
    var folder: URL
    var id: String { kernelName }
    var isDefault: Bool { folder == AppPython.defaultEnvironment }
    var python: String { folder.appendingPathComponent("bin/python").path }
}

struct InstalledPackage: Identifiable, Hashable {
    var name: String
    var version: String
    var id: String { name }
    var isEssential: Bool { AppPython.essential.contains(name.lowercased().replacingOccurrences(of: "_", with: "-")) }
}

/// The environments of the app and the libraries in them.
@MainActor
final class PythonManager: ObservableObject {
    static let shared = PythonManager()

    @Published private(set) var environments: [PythonEnvironment] = []
    /// What is being done right now, for example "Installing tensorflow…".
    @Published private(set) var activity: String?
    /// The step pip is at, in plain words.
    @Published private(set) var step = ""
    /// Everything pip printed; shown only on request after a failure.
    private(set) var log = ""
    /// The part of the current download that is here, or nil when unknown.
    @Published private(set) var fraction: Double?
    private var unfinishedLine = ""
    @Published var error: String?
    /// Goes up when libraries were added or removed.
    @Published private(set) var revision = 0

    private var current: CommandRun?
    private var cancelled = false

    var isWorking: Bool { activity != nil }

    init() { reload() }

    func reload() {
        var found: [PythonEnvironment] = []
        if AppPython.isReady(AppPython.defaultEnvironment) {
            found.append(PythonEnvironment(kernelName: "python3", displayName: "Standard", folder: AppPython.defaultEnvironment))
        }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: AppPython.kernels.path)) ?? []
        for name in names.sorted() where name.hasPrefix(AppPython.kernelPrefix) {
            let folder = AppPython.environments.appendingPathComponent(String(name.dropFirst(AppPython.kernelPrefix.count)), isDirectory: true)
            guard AppPython.isReady(folder),
                  let data = try? Data(contentsOf: AppPython.kernels.appendingPathComponent("\(name)/kernel.json")),
                  let spec = try? JSONParser.parse(data) else { continue }
            found.append(PythonEnvironment(kernelName: name, displayName: spec["display_name"]?.stringValue ?? name, folder: folder))
        }
        environments = found
    }

    func environment(forKernel name: String?) -> PythonEnvironment? {
        if name == "python3", !AppSettings.shared.useOwnPython { return nil }
        return environments.first { $0.kernelName == name }
    }

    func cancel() {
        cancelled = true
        current?.cancel()
    }

    func clearMessages() {
        guard !isWorking else { return }
        log = ""
        error = nil
    }

    // MARK: Work

    /// Runs one job at a time and shows its output.
    private func perform(_ title: String, _ executable: String, _ arguments: [String],
                         environment: [String: String]) async -> Int32 {
        activity = title
        error = nil
        log = ""
        step = "Starting…"
        fraction = nil
        unfinishedLine = ""
        cancelled = false
        let run = CommandRun()
        current = run
        let result = await run.run(executable, arguments, environment: environment) { [weak self] text in
            guard let self else { return }
            var lines = (self.unfinishedLine + ANSIParser.strip(text)).components(separatedBy: "\n")
            self.unfinishedLine = lines.removeLast()
            for line in lines {
                if line.hasPrefix("Progress ") {
                    self.fraction = PythonPackages.fraction(of: line)
                    continue
                }
                self.log += line + "\n"
                if let step = PythonPackages.status(of: line) {
                    self.step = step
                    self.fraction = nil
                }
            }
            if self.log.count > 60_000 { self.log = String(self.log.suffix(40_000)) }
        }
        current = nil
        activity = nil
        revision += 1
        return result.code
    }

    /// Makes the environment everything starts from: Python, Jupyter and the kernel.
    func setUpDefault(libraries: [String]) async -> Bool {
        guard !isWorking else { return false }
        let folder = AppPython.defaultEnvironment
        let packages = ["notebook", "ipykernel", "ipywidgets"] + libraries
        let code = await perform("Setting up Python…", "/bin/sh",
                                 ["-c", AppPython.createScript(environment: folder), "setup"] + packages,
                                 environment: AppPython.processEnvironment(for: folder))
        if code != 0 { error = cancelled ? "The installation was stopped." : AppPython.explain(code) }
        reload()
        return code == 0
    }

    /// Makes a new environment with a kernel of its own.
    func create(name: String, libraries: [String]) async -> PythonEnvironment? {
        guard !isWorking else { return nil }
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = PythonPackages.slug(title)
        var slug = base == "default" ? "default-2" : base
        var counter = 2
        while FileManager.default.fileExists(atPath: AppPython.environments.appendingPathComponent(slug).path) {
            slug = "\(base)-\(counter)"
            counter += 1
        }
        let folder = AppPython.environments.appendingPathComponent(slug, isDirectory: true)
        let kernel = AppPython.kernelPrefix + slug
        let code = await perform("Creating “\(title)”…", "/bin/sh",
                                 ["-c", AppPython.createScript(environment: folder), "create", "ipykernel", "ipywidgets"] + libraries,
                                 environment: AppPython.processEnvironment(for: folder))
        guard code == 0 else {
            try? FileManager.default.removeItem(at: folder)
            error = cancelled ? "The installation was stopped." : AppPython.explain(code)
            return nil
        }
        let environment = PythonEnvironment(kernelName: kernel, displayName: title, folder: folder)
        let spec: JSONValue = .object([
            "argv": .array([.string(environment.python), .string("-m"), .string("ipykernel_launcher"),
                            .string("-f"), .string("{connection_file}")]),
            "display_name": .string(title),
            "language": .string("python"),
            "metadata": .object(["debugger": .bool(true)]),
            "env": .object([
                "PATH": .string(folder.appendingPathComponent("bin").path + ":${PATH}"),
                "VIRTUAL_ENV": .string(folder.path),
            ]),
        ])
        do {
            let place = AppPython.kernels.appendingPathComponent(kernel, isDirectory: true)
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            try Data(JSONWriter.jupyterString(spec).utf8).write(to: place.appendingPathComponent("kernel.json"))
        } catch {
            try? FileManager.default.removeItem(at: folder)
            self.error = "The kernel could not be registered: \(error.localizedDescription)"
            return nil
        }
        reload()
        await JupyterServer.shared.loadKernelSpecs()
        return environment
    }

    func delete(_ environment: PythonEnvironment) async {
        guard !environment.isDefault, !isWorking else { return }
        try? FileManager.default.removeItem(at: AppPython.kernels.appendingPathComponent(environment.kernelName))
        try? FileManager.default.removeItem(at: environment.folder)
        reload()
        await JupyterServer.shared.loadKernelSpecs()
        for document in NotebookDocument.open.allObjects where document.kernel?.kernelName == environment.kernelName {
            await document.startKernel(named: JupyterServer.shared.defaultKernel)
        }
    }

    /// `python -m pip install …` with exactly the Python that is given.
    func install(_ packages: [String], python: String, upgrade: Bool = false) async -> Bool {
        guard !isWorking, !packages.isEmpty else { return false }
        // Only the app's own pip is known to be new enough to report progress.
        let progress = python.hasPrefix(AppPython.root.path) ? ["--progress-bar", "raw"] : []
        let code = await perform("Installing \(packages.joined(separator: ", "))…", python,
                                 ["-m", "pip", "install"] + progress + (upgrade ? ["--upgrade"] : []) + packages,
                                 environment: processEnvironment(python: python))
        if code != 0 { error = cancelled ? "The installation was stopped." : AppPython.explain(15) }
        return code == 0
    }

    func uninstall(_ package: String, python: String) async {
        guard !isWorking else { return }
        let code = await perform("Removing \(package)…", python, ["-m", "pip", "uninstall", "-y", package],
                                 environment: processEnvironment(python: python))
        if code != 0 { error = "\(package) could not be removed." }
    }

    func packages(python: String) async -> [InstalledPackage] {
        let result = await CommandRun().run(python, ["-m", "pip", "list", "--format=json"],
                                            environment: processEnvironment(python: python), mergeErrors: false)
        guard result.code == 0, let list = try? JSONParser.parse(result.text) else { return [] }
        return (list.arrayValue ?? []).compactMap { item in
            guard let name = item["name"]?.stringValue else { return nil }
            return InstalledPackage(name: name, version: item["version"]?.stringValue ?? "")
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func processEnvironment(python: String) -> [String: String] {
        AppPython.processEnvironment(for: URL(fileURLWithPath: python).deletingLastPathComponent().deletingLastPathComponent())
    }
}

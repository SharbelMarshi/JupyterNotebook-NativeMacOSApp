import Foundation
import Combine

/// One running kernel and the connection to it.
@MainActor
final class KernelSession: ObservableObject {
    enum Status: String {
        case starting, idle, busy, restarting, dead, disconnected
    }

    @Published private(set) var status: Status = .starting
    @Published private(set) var kernelName: String
    @Published private(set) var displayName: String
    @Published private(set) var language = "python"

    let server = JupyterServer.shared
    let clientSession = UUID().uuidString.lowercased()
    private(set) var sessionID = ""
    private(set) var kernelID = ""
    private var socket: URLSessionWebSocketTask?
    private var replyHandlers: [String: (JupyterMessage) -> Void] = [:]
    private var closed = false
    /// Set while a restart which the user asked for is under way.
    private var restartRequested = false
    private var probe: Task<Void, Never>?

    /// Called for every message on the iopub channel.
    var onIOPub: ((JupyterMessage) -> Void)?
    /// Called when the kernel asks for a line of input.
    var onInputRequest: ((JupyterMessage) -> Void)?
    /// Called for replies nobody is waiting for, such as a late execute reply.
    var onReply: ((JupyterMessage) -> Void)?
    /// Called when the kernel stopped on its own, for example because a
    /// library crashed Python. `restarted` is false when Jupyter gave up on
    /// starting a new one.
    var onKernelLost: ((_ restarted: Bool) -> Void)?

    init(kernelName: String) {
        self.kernelName = kernelName
        self.displayName = kernelName
    }

    /// Start a kernel for a notebook, or attach to the one already running for it.
    func start(notebook url: URL) async throws {
        try await server.ensureRunning()
        let body: JSONValue = .object([
            "path": .string(String(url.path.dropFirst())),
            "name": .string(url.lastPathComponent),
            "type": .string("notebook"),
            "kernel": .object(["name": .string(kernelName)]),
        ])
        let result = try await server.request("POST", "/api/sessions", body: body)
        sessionID = result["id"]?.stringValue ?? ""
        kernelID = result["kernel"]?["id"]?.stringValue ?? ""
        kernelName = result["kernel"]?["name"]?.stringValue ?? kernelName
        guard !kernelID.isEmpty else { throw ServerError(message: "The kernel could not be started.") }
        if let spec = server.kernelSpecs.first(where: { $0.name == kernelName }) {
            displayName = spec.displayName
            if !spec.language.isEmpty { language = spec.language }
        }
        connect()
        send(JupyterMessage.kernelInfo(session: clientSession)) { [weak self] reply in
            if let name = reply.content["language_info"]?["name"]?.stringValue { self?.language = name }
        }
    }

    private func connect() {
        socket?.cancel(with: .goingAway, reason: nil)
        var components = URLComponents()
        components.scheme = "ws"
        components.host = "127.0.0.1"
        components.port = server.port
        components.path = "/api/kernels/\(kernelID)/channels"
        components.queryItems = [URLQueryItem(name: "session_id", value: clientSession)]
        var request = URLRequest(url: components.url!)
        request.setValue("token \(server.token)", forHTTPHeaderField: "Authorization")
        let task = URLSession.shared.webSocketTask(with: request)
        task.maximumMessageSize = 512 * 1024 * 1024
        socket = task
        task.resume()
        receive(on: task)
    }

    private func receive(on task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            Task { @MainActor in
                guard let self, self.socket === task else { return }
                switch result {
                case .success(let message):
                    if case .string(let text) = message, let parsed = JupyterMessage.parse(text) {
                        self.handle(parsed)
                    }
                    self.receive(on: task)
                case .failure:
                    guard !self.closed else { return }
                    self.status = .disconnected
                    // The connection drops while a kernel restarts; try again.
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    if !self.closed, self.socket === task { self.connect() }
                }
            }
        }
    }

    private func handle(_ message: JupyterMessage) {
        switch message.channel {
        case "iopub":
            if message.type == "status", let state = message.content["execution_state"]?.stringValue {
                switch state {
                case "idle":
                    status = .idle
                    restartRequested = false
                case "busy":
                    status = .busy
                    restartRequested = false
                case "starting":
                    status = .starting
                case "restarting":
                    // Jupyter says this when the kernel process is gone and it
                    // starts a new one. Whatever was running is lost.
                    status = .restarting
                    if !restartRequested {
                        replyHandlers.removeAll()
                        onKernelLost?(true)
                        awaitNewKernel()
                    }
                case "dead":
                    status = .dead
                    probe?.cancel()
                    replyHandlers.removeAll()
                    onKernelLost?(false)
                default: break
                }
            }
            onIOPub?(message)
        case "stdin":
            if message.type == "input_request" { onInputRequest?(message) }
        default:
            if let handler = replyHandlers.removeValue(forKey: message.parentID) {
                handler(message)
            } else {
                onReply?(message)
            }
        }
    }

    /// A kernel which Jupyter started again says nothing until it is asked, so
    /// ask it for its details until it answers; the answer sets the status.
    private func awaitNewKernel() {
        probe?.cancel()
        probe = Task { [weak self] in
            for _ in 0..<15 {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self, !Task.isCancelled, !self.closed else { return }
                guard self.status == .restarting || self.status == .starting else { return }
                self.send(JupyterMessage.kernelInfo(session: self.clientSession))
            }
        }
    }

    /// Send a message; `reply` is called with the answer on the same channel.
    @discardableResult
    func send(_ message: JupyterMessage, reply: ((JupyterMessage) -> Void)? = nil) -> String {
        if let reply { replyHandlers[message.id] = reply }
        socket?.send(.string(message.json())) { _ in }
        return message.id
    }

    /// Send a message and wait for its reply.
    func ask(_ message: JupyterMessage, timeout: TimeInterval = 10) async -> JupyterMessage? {
        final class Once { var done = false }
        let once = Once()
        let id = message.id
        return await withCheckedContinuation { (continuation: CheckedContinuation<JupyterMessage?, Never>) in
            self.send(message) { reply in
                guard !once.done else { return }
                once.done = true
                continuation.resume(returning: reply)
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                guard !once.done else { return }
                once.done = true
                self?.replyHandlers[id] = nil
                continuation.resume(returning: nil)
            }
        }
    }

    func sendInputReply(_ value: String, to request: JupyterMessage) {
        var reply = JupyterMessage.inputReply(value, session: clientSession)
        reply.parentHeader = request.header
        send(reply)
    }

    func interrupt() async {
        _ = try? await server.request("POST", "/api/kernels/\(kernelID)/interrupt")
    }

    func restart() async {
        status = .restarting
        restartRequested = true
        probe?.cancel()
        replyHandlers.removeAll()
        _ = try? await server.request("POST", "/api/kernels/\(kernelID)/restart")
        connect()
        send(JupyterMessage.kernelInfo(session: clientSession))
    }

    /// Stop the kernel and forget the session.
    func shutdown() async {
        closed = true
        probe?.cancel()
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        if !sessionID.isEmpty { _ = try? await server.request("DELETE", "/api/sessions/\(sessionID)") }
        status = .dead
    }

    /// Close the connection but leave the kernel running.
    func disconnect() {
        closed = true
        probe?.cancel()
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
    }
}

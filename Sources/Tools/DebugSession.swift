import SwiftUI

/// The debugger of a notebook. It speaks the debug adapter protocol with the
/// kernel (ipykernel with debugpy), the same way JupyterLab does.
@MainActor
final class DebugSession: ObservableObject {
    struct Frame: Identifiable, Equatable {
        var id: Int
        var name: String
        var line: Int
        var path: String
    }

    struct Variable: Identifiable, Equatable {
        var id: String { name }
        var name: String
        var value: String
        var type: String
    }

    @Published private(set) var isActive = false
    @Published private(set) var isStopped = false
    @Published private(set) var frames: [Frame] = []
    @Published private(set) var variables: [Variable] = []
    @Published private(set) var status = "Off"
    /// The kernel has no debugger (it needs ipykernel 6 or later with debugpy).
    @Published private(set) var unavailable = false

    private weak var document: NotebookDocument?
    private var seq = 0
    private var threadID = 1
    private var sourcePaths: [String: String] = [:]

    init(document: NotebookDocument) {
        self.document = document
    }

    private func request(_ command: String, _ arguments: [String: JSONValue] = [:]) async -> [String: JSONValue]? {
        guard let kernel = document?.kernel else { return nil }
        seq += 1
        let message = JupyterMessage.debug(command: command, arguments: arguments, seq: seq, session: kernel.clientSession)
        return await kernel.ask(message, timeout: 8)?.content
    }

    func toggle() {
        Task {
            if isActive { await disable() } else { await enable() }
        }
    }

    func enable() async {
        guard let document else { return }
        if document.kernel == nil { await document.startKernel() }
        guard let info = await request("debugInfo") else {
            status = "Not available"
            unavailable = true
            return
        }
        if info["body"]?["isStarted"]?.boolValue != true {
            _ = await request("initialize", [
                "clientID": .string("jupyter-native"), "clientName": .string("Jupyter Notebook"),
                "adapterID": .string(""), "pathFormat": .string("path"), "linesStartAt1": .bool(true),
                "columnsStartAt1": .bool(true), "supportsVariableType": .bool(true),
                "supportsVariablePaging": .bool(true), "supportsRunInTerminalRequest": .bool(true),
                "locale": .string("en-us"),
            ])
            _ = await request("attach")
        }
        isActive = true
        status = "Ready"
        await refreshVariables()
    }

    func disable() async {
        _ = await request("disconnect", ["restart": .bool(false), "terminateDebuggee": .bool(false)])
        reset()
    }

    /// Forget everything after the kernel restarted.
    func reset() {
        isActive = false
        isStopped = false
        unavailable = false
        frames = []
        variables = []
        sourcePaths = [:]
        status = "Off"
        for cell in document?.cells ?? [] { cell.debugLine = nil }
    }

    /// Tell the kernel about the code and the breakpoints of a cell before it runs.
    func prepare(_ cell: CellModel) async {
        guard isActive else { return }
        guard let dumped = await request("dumpCell", ["code": .string(cell.source)]),
              let path = dumped["body"]?["sourcePath"]?.stringValue else { return }
        sourcePaths[path] = cell.id
        let breakpoints: [JSONValue] = cell.breakpoints.sorted().map { .object(["line": .int($0)]) }
        _ = await request("setBreakpoints", [
            "source": .object(["path": .string(path)]),
            "breakpoints": .array(breakpoints),
            "sourceModified": .bool(false),
        ])
        _ = await request("configurationDone")
    }

    /// A cell finished while the debugger was on: nothing is running any more.
    func executionFinished() {
        guard isActive, !isStopped else { return }
        frames = []
        for cell in document?.cells ?? [] { cell.debugLine = nil }
        status = "Ready"
        Task { await refreshVariables() }
    }

    func handleEvent(_ content: [String: JSONValue]) {
        switch content["event"]?.stringValue {
        case "stopped":
            threadID = content["body"]?["threadId"]?.intValue ?? threadID
            isStopped = true
            Task { await refreshStopped() }
        case "continued":
            isStopped = false
            frames = []
            for cell in document?.cells ?? [] { cell.debugLine = nil }
            status = "Running…"
        default:
            break
        }
    }

    private func refreshStopped() async {
        guard let trace = await request("stackTrace", ["threadId": .int(threadID)]) else { return }
        frames = (trace["body"]?["stackFrames"]?.arrayValue ?? []).map { frame in
            Frame(id: frame["id"]?.intValue ?? 0, name: frame["name"]?.stringValue ?? "",
                  line: frame["line"]?.intValue ?? 0, path: frame["source"]?["path"]?.stringValue ?? "")
        }
        for cell in document?.cells ?? [] { cell.debugLine = nil }
        if let top = frames.first(where: { sourcePaths[$0.path] != nil }), let id = sourcePaths[top.path],
           let cell = document?.cell(id) {
            cell.debugLine = top.line
            document?.scrollTarget = id
            status = "Paused at line \(top.line)"
        } else {
            status = "Paused"
        }
        guard let top = frames.first, let scopes = await request("scopes", ["frameId": .int(top.id)]),
              let reference = scopes["body"]?["scopes"]?.arrayValue?.first?["variablesReference"]?.intValue,
              let result = await request("variables", ["variablesReference": .int(reference)]) else { return }
        variables = parse(result["body"]?["variables"]?.arrayValue ?? [])
    }

    /// The variables of the kernel while nothing is paused.
    func refreshVariables() async {
        guard isActive, !isStopped, let result = await request("inspectVariables") else { return }
        variables = parse(result["body"]?["variables"]?.arrayValue ?? [])
    }

    private func parse(_ items: [JSONValue]) -> [Variable] {
        items.compactMap { item in
            guard let name = item["name"]?.stringValue, !name.hasPrefix("_"),
                  name != "special variables", name != "function variables", name != "class variables" else { return nil }
            let type = item["type"]?.stringValue ?? ""
            if type == "module" || type == "function" || type == "type" || type == "builtin_function_or_method" { return nil }
            return Variable(name: name, value: item["value"]?.stringValue ?? "", type: type)
        }
    }

    func resume(_ command: String) {
        guard isStopped else { return }
        Task { _ = await request(command, ["threadId": .int(threadID)]) }
    }
}

struct DebuggerPanel: View {
    @ObservedObject var session: DebugSession
    @ObservedObject var document: NotebookDocument

    private var statusColor: Color {
        if session.isStopped { return .orange }
        if session.unavailable { return .red }
        return session.isActive ? .green : Color.secondary.opacity(0.6)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            controls
            Divider().opacity(0.6)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !session.frames.isEmpty {
                        section("Call Stack") { frames }
                    }
                    section("Variables", refresh: true) { variables }
                }
                .padding(12)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "ladybug.fill").foregroundStyle(session.isActive ? Color.accentColor : .secondary)
                Text("Debugger").font(.headline).lineLimit(1).fixedSize()
                Spacer(minLength: 8)
                Toggle("Debugger", isOn: Binding(get: { session.isActive }, set: { _ in session.toggle() }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            HStack(spacing: 6) {
                Circle().fill(statusColor).frame(width: 7, height: 7)
                Text(session.status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    private var controls: some View {
        HStack(spacing: 6) {
            control("play.fill", "Continue") { session.resume("continue") }
            control("arrow.turn.down.right", "Step over") { session.resume("next") }
            control("arrow.down.to.line", "Step in") { session.resume("stepIn") }
            control("arrow.up.to.line", "Step out") { session.resume("stepOut") }
            control("stop.fill", "Stop", tint: .red) { document.interruptKernel() }
        }
        .disabled(!session.isStopped)
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
    }

    private func control(_ image: String, _ help: String, tint: Color = .primary, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: image)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(session.isStopped ? tint : Color.secondary.opacity(0.5))
                .frame(maxWidth: .infinity)
                .frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.07)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    private func section<Content: View>(_ title: String, refresh: Bool = false,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title.uppercased()).font(.system(size: 10.5, weight: .semibold)).kerning(0.6)
                    .foregroundStyle(.secondary)
                Spacer()
                if refresh {
                    Button { Task { await session.refreshVariables() } } label: {
                        Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.borderless)
                    .disabled(!session.isActive || session.isStopped)
                    .help("Refresh the variables")
                    .accessibilityLabel("Refresh")
                }
            }
            content()
        }
    }

    private var frames: some View {
        VStack(spacing: 4) {
            ForEach(Array(session.frames.enumerated()), id: \.element.id) { index, frame in
                HStack(spacing: 8) {
                    Image(systemName: index == 0 ? "arrowtriangle.right.fill" : "circle.fill")
                        .font(.system(size: index == 0 ? 8 : 4))
                        .foregroundStyle(index == 0 ? Color.orange : Color.secondary)
                        .frame(width: 10)
                    Text(frame.name).font(.system(size: 12, design: .monospaced)).lineLimit(1)
                    Spacer(minLength: 6)
                    Text("line \(frame.line)").font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(index == 0 ? 0.08 : 0.04)))
            }
        }
    }

    @ViewBuilder
    private var variables: some View {
        if session.variables.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: session.isActive ? "tray" : "ladybug").font(.title2).foregroundStyle(.tertiary)
                Text(emptyText).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 22)
            .padding(.horizontal, 8)
        } else {
            VStack(spacing: 4) {
                ForEach(session.variables) { variable in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(variable.name).font(.system(size: 12, weight: .medium, design: .monospaced)).lineLimit(1)
                            Spacer(minLength: 6)
                            if !variable.type.isEmpty {
                                Text(variable.type).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                            }
                        }
                        Text(variable.value).font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
                }
            }
        }
    }

    private var emptyText: String {
        if session.unavailable { return "This kernel has no debugger. It needs ipykernel 6 or later with debugpy." }
        if !session.isActive { return "Turn the debugger on to stop at breakpoints and see variables." }
        return "No variables yet. Click beside a line number, or press ⌘\\, to set a breakpoint, then run the cell."
    }
}

/// A rounded panel beside the notebook. Its inner edge can be dragged to resize it.
struct SidePanel<Content: View>: View {
    enum Side {
        case leading, trailing
    }

    let side: Side
    @Binding var width: Double
    let range: ClosedRange<Double>
    let content: Content
    @State private var dragStart: Double?

    init(side: Side, width: Binding<Double>, range: ClosedRange<Double>, @ViewBuilder content: () -> Content) {
        self.side = side
        self._width = width
        self.range = range
        self.content = content()
    }

    var body: some View {
        let clamped = min(max(width, range.lowerBound), range.upperBound)
        content
            .frame(width: clamped)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Color(nsColor: Palette.panelBackground))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
            .overlay(alignment: side == .leading ? .trailing : .leading) { handle }
            .padding(.vertical, 10)
            .padding(side == .leading ? .leading : .trailing, 10)
            .padding(side == .leading ? .trailing : .leading, 4)
    }

    private var handle: some View {
        Color.clear
            .frame(width: 10)
            .contentShape(Rectangle())
            .offset(x: side == .leading ? 5 : -5)
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    let start = dragStart ?? min(max(width, range.lowerBound), range.upperBound)
                    dragStart = start
                    let moved = side == .leading ? value.translation.width : -value.translation.width
                    width = min(max(start + Double(moved), range.lowerBound), range.upperBound)
                }
                .onEnded { _ in dragStart = nil })
    }
}

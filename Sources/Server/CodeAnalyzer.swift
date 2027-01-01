import Foundation

/// Completions from reading the code, with jedi in a Python of its own. It needs
/// no cell to have run and answers while the kernel is busy.
@MainActor
final class CodeAnalyzer {
    static let shared = CodeAnalyzer()

    struct Answer {
        var names: [String]
        /// How many characters of the name are typed already.
        var length: Int
    }

    private var process: Process?
    private var input: FileHandle?
    private var python = ""
    private var unusable: Set<String> = []
    private var waiting: (id: Int, reply: (Answer) -> Void)?
    private var waitingSignature: (id: Int, reply: (SignatureHint?) -> Void)?
    private var lastID = 0
    private var buffer = Data()

    func complete(python: String, before: [String], code: String, line: Int, column: Int, path: String,
                  reply: @escaping (Answer) -> Void) {
        guard !unusable.contains(python), start(python) else { return }
        lastID += 1
        // Only the latest question matters; the helper skips older ones too.
        waiting = (id: lastID, reply: reply)
        send("complete", before: before, code: code, line: line, column: column, path: path)
    }

    /// The parameters of the function whose brackets the cursor is in.
    func signature(python: String, before: [String], code: String, line: Int, column: Int, path: String,
                   reply: @escaping (SignatureHint?) -> Void) {
        guard !unusable.contains(python), start(python) else { return }
        lastID += 1
        waitingSignature = (id: lastID, reply: reply)
        send("signature", before: before, code: code, line: line, column: column, path: path)
    }

    private func send(_ kind: String, before: [String], code: String, line: Int, column: Int, path: String) {
        let ask: JSONValue = .object([
            "id": .int(lastID), "kind": .string(kind), "before": .array(before.map { JSONValue.string($0) }), "code": .string(code),
            "line": .int(line), "column": .int(column), "path": .string(path),
        ])
        try? input?.write(contentsOf: Data((JSONWriter.compactString(ask) + "\n").utf8))
    }

    private func start(_ python: String) -> Bool {
        if self.python == python, process?.isRunning == true { return true }
        stop()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: python)
        process.arguments = ["-c", CodeAnalyzer.helper]
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.environment = AppPython.processEnvironment(
            for: URL(fileURLWithPath: python).deletingLastPathComponent().deletingLastPathComponent())
        let toHelper = Pipe()
        let fromHelper = Pipe()
        process.standardInput = toHelper
        process.standardOutput = fromHelper
        process.standardError = FileHandle.nullDevice
        fromHelper.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            Task { @MainActor in self?.receive(data, from: process) }
        }
        process.terminationHandler = { [weak self] finished in
            Task { @MainActor in
                guard let self, self.process === finished else { return }
                // A Python without jedi stops at once; do not start it again and again.
                if finished.terminationStatus != 0 { self.unusable.insert(python) }
                self.process = nil
            }
        }
        // Writing to a helper that has gone must not take the app down.
        signal(SIGPIPE, SIG_IGN)
        do { try process.run() } catch {
            unusable.insert(python)
            return false
        }
        self.process = process
        self.python = python
        input = toHelper.fileHandleForWriting
        buffer = Data()
        return true
    }

    /// The helper ends by itself when its input closes, also when the app quits.
    func stop() {
        try? input?.close()
        input = nil
        process = nil
        waiting = nil
        waitingSignature = nil
    }

    private func receive(_ data: Data, from sender: Process) {
        guard sender === process else { return }
        buffer.append(data)
        while let end = buffer.firstIndex(of: 10) {
            let line = Data(buffer[buffer.startIndex..<end])
            buffer = Data(buffer[buffer.index(after: end)...])
            guard let answer = try? JSONParser.parse(line) else { continue }
            if let current = waitingSignature, answer["id"]?.intValue == current.id {
                waitingSignature = nil
                current.reply(answer["name"]?.stringValue.map { name in
                    SignatureHint(name: name, parameters: (answer["names"]?.arrayValue ?? []).compactMap { $0.stringValue })
                })
                continue
            }
            guard let current = waiting, answer["id"]?.intValue == current.id else { continue }
            waiting = nil
            current.reply(Answer(names: (answer["names"]?.arrayValue ?? []).compactMap { $0.stringValue },
                                 length: answer["length"]?.intValue ?? 0))
        }
    }

    private static let helper = #"""
    import sys, json, os, threading, queue
    out = os.fdopen(os.dup(1), 'w', encoding='utf-8')
    os.dup2(2, 1)
    import jedi
    jedi.settings.call_signatures_validity = 10.0
    requests = queue.Queue()

    def read():
        for line in sys.stdin:
            requests.put(line)
        os._exit(0)

    threading.Thread(target=read, daemon=True).start()

    def plain(cell):
        if cell.lstrip().startswith('%%'):
            return ''
        return '\n'.join('pass' if l[:1] in '%!' and l else l for l in cell.split('\n'))

    pending = {}
    while True:
        # The latest question of each kind; older ones are out of date.
        while not pending or not requests.empty():
            try:
                ask = json.loads(requests.get())
                pending[ask['kind']] = ask
            except ValueError:
                pass
        ask = pending.pop('signature', None) or pending.pop('complete')
        try:
            before = '\n'.join(plain(c) for c in ask['before'])
            code = before + '\n' + ask['code']
            offset = before.count('\n') + 1
            script = jedi.Script(code, path=ask['path'])
            if ask['kind'] == 'signature':
                found = script.get_signatures(offset + ask['line'], ask['column'])
                answer = {'id': ask['id']}
                if found:
                    answer['name'] = found[0].name
                    answer['names'] = [p.to_string() for p in found[0].params]
                out.write(json.dumps(answer) + '\n')
                out.flush()
                continue
            found = script.complete(offset + ask['line'], ask['column'])
            names, length = [], 0
            for c in found[:2000]:
                length = c.get_completion_prefix_length()
                names.append(c.name_with_symbols)
            answer = {'id': ask['id'], 'names': names, 'length': length}
        except Exception as problem:
            answer = {'id': ask['id'], 'names': [], 'length': 0, 'error': repr(problem)[:200]}
        out.write(json.dumps(answer) + '\n')
        out.flush()
    """#
}

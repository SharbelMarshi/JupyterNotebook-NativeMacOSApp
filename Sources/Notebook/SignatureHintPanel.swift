import AppKit

/// One small line above the cursor with the arguments of the function that is
/// being called. It never takes the keyboard or the mouse.
@MainActor
final class SignatureHintPanel {
    private weak var view: CellTextView?
    private var panel: NSPanel?
    private let label = NSTextField(labelWithString: "")
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []

    /// The call the hint belongs to, and what is known about it.
    private var key = ""
    private var known: SignatureHint?
    private var token = 0
    /// The call the user closed the hint for.
    private var dismissed = ""

    init(view: CellTextView) { self.view = view }

    var isVisible: Bool { panel?.isVisible ?? false }

    /// Look at the cursor again, a moment after the last key.
    func update() {
        timer?.invalidate()
        guard AppSettings.shared.functionHints, let view, let call = currentCall(view) else { hide(); return }
        if call.key == key, known != nil {
            show(written: call.written)
            return
        }
        if call.key != key { hide() }
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.ask() }
        }
    }

    func dismiss() {
        dismissed = key
        hide()
    }

    func hide() {
        timer?.invalidate()
        guard let panel, panel.isVisible else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    private func currentCall(_ view: CellTextView) -> (key: String, name: String, nameEnd: Int, written: String)? {
        let selection = view.selectedRange()
        guard view.window?.firstResponder === view, selection.length == 0, !view.hasMarkedText(),
              let call = CompletionEngine.call(code: view.string, cursor: selection.location) else { return nil }
        let key = "\(call.nameEnd)|\(call.name)"
        return key == dismissed ? nil : (key, call.name, call.nameEnd, call.written)
    }

    private func ask() {
        guard let view, let document = view.document, let call = currentCall(view) else { return }
        guard call.key != key || known == nil else { return }
        key = call.key
        known = nil
        token += 1
        let current = token
        let short = call.name.split(separator: ".").last.map(String.init) ?? call.name

        if let own = CompletionEngine.ownSignature(of: call.name, code: view.string, others: view.otherCode) {
            received(own, token: current)
            return
        }
        // The running kernel knows the real function; the code analysis helps before anything has run.
        if let kernel = document.kernel, kernel.status == .idle {
            let message = JupyterMessage.inspect(code: view.string, cursor: view.scalarOffset(utf16: call.nameEnd),
                                                 session: kernel.clientSession)
            kernel.send(message) { [weak self] reply in
                guard reply.content["found"]?.boolValue == true,
                      let text = reply.content["data"]?["text/plain"]?.stringValue else { return }
                self?.received(SignatureHint(help: ANSIParser.strip(text), name: short), token: current)
            }
        }
        let index = view.cell.flatMap { document.index(of: $0.id) } ?? document.cells.count
        let before = document.cells[..<index].filter { $0.kind == .code }.map(\.source)
        let code = view.string
        let head = (code as NSString).substring(to: view.selectedRange().location).components(separatedBy: "\n")
        Task { [weak self] in
            guard let python = await document.analysisPython() else { return }
            CodeAnalyzer.shared.signature(python: python, before: before, code: code, line: head.count,
                                          column: head.last?.unicodeScalars.count ?? 0,
                                          path: document.directory.appendingPathComponent("cell.py").path) { [weak self] answer in
                guard let self, self.known == nil else { return }
                self.received(answer, token: current)
            }
        }
    }

    private func received(_ hint: SignatureHint?, token: Int) {
        guard token == self.token, let hint, !hint.parameters.isEmpty, let view, let call = currentCall(view), call.key == key else { return }
        known = hint
        show(written: call.written)
    }

    // MARK: Drawing

    private func show(written: String) {
        guard let known, let view, let window = view.window else { return }
        let line = known.line(current: known.index(written: written))
        let font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        let text = NSMutableAttributedString(string: line.text, attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor])
        text.addAttribute(.foregroundColor, value: NSColor.labelColor, range: NSRange(location: 0, length: (known.name as NSString).length))
        if let range = line.highlight {
            text.addAttributes([.font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .bold), .foregroundColor: NSColor.controlAccentColor],
                               range: NSRange(location: range.lowerBound, length: range.count))
        }
        let panel = self.panel ?? make()
        label.attributedStringValue = text
        label.sizeToFit()
        let size = NSSize(width: ceil(label.frame.width) + 18, height: ceil(label.frame.height) + 9)

        // Above the line of the cursor, starting at the name of the function.
        let start = Int(key.split(separator: "|").first ?? "") ?? 0
        let name = (key as NSString).components(separatedBy: "|").last ?? ""
        let cursor = view.firstRect(forCharacterRange: NSRange(location: view.selectedRange().location, length: 0), actualRange: nil)
        let begin = view.firstRect(forCharacterRange: NSRange(location: max(0, start - name.utf16.count), length: 0), actualRange: nil)
        let visible = window.convertToScreen(view.convert(view.visibleRect, to: nil))
        guard cursor.midY >= visible.minY - 1, cursor.midY <= visible.maxY + 1 else { hide(); return }
        var x = abs(begin.minY - cursor.minY) < 2 ? begin.minX : cursor.minX
        x = min(x, max(window.frame.maxX - size.width - 12, window.frame.minX + 8))
        panel.setFrame(NSRect(x: x - 9, y: cursor.maxY + 5, width: size.width, height: size.height), display: true)
        label.setFrameOrigin(NSPoint(x: 9, y: (size.height - label.frame.height) / 2))
        if !panel.isVisible { window.addChildWindow(panel, ordered: .above) }
        watch(window)
    }

    private func make() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.title = "Function hint"
        let back = NSVisualEffectView()
        back.material = .popover
        back.state = .active
        back.wantsLayer = true
        back.layer?.cornerRadius = 7
        back.layer?.cornerCurve = .continuous
        back.layer?.masksToBounds = true
        back.addSubview(label)
        panel.contentView = back
        self.panel = panel
        return panel
    }

    /// Scrolling or leaving the window takes the hint away.
    private func watch(_ window: NSWindow) {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.hide() }
        })
        if let clip = view?.enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            observers.append(center.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.hide() }
            })
        }
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        let panel = self.panel
        if let panel { Task { @MainActor in panel.parent?.removeChildWindow(panel); panel.orderOut(nil) } }
    }
}

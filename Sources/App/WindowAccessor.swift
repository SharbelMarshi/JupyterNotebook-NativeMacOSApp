import SwiftUI

/// Gives a SwiftUI view its window.
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    final class Probe: NSView {
        var onWindow: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindow?(window) }
        }
    }

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ view: Probe, context: Context) {
        view.onWindow = onWindow
    }
}

/// Watches the keys of one window and the moment it closes.
@MainActor
final class WindowWatcher {
    private var keyMonitor: Any?
    private var closeObserver: NSObjectProtocol?
    private(set) weak var window: NSWindow?

    nonisolated init() {}

    func attach(to window: NSWindow, onKey: @escaping (NSEvent) -> Bool, onClose: @escaping () -> Void) {
        guard self.window !== window else { return }
        detach()
        self.window = window
        window.tabbingMode = .preferred
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak window] event in
            guard let window, event.window === window, window.attachedSheet == nil else { return event }
            return onKey(event) ? nil : event
        }
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window,
                                                               queue: .main) { [weak self] _ in
            Task { @MainActor in
                onClose()
                self?.detach()
            }
        }
    }

    func detach() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        keyMonitor = nil
        closeObserver = nil
        window = nil
    }
}

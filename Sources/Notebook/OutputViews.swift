import SwiftUI
import WebKit

struct OutputAreaView: View {
    @ObservedObject var cell: CellModel
    let document: NotebookDocument
    let fontSize: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(cell.outputs.enumerated()), id: \.offset) { _, output in
                OutputView(output: output, baseURL: document.directory, fontSize: fontSize)
            }
            if let request = cell.inputRequest {
                InputRequestView(request: request) { value in document.answerInput(value, for: cell) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.notebookDocument, document)
        .environment(\.outputCell, cell)
    }
}

private struct OutputCellKey: EnvironmentKey {
    static let defaultValue: CellModel? = nil
}

extension EnvironmentValues {
    /// The cell an output belongs to.
    var outputCell: CellModel? {
        get { self[OutputCellKey.self] }
        set { self[OutputCellKey.self] = newValue }
    }
}

struct OutputView: View {
    let output: JSONValue
    let baseURL: URL?
    let fontSize: CGFloat

    var body: some View {
        switch output["output_type"]?.stringValue {
        case "stream":
            if output["name"]?.stringValue == "stderr" {
                StderrView(text: output["text"]?.joinedText ?? "", fontSize: fontSize)
            } else {
                TextOutputView(text: output["text"]?.joinedText ?? "", fontSize: fontSize)
            }
        case "error":
            let lines = (output["traceback"]?.arrayValue ?? []).compactMap { $0.stringValue }
            let fallback = "\(output["ename"]?.stringValue ?? "Error"): \(output["evalue"]?.stringValue ?? "")"
            VStack(alignment: .leading, spacing: 6) {
                ErrorCard(name: output["ename"]?.stringValue ?? "Error", message: output["evalue"]?.stringValue ?? "",
                          traceback: lines.isEmpty ? fallback : lines.joined(separator: "\n"), fontSize: fontSize)
                ErrorHelpView(name: output["ename"]?.stringValue ?? "", message: output["evalue"]?.stringValue ?? "")
            }
        case "display_data", "execute_result":
            MimeBundleView(data: output["data"]?.objectValue ?? [:], metadata: output["metadata"]?.objectValue ?? [:],
                           baseURL: baseURL, fontSize: fontSize)
        default:
            EmptyView()
        }
    }
}

/// Plain or coloured terminal text. Long output gets its own scroll area.
struct TextOutputView: View {
    let text: String
    let fontSize: CGFloat
    var isError = false
    /// Text on stderr that is no warning: progress bars, messages of libraries.
    var isQuiet = false

    private static let limit = 300_000

    var body: some View {
        let shown = text.count > TextOutputView.limit
            ? "… (the first part of this output is not shown)\n" + String(text.suffix(TextOutputView.limit)) : text
        let trimmed = shown.hasSuffix("\n") ? String(shown.dropLast()) : shown
        let lineCount = trimmed.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
        let content = Text(StyledText.ansi(trimmed, size: fontSize))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .environment(\.layoutDirection, .leftToRight)
        Group {
            if lineCount > 60 {
                ScrollView { content.padding(.trailing, 8) }.frame(maxHeight: 420)
            } else {
                content
            }
        }
        .padding(isError || isQuiet ? 10 : 0)
        .background(RoundedRectangle(cornerRadius: 8).fill(isError ? Color(nsColor: Palette.errorBackground)
                                                           : isQuiet ? Color(nsColor: Palette.panelBackground) : Color.clear))
    }
}

/// One output in the richest form the app can show.
struct MimeBundleView: View {
    let data: [String: JSONValue]
    let metadata: [String: JSONValue]
    let baseURL: URL?
    let fontSize: CGFloat

    private func text(_ mime: String) -> String? { data[mime]?.joinedText }

    private func image(_ mime: String) -> NSImage? {
        guard let encoded = text(mime),
              let bytes = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters) else { return nil }
        return NSImage(data: bytes)
    }

    private func declaredWidth(_ mime: String) -> CGFloat? {
        (metadata[mime]?["width"]?.intValue).map { CGFloat($0) }
    }

    var body: some View {
        if let model = data["application/vnd.jupyter.widget-view+json"]?["model_id"]?.stringValue {
            WidgetOutputView(modelID: model, fallback: text("text/plain"), fontSize: fontSize)
        } else if let html = text("text/html") {
            WebOutputView(html: html, baseURL: baseURL)
        } else if let markdown = text("text/markdown") {
            MarkdownView(markdown, context: MarkdownContext(fontSize: fontSize + 1, baseURL: baseURL))
        } else if let latex = text("text/latex") {
            LatexOutputView(source: latex, fontSize: fontSize + 2, baseURL: baseURL)
        } else if let svg = text("image/svg+xml") {
            if let image = NSImage(data: Data(svg.utf8)), image.size.width > 0 {
                ImageOutputView(image: image, width: declaredWidth("image/svg+xml"))
            } else {
                WebOutputView(html: svg, baseURL: baseURL)
            }
        } else if let image = image("image/png") {
            ImageOutputView(image: image, width: declaredWidth("image/png"))
        } else if let image = image("image/jpeg") {
            ImageOutputView(image: image, width: declaredWidth("image/jpeg"))
        } else if let image = image("image/gif") {
            ImageOutputView(image: image, width: declaredWidth("image/gif"))
        } else if let script = text("application/javascript") {
            WebOutputView(html: "<script>\(script)</script>", baseURL: baseURL)
        } else if let json = data["application/json"] {
            TextOutputView(text: JSONWriter.jupyterString(json), fontSize: fontSize)
        } else if let plain = text("text/plain") {
            TextOutputView(text: plain, fontSize: fontSize)
        } else {
            Text(data.keys.sorted().joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct ImageOutputView: View {
    let image: NSImage
    let width: CGFloat?

    var body: some View {
        Image(nsImage: image)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(maxWidth: width ?? image.size.width)
            .contextMenu {
                Button("Copy Image") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects([image])
                }
            }
    }
}

struct LatexOutputView: View {
    let source: String
    let fontSize: CGFloat
    let baseURL: URL?

    private var formula: String? {
        var text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        for (open, close) in [("$$", "$$"), ("\\[", "\\]"), ("$", "$"), ("\\(", "\\)")] {
            if text.hasPrefix(open), text.hasSuffix(close), text.count > open.count + close.count {
                text = String(text.dropFirst(open.count).dropLast(close.count))
                return text.contains("$") ? nil : text
            }
        }
        return text.hasPrefix("\\begin{") ? text : nil
    }

    var body: some View {
        if let formula, MathRenderer.render(formula, display: true, fontSize: fontSize) != nil {
            MathBlockView(latex: formula, size: fontSize)
        } else {
            MarkdownView(source, context: MarkdownContext(fontSize: fontSize - 1, baseURL: baseURL))
        }
    }
}

struct InputRequestView: View {
    let request: CellModel.InputRequest
    let submit: (String) -> Void
    @State private var value = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text(request.prompt).font(.system(size: 12, design: .monospaced))
            Group {
                if request.password {
                    SecureField("", text: $value)
                } else {
                    TextField("", text: $value)
                }
            }
            .textFieldStyle(.roundedBorder)
            .frame(maxWidth: 320)
            .focused($focused)
            .onSubmit { submit(value) }
        }
        .onAppear { focused = true }
    }
}

// MARK: - Web content inside an output

/// A web view which leaves vertical scrolling to the notebook around it.
final class OutputWebView: WKWebView {
    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
            super.scrollWheel(with: event)
        } else {
            nextResponder?.scrollWheel(with: event)
        }
    }
}

/// An output which is a web page by nature: an HTML table, a Plotly chart, a
/// script. Only such an output uses the web engine; the rest of the app is native.
struct WebOutputView: View {
    let html: String
    let baseURL: URL?
    @State private var height: CGFloat = 28

    var body: some View {
        WebOutputRepresentable(html: html, baseURL: baseURL, height: $height)
            .frame(height: max(height, 8))
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct WebOutputRepresentable: NSViewRepresentable {
    let html: String
    let baseURL: URL?
    @Binding var height: CGFloat

    static let style = """
    html, body { margin: 0; padding: 0; background: transparent; }
    body { font: 13px -apple-system, system-ui, sans-serif; color: #1d1d1f; overflow-y: hidden; padding: 2px 0; }
    a { color: #0a66d8; }
    @media (prefers-color-scheme: dark) { body { color: #e4e4e6; } a { color: #6cb4ff; } }
    table { border-collapse: collapse; border: none; font-size: 12px; font-variant-numeric: tabular-nums; }
    thead { border-bottom: 1px solid rgba(128, 128, 128, 0.5); }
    th, td { padding: 5px 10px; text-align: right; white-space: nowrap; max-width: 440px; overflow: hidden;
             text-overflow: ellipsis; border: none; }
    th { font-weight: 600; }
    tbody tr:nth-child(even) { background: rgba(128, 128, 128, 0.09); }
    tbody tr:hover { background: rgba(64, 128, 255, 0.14); }
    pre, code { font: 12px ui-monospace, Menlo, monospace; }
    img, svg, canvas, video { max-width: 100%; }
    """

    static let script = """
    (function () {
      var root = document.getElementById('jn-root');
      function report() {
        window.webkit.messageHandlers.size.postMessage(Math.ceil(root.getBoundingClientRect().height) + 6);
      }
      new ResizeObserver(report).observe(root);
      window.addEventListener('load', report);
      report();
    })();
    """

    func makeCoordinator() -> Coordinator { Coordinator(height: $height) }

    func makeNSView(context: Context) -> OutputWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(context.coordinator, name: "size")
        let view = OutputWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 28), configuration: configuration)
        view.setValue(false, forKey: "drawsBackground")
        view.navigationDelegate = context.coordinator
        context.coordinator.load(html, baseURL: baseURL, into: view)
        return view
    }

    func updateNSView(_ view: OutputWebView, context: Context) {
        context.coordinator.height = $height
        context.coordinator.load(html, baseURL: baseURL, into: view)
    }

    static func dismantleNSView(_ view: OutputWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "size")
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var height: Binding<CGFloat>
        private var loaded: String?

        init(height: Binding<CGFloat>) { self.height = height }

        func load(_ html: String, baseURL: URL?, into view: WKWebView) {
            guard html != loaded else { return }
            loaded = html
            let page = "<!DOCTYPE html><html><head><meta charset=\"utf-8\">"
                + "<meta name=\"color-scheme\" content=\"light dark\"><style>\(WebOutputRepresentable.style)</style></head>"
                + "<body><div id=\"jn-root\">\(html)</div><script>\(WebOutputRepresentable.script)</script></body></html>"
            view.loadHTMLString(page, baseURL: baseURL)
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let value = message.body as? NSNumber else { return }
            let newHeight = min(CGFloat(truncating: value), 4000)
            if abs(height.wrappedValue - newHeight) > 0.5 { height.wrappedValue = newHeight }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
            } else {
                decisionHandler(.allow)
            }
        }
    }
}


// MARK: - ipywidgets

private struct NotebookDocumentKey: EnvironmentKey {
    static let defaultValue: NotebookDocument? = nil
}

extension EnvironmentValues {
    /// The notebook an output belongs to (widgets need its kernel).
    var notebookDocument: NotebookDocument? {
        get { self[NotebookDocumentKey.self] }
        set { self[NotebookDocumentKey.self] = newValue }
    }
}

/// A widget of ipywidgets: a slider, a button, `interact`… Widgets are web
/// components by design, so each one lives in a small page which talks to the
/// kernel of the notebook; the page is given the same look as the app.
struct WidgetOutputView: View {
    let modelID: String
    let fallback: String?
    let fontSize: CGFloat
    @Environment(\.notebookDocument) private var document
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var server = JupyterServer.shared
    @State private var height: CGFloat = 34

    var body: some View {
        if let document, let kernel = document.kernel, !kernel.kernelID.isEmpty, server.state == .running,
           WidgetPage.template != nil {
            WidgetWebRepresentable(modelID: modelID, kernelID: kernel.kernelID, dark: scheme == .dark,
                                   document: document, height: $height)
                .frame(height: max(height, 20))
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                if let fallback { TextOutputView(text: fallback, fontSize: fontSize) }
                Label("Run the cell to show this widget.", systemImage: "slider.horizontal.3")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct WidgetWebRepresentable: NSViewRepresentable {
    let modelID: String
    let kernelID: String
    let dark: Bool
    let document: NotebookDocument
    @Binding var height: CGFloat

    func makeCoordinator() -> WidgetPage { WidgetPage(height: $height) }

    func makeNSView(context: Context) -> OutputWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(context.coordinator, name: "widget")
        let view = OutputWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 34), configuration: configuration)
        view.setValue(false, forKey: "drawsBackground")
        view.navigationDelegate = context.coordinator
        document.widgetPages.add(context.coordinator)
        context.coordinator.show(modelID: modelID, kernelID: kernelID, dark: dark, in: view)
        return view
    }

    func updateNSView(_ view: OutputWebView, context: Context) {
        context.coordinator.height = $height
        context.coordinator.show(modelID: modelID, kernelID: kernelID, dark: dark, in: view)
    }

    static func dismantleNSView(_ view: OutputWebView, coordinator: WidgetPage) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "widget")
    }
}

/// The page behind one widget output.
@MainActor
final class WidgetPage: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    /// The page with the widget code of ipywidgets, which ships inside the app.
    static let template: String? = {
        guard let page = Bundle.main.url(forResource: "widget", withExtension: "html"),
              let script = Bundle.main.url(forResource: "widgets", withExtension: "js"),
              let style = Bundle.main.url(forResource: "widgets", withExtension: "css"),
              let html = try? String(contentsOf: page, encoding: .utf8),
              let js = try? String(contentsOf: script, encoding: .utf8),
              let css = try? String(contentsOf: style, encoding: .utf8) else { return nil }
        return html.replacingOccurrences(of: "/*CSS*/", with: css)
            .replacingOccurrences(of: "/*JS*/", with: js.replacingOccurrences(of: "</script", with: "<\\/script"))
    }()

    var height: Binding<CGFloat>
    private weak var view: WKWebView?
    private var shown = ""
    private var dark = false
    private var options = "{}"
    private var started = false

    init(height: Binding<CGFloat>) { self.height = height }

    func show(modelID: String, kernelID: String, dark: Bool, in view: WKWebView) {
        self.view = view
        let key = modelID + "|" + kernelID
        if key != shown {
            shown = key
            self.dark = dark
            started = false
            let server = JupyterServer.shared
            let values: [String: Any] = [
                "baseUrl": server.baseURL.absoluteString + "/",
                "wsUrl": "ws://127.0.0.1:\(server.port)/",
                "token": server.token,
                "kernelId": kernelID,
                "modelId": modelID,
                "dark": dark,
            ]
            if let data = try? JSONSerialization.data(withJSONObject: values) {
                options = String(decoding: data, as: UTF8.self)
            }
            // The page takes the address of the Jupyter server, so that it may talk to the kernel.
            view.loadHTMLString(WidgetPage.template ?? "", baseURL: server.baseURL)
        } else if dark != self.dark {
            self.dark = dark
            view.evaluateJavaScript("window.JupyterNativeTheme && window.JupyterNativeTheme(\(dark))", completionHandler: nil)
        }
    }

    /// Hand the page what an Output widget captured.
    func setOutputs(_ json: String, of modelID: String) {
        guard started, let view, let id = try? JSONSerialization.data(withJSONObject: [modelID]) else { return }
        let argument = String(decoding: id, as: UTF8.self)
        view.evaluateJavaScript("window.JupyterNativeWidgets && window.JupyterNativeWidgets.setOutputs(\(argument)[0], \(json))",
                                completionHandler: nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        started = true
        webView.evaluateJavaScript("window.JupyterNativeStart && window.JupyterNativeStart(\(options)); null", completionHandler: nil)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], body["type"] as? String == "height",
              let value = body["height"] as? NSNumber else { return }
        let newHeight = min(max(CGFloat(truncating: value), 20), 4000)
        if abs(height.wrappedValue - newHeight) > 0.5 { height.wrappedValue = newHeight }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
        } else {
            decisionHandler(.allow)
        }
    }
}

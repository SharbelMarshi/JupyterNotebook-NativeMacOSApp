import SwiftUI
import WebKit
import UniformTypeIdentifiers

/// Exporting a notebook to other formats with nbconvert, which runs inside the
/// Jupyter server.
@MainActor
enum Exporter {
    struct Format: Identifiable {
        var id: String
        var title: String
        var fileExtension: String
    }

    static let formats = [
        Format(id: "html", title: "HTML", fileExtension: "html"),
        Format(id: "pdf-native", title: "PDF", fileExtension: "pdf"),
        Format(id: "script", title: "Python Script", fileExtension: "py"),
        Format(id: "markdown", title: "Markdown", fileExtension: "md"),
        Format(id: "latex", title: "LaTeX", fileExtension: "tex"),
        Format(id: "rst", title: "reStructuredText", fileExtension: "rst"),
        Format(id: "asciidoc", title: "AsciiDoc", fileExtension: "asciidoc"),
        Format(id: "slides", title: "Reveal.js Slides", fileExtension: "slides.html"),
    ]

    private static var printer: PDFPrinter?

    static func export(_ document: NotebookDocument, format: Format) {
        guard document.save(checkpoint: false) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = document.title + "." + format.fileExtension
        panel.directoryURL = document.directory
        guard panel.runModal() == .OK, let target = panel.url else { return }
        Task {
            do {
                let server = JupyterServer.shared
                try await server.ensureRunning()
                let source = format.id == "pdf-native" ? "html" : format.id
                let data = try await server.requestData("GET", "/nbconvert/\(source)/\(JupyterServer.apiPath(document.url))?download=false")
                if format.id == "pdf-native" {
                    let job = PDFPrinter()
                    printer = job
                    job.write(html: String(decoding: data, as: UTF8.self), baseURL: document.directory, to: target,
                              window: document.window) { error in
                        if let error { document.errorMessage = error }
                        printer = nil
                    }
                } else {
                    try data.write(to: target, options: .atomic)
                }
            } catch {
                document.errorMessage = "The export failed: \(error.localizedDescription)"
            }
        }
    }

    static func printNotebook(_ document: NotebookDocument) {
        guard document.save(checkpoint: false) else { return }
        Task {
            do {
                let server = JupyterServer.shared
                try await server.ensureRunning()
                let data = try await server.requestData("GET", "/nbconvert/html/\(JupyterServer.apiPath(document.url))?download=false")
                let job = PDFPrinter()
                printer = job
                job.write(html: String(decoding: data, as: UTF8.self), baseURL: document.directory, to: nil,
                          window: document.window) { error in
                    if let error { document.errorMessage = error }
                    printer = nil
                }
            } catch {
                document.errorMessage = "Printing failed: \(error.localizedDescription)"
            }
        }
    }
}

/// Lays an HTML page out on paper: to a PDF file, or to the print dialog.
@MainActor
final class PDFPrinter: NSObject, WKNavigationDelegate {
    private var webView: WKWebView?
    private var target: URL?
    private weak var window: NSWindow?
    private var completion: ((String?) -> Void)?

    func write(html: String, baseURL: URL, to target: URL?, window: NSWindow?, completion: @escaping (String?) -> Void) {
        self.target = target
        self.window = window
        self.completion = completion
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 1000))
        view.navigationDelegate = self
        webView = view
        view.loadHTMLString(html, baseURL: baseURL)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // Give formulas and images a moment to be drawn.
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            self?.run()
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(error.localizedDescription)
    }

    private func run() {
        guard let webView else { return }
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.topMargin = 36
        info.bottomMargin = 36
        info.leftMargin = 36
        info.rightMargin = 36
        if let target {
            info.jobDisposition = .save
            info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = target
        }
        let operation = webView.printOperation(with: info)
        operation.showsPrintPanel = target == nil
        operation.showsProgressPanel = target == nil
        operation.view?.frame = NSRect(x: 0, y: 0, width: info.paperSize.width, height: info.paperSize.height)
        if let window {
            operation.runModal(for: window, delegate: self, didRun: #selector(didRun(_:success:contextInfo:)), contextInfo: nil)
        } else {
            let ok = operation.run()
            finish(ok || target == nil ? nil : "The PDF could not be written.")
        }
    }

    @objc private func didRun(_ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        finish(success || target == nil ? nil : "The PDF could not be written.")
    }

    private func finish(_ error: String?) {
        completion?(error)
        completion = nil
        webView = nil
    }
}

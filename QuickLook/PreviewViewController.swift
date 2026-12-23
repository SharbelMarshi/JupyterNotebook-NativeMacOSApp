import Cocoa
import Quartz
import SwiftUI

/// The Quick Look preview of a notebook: press Space on an .ipynb file in Finder.
final class PreviewViewController: NSViewController, QLPreviewingController {
    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 820, height: 640))
    }

    func preparePreviewOfFile(at url: URL, completionHandler handler: @escaping (Error?) -> Void) {
        do {
            let notebook = try NotebookFile.parse(try Data(contentsOf: url))
            let host = NSHostingView(rootView: NotebookPreview(notebook: notebook,
                                                              baseURL: url.deletingLastPathComponent()))
            host.frame = view.bounds
            host.autoresizingMask = [.width, .height]
            view.subviews.forEach { $0.removeFromSuperview() }
            view.addSubview(host)
            handler(nil)
        } catch {
            handler(error)
        }
    }
}

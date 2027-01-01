import SwiftUI

/// The preferences of the app, kept in the user defaults.
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    init() {
        // Somebody who had chosen a Jupyter of their own keeps it.
        let defaults = UserDefaults.standard
        let command = defaults.string(forKey: "jupyterCommand") ?? ""
        if defaults.object(forKey: "useOwnPython") == nil, !["", "jupyter"].contains(command) {
            defaults.set(false, forKey: "useOwnPython")
        }
    }

    enum Appearance: String, CaseIterable, Identifiable {
        case system, light, dark
        var id: String { rawValue }
        var title: String {
            switch self {
            case .system: return "Match System"
            case .light: return "Light"
            case .dark: return "Dark"
            }
        }
    }

    @AppStorage("appearance") var appearanceRaw = Appearance.system.rawValue
    @AppStorage("editorFontSize") var editorFontSize = 13.0
    @AppStorage("textFontSize") var textFontSize = 14.0
    @AppStorage("showLineNumbers") var showLineNumbers = false
    @AppStorage("autoCloseBrackets") var autoCloseBrackets = true
    @AppStorage("autosaveSeconds") var autosaveSeconds = 120.0
    @AppStorage("portableDirection") var portableDirection = true
    /// The app's own Python, or the Jupyter that Terminal finds.
    @AppStorage("useOwnPython") var useOwnPython = true
    @AppStorage("jupyterCommand") var jupyterCommand = "jupyter"
    @AppStorage("serverFlags") var serverFlags = ""
    @AppStorage("lastFolder") var lastFolder = ""
    @AppStorage("wideLayout") var wideLayout = false
    @AppStorage("livePreview") var livePreview = true
    @AppStorage("autoComplete") var autoComplete = true
    @AppStorage("functionHints") var functionHints = true
    @AppStorage("keepKernelsAlive") var keepKernelsAlive = false

    var appearance: Appearance {
        get { Appearance(rawValue: appearanceRaw) ?? .system }
        set { appearanceRaw = newValue.rawValue; applyAppearance() }
    }

    func applyAppearance() {
        switch appearance {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    var startFolder: URL {
        if !lastFolder.isEmpty, FileManager.default.fileExists(atPath: lastFolder) {
            return URL(fileURLWithPath: lastFolder, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    var codeFont: NSFont {
        NSFont.monospacedSystemFont(ofSize: CGFloat(editorFontSize), weight: .regular)
    }
}

import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        TabView {
            Form {
                Picker("Appearance", selection: Binding(get: { settings.appearance }, set: { settings.appearance = $0 })) {
                    ForEach(AppSettings.Appearance.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                Slider(value: $settings.editorFontSize, in: 10...20, step: 1) {
                    Text("Code size: \(Int(settings.editorFontSize)) pt")
                }
                Slider(value: $settings.textFontSize, in: 11...22, step: 1) {
                    Text("Text size: \(Int(settings.textFontSize)) pt")
                }
                Toggle("Show line numbers", isOn: $settings.showLineNumbers)
                Toggle("Close brackets automatically", isOn: $settings.autoCloseBrackets)
                Toggle(isOn: $settings.autoComplete) {
                    Text("Suggest completions while typing")
                    Text("The suggestion appears in grey on the same line. Tab accepts it, ⌘→ accepts one word, ⌥] and ⌥[ show others, Esc hides it.")
                }
                Toggle("Show the arguments of a function while typing them", isOn: $settings.functionHints)
                Toggle(isOn: $settings.livePreview) {
                    Text("Show Markdown formatted while typing")
                    Text("Headings, bold, links and formulas take their final look in the line itself. The Markdown characters come back while the cursor is on them.")
                }
                Toggle("Use the full width of the window", isOn: $settings.wideLayout)
            }
            .formStyle(.grouped)
            .tabItem { Label("General", systemImage: "gearshape") }

            Form {
                Section {
                    Toggle("Save right-to-left text so other Jupyter apps show it right to left", isOn: $settings.portableDirection)
                } footer: {
                    Text("Hebrew and Arabic Markdown is saved with a small direction marker around it. JupyterLab, Jupyter Notebook and VS Code have no right-to-left support of their own; with the marker they show the text right to left, and formulas are not mirrored. In this app you always edit the plain Markdown.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    Slider(value: $settings.autosaveSeconds, in: 0...600, step: 30) {
                        Text(settings.autosaveSeconds < 5 ? "Autosave: off" : "Autosave every \(Int(settings.autosaveSeconds)) s")
                    }
                } footer: {
                    Text("Applies to notebooks opened from now on.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Saving", systemImage: "square.and.arrow.down") }

            Form {
                Section {
                    Toggle("Keep the kernel running when a notebook tab closes", isOn: $settings.keepKernelsAlive)
                } footer: {
                    Text("Reopening the notebook connects to the same kernel, with its variables. Running kernels are listed under Running in the file browser; all of them stop when the app quits.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    Picker("Python", selection: $settings.useOwnPython) {
                        Text("The app's own").tag(true)
                        Text("The one Terminal finds").tag(false)
                    }
                    if !settings.useOwnPython {
                        TextField("Jupyter command", text: $settings.jupyterCommand)
                    }
                    TextField("Extra server flags", text: $settings.serverFlags)
                    HStack {
                        Button("Libraries…") { openWindow(id: "libraries") }
                        Spacer()
                        Button("Restart Server") { Task { await JupyterServer.shared.restart() } }
                    }
                } footer: {
                    Text(settings.useOwnPython
                         ? "Kernels run in a separate Python in ~/Library/JupyterNotebook. Anaconda and other Python installations on this Mac are not used."
                         : "The app starts `jupyter server` in a login shell, so kernels run in the Python that Terminal finds, for example Anaconda. Give a full path to use another one, such as /opt/homebrew/bin/jupyter.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Python", systemImage: "server.rack") }
        }
        .frame(width: 540, height: 420)
        .onChange(of: settings.useOwnPython) { _ in Task { await JupyterServer.shared.restart() } }
    }
}

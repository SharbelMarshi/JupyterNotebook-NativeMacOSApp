import SwiftUI

private struct WarningLabel: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.callout)
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A progress bar with one line about what is happening. What pip printed stays
/// out of sight; after a failure it can be opened.
private struct JobStatusView: View {
    @ObservedObject var manager: PythonManager
    @State private var showDetails = false

    var body: some View {
        if let activity = manager.activity {
            VStack(alignment: .leading, spacing: 6) {
                Text(activity).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.tail)
                if let fraction = manager.fraction {
                    ProgressView(value: fraction)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
                Text(manager.step).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
            .onAppear { showDetails = false }
        } else if let error = manager.error {
            VStack(alignment: .leading, spacing: 8) {
                WarningLabel(text: error)
                if !manager.log.isEmpty {
                    Button(showDetails ? "Hide Details" : "Show Details") { showDetails.toggle() }
                        .buttonStyle(.link).font(.caption)
                    if showDetails {
                        ScrollView {
                            Text(manager.log)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                        }
                        .frame(height: 140)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Kernel ▸ New Environment…
struct NewEnvironmentSheet: View {
    @ObservedObject var document: NotebookDocument
    @ObservedObject private var manager = PythonManager.shared
    @Environment(\.dismiss) private var dismiss
    @State var name: String
    @State private var text: String

    init(document: NotebookDocument, name: String, libraries: [String]) {
        self.document = document
        _name = State(initialValue: name)
        _text = State(initialValue: libraries.joined(separator: " "))
    }

    private func create() {
        Task {
            guard let made = await manager.create(name: name, libraries: PythonPackages.parse(text)) else { return }
            dismiss()
            await document.startKernel(named: made.kernelName)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Environment").font(.title3.weight(.semibold))
            Text("A clean Python with only the libraries listed here. The notebook switches to it when it is ready.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 5) {
                Text("Name").font(.callout)
                TextField("Name", text: $name).textFieldStyle(.roundedBorder).labelsHidden()
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("Libraries").font(.callout)
                TextField("numpy pandas matplotlib", text: $text, axis: .vertical)
                    .lineLimit(2...5).textFieldStyle(.roundedBorder).labelsHidden()
                Text("Filled in from the imports of this notebook. Separate names with spaces or commas; a version is written numpy==2.4.6.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            JobStatusView(manager: manager)
            HStack {
                Spacer()
                Button(manager.isWorking ? "Stop" : "Cancel") {
                    if manager.isWorking { manager.cancel() } else { dismiss() }
                }
                .keyboardShortcut(.cancelAction)
                Button("Create") { create() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(manager.isWorking || name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
        .interactiveDismissDisabled(manager.isWorking)
        .onAppear { manager.clearMessages() }
    }
}

/// Kernel ▸ Install Package…
struct InstallPackageSheet: View {
    @ObservedObject var document: NotebookDocument
    @ObservedObject private var manager = PythonManager.shared
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var python: String?
    @State private var problem: String?
    @State private var finished = false

    init(document: NotebookDocument, libraries: [String]) {
        self.document = document
        _text = State(initialValue: libraries.joined(separator: " "))
    }

    private var packages: [String] { PythonPackages.parse(text) }

    private var target: String {
        guard let python else { return "Looking for the Python of this notebook…" }
        if let known = manager.environments.first(where: { $0.python == python }) {
            return "Into “\(known.displayName)”, the environment this notebook uses."
        }
        return "Into \(python), the Python this notebook uses."
    }

    private func install() {
        guard let python else { return }
        finished = false
        Task { finished = await manager.install(packages, python: python) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Install Package").font(.title3.weight(.semibold))
            if let problem {
                WarningLabel(text: problem)
            } else {
                Text(target).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            TextField("tensorflow scikit-learn", text: $text).textFieldStyle(.roundedBorder).labelsHidden()
                .disabled(manager.isWorking)
            JobStatusView(manager: manager)
            if finished {
                Label {
                    Text("Installed. Run the cell again. If an older version was already imported, restart the kernel first.")
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if finished {
                    Button("Restart Kernel") {
                        document.restartKernel()
                        dismiss()
                    }
                }
                Spacer()
                Button(manager.isWorking ? "Stop" : (finished ? "Done" : "Cancel")) {
                    if manager.isWorking { manager.cancel() } else { dismiss() }
                }
                .keyboardShortcut(.cancelAction)
                if !finished {
                    Button("Install") { install() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(manager.isWorking || python == nil || packages.isEmpty)
                }
            }
        }
        .padding(20)
        .frame(width: 480)
        .interactiveDismissDisabled(manager.isWorking)
        .onChange(of: text) { _ in finished = false }
        .task {
            manager.clearMessages()
            do { python = try await document.kernelPython() } catch { problem = error.localizedDescription }
        }
    }
}

/// Under an error that a library can solve: a button that solves it.
struct ErrorHelpView: View {
    let name: String
    let message: String
    @Environment(\.notebookDocument) private var document
    @Environment(\.outputCell) private var cell

    var body: some View {
        if let document {
            if name == "KernelDied" {
                Button("Create Clean Environment…") { document.offerEnvironment() }
            } else if name == "ModuleNotFoundError", let package = PythonPackages.missingModule(in: message) {
                if let cell { InlineInstallView(document: document, cell: cell, package: package) }
            }
        }
    }
}

/// Installs the missing library right under the error: a button, then the
/// progress in its place. When it is done the cell runs again.
private struct InlineInstallView: View {
    @ObservedObject var document: NotebookDocument
    @ObservedObject var cell: CellModel
    let package: String
    @ObservedObject private var manager = PythonManager.shared

    var body: some View {
        if let job = document.inlineInstall, job.cellID == cell.id {
            VStack(alignment: .leading, spacing: 8) {
                if let problem = job.problem {
                    WarningLabel(text: problem)
                } else {
                    JobStatusView(manager: manager)
                }
                if job.isOver {
                    Button("Try Again") { document.installMissing(package, for: cell) }
                } else {
                    Button("Stop") { manager.cancel() }
                }
            }
        } else {
            Button("Install \(package)") { document.installMissing(package, for: cell) }
                .disabled(manager.isWorking)
                .help("Installs into the Python of this notebook and runs the cell again")
        }
    }
}

/// Kernel ▸ Manage Libraries…: the environments of the app and what is in them.
struct LibraryManagerView: View {
    @ObservedObject private var manager = PythonManager.shared
    @State private var selection: String? = "python3"
    @State private var packages: [InstalledPackage] = []
    @State private var loading = false
    @State private var filter = ""
    @State private var text = ""
    @State private var naming = false
    @State private var newName = ""
    @State private var deleting: PythonEnvironment?

    private var environment: PythonEnvironment? { manager.environments.first { $0.id == selection } }
    private var shown: [InstalledPackage] {
        filter.isEmpty ? packages : packages.filter { $0.name.localizedCaseInsensitiveContains(filter) }
    }

    private func install() {
        guard let environment else { return }
        let names = PythonPackages.parse(text)
        Task { if await manager.install(names, python: environment.python) { text = "" } }
    }

    var body: some View {
        NavigationSplitView {
            List(manager.environments, selection: $selection) { item in
                Label(item.displayName, systemImage: item.isDefault ? "star" : "shippingbox")
                    .contextMenu {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.folder]) }
                        if !item.isDefault { Button("Delete…", role: .destructive) { deleting = item } }
                    }
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 200)
        } detail: {
            detail
        }
        .frame(minWidth: 620, minHeight: 380)
        .navigationTitle("Libraries")
        .navigationSubtitle(environment?.displayName ?? "")
        .toolbar {
            Button { newName = ""; naming = true } label: { Label("New Environment", systemImage: "plus") }
                .help("New environment").disabled(manager.isWorking)
            Button { deleting = environment } label: { Label("Delete Environment", systemImage: "trash") }
                .help("Delete this environment").disabled(manager.isWorking || environment?.isDefault != false)
        }
        .alert("New Environment", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Create") {
                let name = newName.isEmpty ? "Environment" : newName
                Task { if let made = await manager.create(name: name, libraries: []) { selection = made.id } }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Delete “\(deleting?.displayName ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { item in
            Button("Delete", role: .destructive) {
                Task {
                    await manager.delete(item)
                    selection = "python3"
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The environment and its libraries are removed. Notebooks that used it go back to the standard one.")
        }
        .onAppear { manager.reload() }
        .task(id: "\(selection ?? "")|\(manager.revision)") {
            guard let environment, !manager.isWorking else { return }
            loading = true
            let found = await manager.packages(python: environment.python)
            guard !Task.isCancelled else { return }
            packages = found
            loading = false
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let environment {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    TextField("Library to install, for example seaborn", text: $text)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(install)
                    if manager.isWorking {
                        Button("Stop") { manager.cancel() }
                    } else {
                        Button("Install", action: install).disabled(PythonPackages.parse(text).isEmpty)
                    }
                }
                JobStatusView(manager: manager)
                if loading && packages.isEmpty {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(shown) { package in
                        HStack {
                            Text(package.name)
                            Spacer()
                            Text(package.version).foregroundStyle(.secondary).monospacedDigit()
                            Menu {
                                Button("Update") {
                                    Task { _ = await manager.install([package.name], python: environment.python, upgrade: true) }
                                }
                                Button("Remove", role: .destructive) {
                                    Task { await manager.uninstall(package.name, python: environment.python) }
                                }
                                .disabled(package.isEssential)
                            } label: {
                                Image(systemName: "ellipsis")
                            }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                            .disabled(manager.isWorking)
                        }
                    }
                    .listStyle(.inset)
                    .id(environment.id)
                }
            }
            .padding(12)
            .searchable(text: $filter, prompt: "Installed libraries")
        } else {
            VStack(spacing: 8) {
                Image(systemName: "shippingbox").font(.largeTitle).foregroundStyle(.secondary)
                Text("The app has no Python of its own yet.").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Covers the window until the app has its own Python and kernel.
struct SetUpPythonView: View {
    @ObservedObject var server: JupyterServer
    @ObservedObject private var manager = PythonManager.shared
    @AppStorage("setupScientific") private var scientific = true

    private var installing: Bool { server.state == .installing }

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "shippingbox").font(.system(size: 40, weight: .light)).foregroundStyle(.secondary)
            Text(installing ? "Setting up Python…" : "Set up Python").font(.title2.weight(.semibold))
            Text("The app runs notebooks in a Python of its own, with Jupyter and the kernel. It is downloaded into the app's folder in your Library; Anaconda and other Python installations are not used or changed.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            JobStatusView(manager: manager)
            if installing {
                Text("This takes a few minutes.").font(.caption).foregroundStyle(.secondary)
                Button("Stop") { manager.cancel() }
            } else {
                Toggle("Include numpy, pandas, matplotlib, scipy and scikit-learn", isOn: $scientific)
                HStack(spacing: 10) {
                    Button("Use Terminal's Jupyter Instead") {
                        AppSettings.shared.useOwnPython = false
                        Task { await server.restart() }
                    }
                    Button(manager.error == nil ? "Set Up" : "Try Again") {
                        Task { await server.installJupyter(libraries: scientific ? AppPython.scientific : []) }
                    }
                    .keyboardShortcut(.defaultAction)
                }
                .controlSize(.large)
            }
        }
        .frame(maxWidth: 480)
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }
}

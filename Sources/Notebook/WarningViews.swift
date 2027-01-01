import SwiftUI

/// What a cell wrote to stderr: warnings as cards, anything else as quiet text.
struct StderrView: View {
    let text: String
    let fontSize: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(WarningNote.parts(of: ANSIParser.strip(text)).enumerated()), id: \.offset) { _, part in
                switch part {
                case .note(let note): WarningCard(note: note, fontSize: fontSize)
                case .text(let plain): TextOutputView(text: plain, fontSize: fontSize, isQuiet: true)
                }
            }
        }
    }
}

/// A warning in plain words, with a fix where the app has one.
private struct WarningCard: View {
    let note: WarningNote
    let fontSize: CGFloat
    @Environment(\.outputCell) private var cell
    @Environment(\.notebookDocument) private var document
    @State private var showDetails = false
    @State private var applied = false

    private var icon: String {
        switch note.tone {
        case .suggestion: return "lightbulb"
        case .outdated: return "clock.arrow.circlepath"
        case .attention: return "exclamationmark.triangle"
        }
    }

    private var tint: Color {
        switch note.tone {
        case .suggestion: return .blue
        case .outdated: return .secondary
        case .attention: return .orange
        }
    }

    private var message: AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: note.message, options: options)) ?? AttributedString(note.message)
    }

    private var fixed: String? {
        guard let cell, let document else { return nil }
        let others = document.cells.filter { $0.kind == .code && $0 !== cell }.map(\.source)
        return note.fixed(cell.source, notebook: others)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 18)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(note.title).font(.callout.weight(.semibold))
                    if note.count > 1 { Text("×\(note.count)").font(.caption).foregroundStyle(.secondary) }
                }
                Text(message)
                    .font(.callout)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Text(note.meaning).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    if applied {
                        Label("Changed. Run the cell again to use it; ⌘Z in the cell takes it back.", systemImage: "checkmark.circle.fill")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if let fixed, let cell, let document {
                        Button("Fix It for Me") {
                            document.replaceSource(of: cell, with: fixed)
                            applied = true
                        }
                        .controlSize(.small)
                    }
                    Button(showDetails ? "Hide Details" : "Details") { showDetails.toggle() }
                        .buttonStyle(.link).font(.caption)
                }
                .padding(.top, 2)
                if showDetails {
                    Text(note.original)
                        .font(.system(size: fontSize - 1, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: 640, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: Palette.panelBackground)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
        .environment(\.layoutDirection, .leftToRight)
    }
}

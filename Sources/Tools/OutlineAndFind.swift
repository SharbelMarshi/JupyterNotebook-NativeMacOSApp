import SwiftUI

/// The headings of the notebook; a click jumps to the cell.
struct OutlineView: View {
    @ObservedObject var document: NotebookDocument

    private struct Entry: Identifiable {
        let id: String
        let cellID: String
        let level: Int
        let title: String
    }

    private var entries: [Entry] {
        var result: [Entry] = []
        for cell in document.cells where cell.kind == .markdown {
            for (index, heading) in cell.headings.enumerated() {
                result.append(Entry(id: "\(cell.id)-\(index)", cellID: cell.id, level: heading.level, title: heading.title))
            }
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "list.bullet.indent").foregroundStyle(.secondary)
                Text("Outline").font(.headline).lineLimit(1).fixedSize()
                Spacer(minLength: 0)
            }
            .padding(12)
            Divider().opacity(0.6)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if entries.isEmpty {
                        Text("Headings in Markdown cells appear here.").font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(8)
                    }
                    ForEach(entries) { entry in
                        Button {
                            document.activate(entry.cellID)
                            document.scrollTarget = entry.cellID
                        } label: {
                            Text(entry.title)
                                .font(.system(size: entry.level <= 1 ? 13 : 12, weight: entry.level <= 2 ? .medium : .regular))
                                .foregroundStyle(entry.level <= 2 ? Color.primary : Color.secondary)
                                .lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.leading, CGFloat(max(entry.level - 1, 0)) * 10)
                                .environment(\.layoutDirection,
                                             TextDirection.detect(entry.title) == .rightToLeft ? .rightToLeft : .leftToRight)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Color.primary.opacity(document.activeID == entry.cellID ? 0.08 : 0)))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(8)
            }
        }
    }
}

struct FindBar: View {
    @ObservedObject var document: NotebookDocument
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Find", text: $document.findQuery)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 220)
                .focused($focused)
                .onSubmit { document.findStep(1) }
            TextField("Replace", text: $document.replaceText)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 200)
            Toggle("Aa", isOn: $document.findCaseSensitive)
                .toggleStyle(.button)
                .help("Match case")
            Text(document.findMatches.isEmpty ? "No results" : "\(document.findIndex + 1) of \(document.findMatches.count)")
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                .frame(minWidth: 70, alignment: .leading)
            Group {
                Button { document.findStep(-1) } label: { Image(systemName: "chevron.up") }
                Button { document.findStep(1) } label: { Image(systemName: "chevron.down") }
                Button("Replace") { document.replaceCurrent() }.disabled(document.findMatches.isEmpty)
                Button("All") { document.replaceAll() }.disabled(document.findMatches.isEmpty)
            }
            Spacer()
            Button { document.showFind = false } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .keyboardShortcut(.cancelAction)
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.bar)
        .onAppear { focused = true }
        .onChange(of: document.findQuery) { _ in document.refreshFind() }
        .onChange(of: document.findCaseSensitive) { _ in document.refreshFind() }
    }
}

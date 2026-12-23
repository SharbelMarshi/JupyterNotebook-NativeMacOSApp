import SwiftUI

/// Reading comma- or tab-separated text, with quoted fields.
enum DelimitedText {
    static func parse(_ text: String, separator: Character, limit: Int = 500_000) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var fieldWasQuoted = false
        var iterator = text.makeIterator()
        var pending: Character? = iterator.next()

        func endRow() {
            row.append(field)
            field = ""
            fieldWasQuoted = false
            if !(row.count == 1 && row[0].isEmpty) { rows.append(row) }
            row = []
        }

        while let ch = pending {
            pending = iterator.next()
            if quoted {
                if ch == "\"" {
                    if pending == "\"" {
                        field.append("\"")
                        pending = iterator.next()
                    } else {
                        quoted = false
                    }
                } else {
                    field.append(ch)
                }
                continue
            }
            if ch == "\"", field.isEmpty, !fieldWasQuoted {
                quoted = true
                fieldWasQuoted = true
            } else if ch == separator {
                row.append(field)
                field = ""
                fieldWasQuoted = false
            } else if ch == "\n" || ch == "\r\n" || ch == "\r" {
                endRow()
                if rows.count >= limit { return rows }
            } else {
                field.append(ch)
            }
        }
        if !field.isEmpty || !row.isEmpty { endRow() }
        return rows
    }
}

/// A CSV or TSV file as a native table: sortable columns, a filter, and right-to-left cells where the text is.
struct CSVTableView: NSViewRepresentable {
    let rows: [[String]]
    let filter: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let table = NSTableView()
        table.usesAlternatingRowBackgroundColors = true
        table.allowsColumnReordering = true
        table.allowsColumnResizing = true
        table.allowsMultipleSelection = true
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.rowHeight = 22
        table.style = .plain
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        context.coordinator.table = table
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        context.coordinator.load(rows: rows, filter: filter)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.load(rows: rows, filter: filter)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        weak var table: NSTableView?
        private var header: [String] = []
        private var all: [[String]] = []
        private var shown: [Int] = []
        private var loadedCount = -1
        private var loadedFilter = ""
        private var loadedFirst: [String] = []

        func load(rows: [[String]], filter: String) {
            let first = rows.first ?? []
            let sameData = rows.count == loadedCount && first == loadedFirst
            if sameData, filter == loadedFilter { return }
            if !sameData {
                loadedCount = rows.count
                loadedFirst = first
                header = first
                all = Array(rows.dropFirst())
                rebuildColumns()
            }
            loadedFilter = filter
            applyFilterAndSort()
        }

        private func rebuildColumns() {
            guard let table else { return }
            for column in table.tableColumns { table.removeTableColumn(column) }
            let number = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("#"))
            number.title = "#"
            number.width = 52
            number.minWidth = 36
            table.addTableColumn(number)
            let columnCount = max(header.count, all.prefix(50).map { $0.count }.max() ?? 0)
            for index in 0..<columnCount {
                let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(String(index)))
                column.title = index < header.count ? header[index] : "Column \(index + 1)"
                var longest = column.title.count
                for row in all.prefix(200) where index < row.count { longest = max(longest, min(row[index].count, 60)) }
                column.width = min(max(CGFloat(longest) * 7.2 + 20, 60), 420)
                column.minWidth = 40
                column.sortDescriptorPrototype = NSSortDescriptor(key: String(index), ascending: true)
                table.addTableColumn(column)
            }
        }

        private func applyFilterAndSort() {
            var indices = Array(all.indices)
            if !loadedFilter.isEmpty {
                indices = indices.filter { index in
                    all[index].contains { $0.localizedCaseInsensitiveContains(loadedFilter) }
                }
            }
            if let descriptor = table?.sortDescriptors.first, let key = descriptor.key, let column = Int(key) {
                func value(_ row: Int) -> String { column < all[row].count ? all[row][column] : "" }
                indices.sort { left, right in
                    let a = value(left), b = value(right)
                    let ordered: Bool
                    if let x = Double(a), let y = Double(b) {
                        ordered = x < y
                    } else {
                        ordered = a.localizedStandardCompare(b) == .orderedAscending
                    }
                    return descriptor.ascending ? ordered : !ordered && a != b
                }
            }
            shown = indices
            table?.reloadData()
        }

        func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            applyFilterAndSort()
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let tableColumn, row < shown.count else { return nil }
            let identifier = NSUserInterfaceItemIdentifier("cell")
            let field: NSTextField
            if let reused = tableView.makeView(withIdentifier: identifier, owner: nil) as? NSTextField {
                field = reused
            } else {
                field = NSTextField(labelWithString: "")
                field.identifier = identifier
                field.lineBreakMode = .byTruncatingTail
                field.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
                field.isSelectable = true
            }
            let source = shown[row]
            if tableColumn.identifier.rawValue == "#" {
                field.stringValue = String(source + 1)
                field.textColor = .tertiaryLabelColor
                field.alignment = .right
            } else {
                let column = Int(tableColumn.identifier.rawValue) ?? 0
                let text = column < all[source].count ? all[source][column] : ""
                field.stringValue = text.replacingOccurrences(of: "\n", with: " ")
                field.textColor = .labelColor
                field.alignment = Double(text) != nil ? .right
                    : (TextDirection.detect(text) == .rightToLeft ? .right : .left)
                field.toolTip = text.count > 40 ? text : nil
            }
            return field
        }
    }
}

/// The table with its filter field and a line that says how big the data is.
struct CSVFileView: View {
    let text: String
    let separator: Character
    @State private var rows: [[String]] = []
    @State private var filter = ""
    @State private var parsedLength = -1

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "line.3.horizontal.decrease.circle").foregroundStyle(.secondary)
                TextField("Filter rows", text: $filter)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
                Spacer()
                Text("\(max(rows.count - 1, 0).formatted()) rows × \((rows.first?.count ?? 0).formatted()) columns")
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            Divider()
            CSVTableView(rows: rows, filter: filter)
        }
        .onAppear { parse() }
        .onChange(of: text) { _ in parse() }
    }

    private func parse() {
        guard text.utf8.count != parsedLength else { return }
        parsedLength = text.utf8.count
        rows = DelimitedText.parse(text, separator: separator)
    }
}

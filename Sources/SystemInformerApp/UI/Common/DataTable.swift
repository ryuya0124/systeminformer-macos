import AppKit

struct TableRow: Equatable, Sendable {
    let id: String
    let values: [String]
    init(_ id: String, _ values: [String]) {
        self.id = id
        self.values = values
    }
}

extension NSTableView {
    func configure(in scroll: NSScrollView) {
        backgroundColor = palette.windowBackground.color
        rowHeight = 23
        intercellSpacing = .zero
        style = .plain
        selectionHighlightStyle = .regular
        allowsColumnReordering = false
        columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.backgroundColor = backgroundColor
        scroll.documentView = self
    }

    func restoreScroll(_ point: NSPoint) {
        guard let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        let origin = clip.constrainBoundsRect(NSRect(origin: point, size: clip.bounds.size)).origin
        if origin != clip.bounds.origin {
            clip.scroll(to: origin)
            scroll.reflectScrolledClipView(clip)
        }
    }

    func reloadVisible() {
        let range = rows(in: visibleRect)
        if range.location != NSNotFound && range.length > 0 {
            reloadData(forRowIndexes: IndexSet(integersIn: range.location..<NSMaxRange(range)),
                       columnIndexes: IndexSet(integersIn: 0..<numberOfColumns))
        }
    }

    func textCell(_ value: String, numeric: Bool = false, category: Bool = false) -> NSTextField {
        let key = NSUserInterfaceItemIdentifier(category ? "category" : numeric ? "number" : "text")
        let cell: NSTextField
        if let reused = makeView(withIdentifier: key, owner: nil) as? NSTextField { cell = reused }
        else {
            cell = label("", size: category ? 13 : 12, bold: category)
            cell.identifier = key
            if numeric {
                cell.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
                cell.alignment = .right
            }
        }
        cell.stringValue = numeric ? value + "  " : "  " + value
        cell.toolTip = value
        cell.textColor = category ? ThemeManager.categoryText : palette.textPrimary.color
        return cell
    }
}

final class DataTable: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    let table = NSTableView()
    private(set) var rows: [TableRow] = []
    private var restoring = false
    var onSelection: (() -> Void)?
    var selectedID: String? { rows.indices.contains(table.selectedRow) ? rows[table.selectedRow].id : nil }

    init(_ columns: [(String, CGFloat)]) {
        super.init(frame: .zero)
        table.configure(in: self)
        for (index, definition) in columns.enumerated() {
            let column = NSTableColumn(identifier: .init(String(index)))
            column.headerCell = ColumnHeader(textCell: L(definition.0))
            column.width = definition.1
            column.minWidth = min(70, definition.1)
            table.addTableColumn(column)
        }
        table.headerView?.frame.size.height = 24
        table.delegate = self
        table.dataSource = self
        setContentHuggingPriority(.init(10), for: .vertical)
        setContentHuggingPriority(.init(10), for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(_ next: [TableRow]) {
        guard next != rows else { return }
        let old = selectedID
        let point = contentView.bounds.origin
        let sameOrder = rows.elementsEqual(next) { $0.id == $1.id }
        restoring = true
        rows = next
        if sameOrder { table.reloadVisible() }
        else {
            table.reloadData()
            if let old, let index = next.firstIndex(where: { $0.id == old }) {
                table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            } else { table.deselectAll(nil) }
        }
        table.restoreScroll(point)
        restoring = false
        if old != selectedID { onSelection?() }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableViewSelectionDidChange(_ notification: Notification) { if !restoring { onSelection?() } }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { DataRowView() }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let key = tableColumn?.identifier.rawValue, let index = Int(key), rows.indices.contains(row),
              rows[row].values.indices.contains(index) else { return nil }
        return table.textCell(rows[row].values[index])
    }
}

@MainActor
class MonitorPane: NSView {
    let engine: SystemMonitorEngine
    private(set) var active = false
    var filter = SearchFilter() { didSet { render() } }
    private(set) var snapshot: SystemSnapshot?
    var job: Task<Void, Never>?

    init(engine: SystemMonitorEngine) {
        self.engine = engine
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }
    func setActive(_ value: Bool) {
        guard value != active else { return }
        active = value
        if value { refresh() }
        else { job?.cancel(); job = nil; snapshot = nil }
    }
    func update(_ sample: SystemSnapshot) {
        guard active else { return }
        snapshot = sample
        render()
    }
    func refresh() {}
    func render() {}

    func report(_ code: Int32) {
        if code != 0 { showError(String(cString: strerror(code)) + " (\(code))", window: window) }
        if active { refresh() }
    }
}

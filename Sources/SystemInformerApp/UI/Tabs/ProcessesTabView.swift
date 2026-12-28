import AppKit

struct ProcessList: Sendable {
    let entries: [ProcessEntry]
    let totals: [String]

    init(_ processes: [ProcessEntry], filter: SearchFilter, column: Int, ascending: Bool) {
        let matches = filter.predicate()
        var cpu = 0.0, io = 0.0
        var ram: UInt64 = 0, commit: UInt64 = 0, dedicated: UInt64 = 0
        var hasGPU = false
        var result: [ProcessEntry] = []
        result.reserveCapacity(processes.count)
        for item in processes {
            if Task.isCancelled { break }
            guard filter.text.isEmpty || [item.name, item.username, item.path, String(item.pid)].contains(where: matches) else { continue }
            cpu += item.cpuPercent
            io += item.ioRate
            ram &+= item.resident
            commit &+= item.footprint
            if let bytes = item.dedicatedBytes { dedicated &+= bytes; hasGPU = true }
            result.append(item)
        }
        totals = ["", "", Formatters.percent(cpu), Formatters.rate(io), Formatters.bytes(ram),
                  Formatters.bytes(commit), hasGPU ? Formatters.bytes(dedicated) : "—", ""]
        func before<T: Comparable>(_ a: T, _ b: T, _ x: Int32, _ y: Int32) -> Bool {
            a == b ? x < y : ascending ? a < b : a > b
        }
        result.sort { a, b in
            switch column {
            case 1: return ascending ? a.pid < b.pid : a.pid > b.pid
            case 2: return before(a.cpuPercent, b.cpuPercent, a.pid, b.pid)
            case 3: return before(a.ioRate, b.ioRate, a.pid, b.pid)
            case 4: return before(a.resident, b.resident, a.pid, b.pid)
            case 5: return before(a.footprint, b.footprint, a.pid, b.pid)
            case 6: return before(a.dedicatedBytes ?? 0, b.dedicatedBytes ?? 0, a.pid, b.pid)
            default:
                let comparison = column == 7 ? a.username.caseInsensitiveCompare(b.username) : a.name.caseInsensitiveCompare(b.name)
                return before(comparison.rawValue, 0, a.pid, b.pid)
            }
        }
        entries = result
    }
}

private final class ProcessNode: NSObject {
    var entry: ProcessEntry?
    var children: [ProcessNode] = []
    let title: String
    init(_ title: String = "") { self.title = title }
}

private final class ProcessOutline: NSOutlineView {
    var menuForProcess: ((Int) -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? {
        let index = row(at: convert(event.locationInWindow, from: nil))
        guard index >= 0, let menu = menuForProcess?(index) else { return nil }
        selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        return menu
    }
}

private actor IconStore {
    static let shared = IconStore()
    private let cache = NSCache<NSString, NSData>()
    func data(_ path: String) -> Data? {
        let key = AppHistoryStore.applicationName(for: path)
        if let data = cache.object(forKey: key as NSString) { return data as Data }
        guard !Task.isCancelled else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: key)
        // 小さな表示用ビットマップだけをキャッシュし、元のアイコンの全解像度を保持しない。
        var target = NSRect(x: 0, y: 0, width: 32, height: 32)
        guard let image = icon.cgImage(forProposedRect: &target, context: nil, hints: nil),
              let context = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 128,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: 32, height: 32))
        guard let small = context.makeImage(),
              let data = NSBitmapImageRep(cgImage: small).representation(using: .png, properties: [:]) else { return nil }
        cache.totalCostLimit = 8 * 1024 * 1024
        cache.setObject(data as NSData, forKey: key as NSString, cost: data.count)
        return data
    }
}

private final class ProcessNameCell: NSTableCellView {
    private let icon = NSImageView()
    private let name = label()
    private var path: String?
    private var request: Task<Void, Never>?
    override init(frame: NSRect) {
        super.init(frame: frame)
        pin(horizontal([icon.width(16).height(16), name], spacing: 5))
    }
    required init?(coder: NSCoder) { fatalError() }
    func display(_ process: ProcessEntry) {
        name.stringValue = process.name
        toolTip = process.path
        guard path != process.path else { return }
        path = process.path
        request?.cancel()
        icon.image = NSImage(systemSymbolName: "app", accessibilityDescription: nil)
        guard !process.path.isEmpty else { return }
        request = Task { [weak self] in
            if let data = await IconStore.shared.data(process.path), !Task.isCancelled {
                self?.icon.image = NSImage(data: data)
            }
        }
    }
}

final class ProcessesTabView: MonitorPane, NSOutlineViewDelegate, NSOutlineViewDataSource {
    private let outline = ProcessOutline()
    private let scroll = NSScrollView()
    private let groups = [ProcessNode("Apps"), ProcessNode("Background processes")]
    private var roots: [ProcessNode] = []
    private var nodes: [ProcessIdentity: ProcessNode] = [:]
    private var grouped: Bool?
    private var sortColumn = 0
    private var ascending = true
    var showProperties: ((ProcessEntry) -> Void)?

    override init(engine: SystemMonitorEngine) {
        super.init(engine: engine)
        outline.configure(in: scroll)
        let keys = ["Name", "PID", "CPU", "I/O totals", "RAM (WS)", "Commit", "GPU dedicated bytes (resident)", "User name"]
        let widths: [CGFloat] = [300, 67, 85, 124, 110, 110, 175, 139]
        for (index, key) in keys.enumerated() {
            let column = NSTableColumn(identifier: .init(String(index)))
            column.minWidth = index == 0 ? 210 : 60
            column.width = widths[index]
            column.headerCell = ColumnHeader(textCell: L(key))
            column.headerCell.alignment = index == 0 || index == 7 ? .left : .right
            if index == 5 { column.headerToolTip = L(key) + " · macOS phys_footprint" }
            if index == 6 { column.headerToolTip = L(key) + " · — " + L("Unavailable") }
            outline.addTableColumn(column)
        }
        outline.headerView?.frame.size.height = 46
        outline.outlineTableColumn = outline.tableColumns.first
        outline.indentationPerLevel = 13
        outline.floatsGroupRows = false
        outline.delegate = self
        outline.dataSource = self
        outline.target = self
        outline.doubleAction = #selector(doubleClick)
        outline.menuForProcess = { [weak self] index in
            guard let self, let item = entry(index) else { return nil }
            return ProcessActions.menu(item, window: window, properties: showProperties)
        }
        pin(scroll)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func render() {
        guard let snapshot else { return }
        job?.cancel()
        let worker = Task.detached(priority: .userInitiated) { [filter, sortColumn, ascending] in
            ProcessList(snapshot.processes, filter: filter, column: sortColumn, ascending: ascending)
        }
        job = Task { [weak self] in
            let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            self?.apply(result, groupedByWindow: AppSettings.shared.groupProcessesByWindow)
        }
    }

    func apply(_ list: ProcessList, groupedByWindow useGroups: Bool) {
        let point = scroll.contentView.bounds.origin
        let selected = entry(outline.selectedRow)?.id
        let expanded = groups.map { grouped != true || outline.isItemExpanded($0) }
        var next: [ProcessIdentity: ProcessNode] = [:]
        var children = [[ProcessNode](), [ProcessNode]()]
        next.reserveCapacity(list.entries.count)
        for process in list.entries {
            let node = nodes[process.id] ?? ProcessNode()
            node.entry = process
            next[process.id] = node
            children[useGroups && !process.isWindowed ? 1 : 0].append(node)
        }
        nodes = next
        let changed = grouped != useGroups || (useGroups
            ? groups[0].children != children[0] || groups[1].children != children[1]
            : roots != children[0])
        for i in groups.indices { groups[i].children = children[i] }
        roots = useGroups ? groups : children[0]
        grouped = useGroups
        if changed {
            outline.reloadData()
            if useGroups {
                for i in groups.indices {
                    if expanded[i] { outline.expandItem(groups[i]) } else { outline.collapseItem(groups[i]) }
                }
            }
            if let selected, let node = nodes[selected], outline.row(forItem: node) >= 0 {
                outline.selectRowIndexes(IndexSet(integer: outline.row(forItem: node)), byExtendingSelection: false)
            } else { outline.deselectAll(nil) }
            outline.restoreScroll(point)
        } else { outline.reloadVisible() }
        for (column, total) in zip(outline.tableColumns, list.totals) {
            (column.headerCell as? ColumnHeader)?.total = total
        }
        outline.headerView?.needsDisplay = true
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? ProcessNode)?.children.count ?? roots.count
    }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        ((item as? ProcessNode)?.children ?? roots)[index]
    }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? ProcessNode)?.entry == nil
    }
    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        (item as? ProcessNode)?.entry != nil
    }
    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let view = DataRowView()
        view.category = (item as? ProcessNode)?.entry == nil
        return view
    }
    func outlineView(_ outlineView: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? ProcessNode, let column, let index = Int(column.identifier.rawValue) else { return nil }
        guard let p = node.entry else {
            return index == 0 ? outline.textCell("\(L(node.title)) (\(node.children.count))", category: true) : nil
        }
        let text: String
        switch index {
        case 0:
            let id = NSUserInterfaceItemIdentifier("process")
            let cell = outline.makeView(withIdentifier: id, owner: nil) as? ProcessNameCell ?? ProcessNameCell(frame: .zero)
            cell.identifier = id
            cell.display(p)
            return cell
        case 1: text = String(p.pid)
        case 2: text = Formatters.percent(p.cpuPercent)
        case 3: text = p.readBytes == nil ? "—" : Formatters.rate(p.ioRate)
        case 4: text = Formatters.bytes(p.resident)
        case 5: text = p.readBytes == nil ? "—" : Formatters.bytes(p.footprint)
        case 6: text = p.dedicatedBytes.map(Formatters.bytes) ?? "—"
        default: text = p.username
        }
        return outline.textCell(text, numeric: index != 7)
    }
    func outlineView(_ outlineView: NSOutlineView, didClick column: NSTableColumn) {
        guard let index = Int(column.identifier.rawValue) else { return }
        outline.setIndicatorImage(nil, in: outline.tableColumns[sortColumn])
        ascending = sortColumn == index ? !ascending : index == 0 || index == 1 || index == 7
        sortColumn = index
        outline.setIndicatorImage(NSImage(systemSymbolName: ascending ? "chevron.up" : "chevron.down",
                                          accessibilityDescription: nil), in: column)
        render()
    }
    private func entry(_ row: Int) -> ProcessEntry? {
        row >= 0 ? (outline.item(atRow: row) as? ProcessNode)?.entry : nil
    }
    @objc private func doubleClick() {
        if let process = entry(outline.clickedRow) { showProperties?(process) }
    }
}

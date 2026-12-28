import AppKit

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

private final class SidebarItem: NSView {
    let graph = TaskManagerGraphView(miniature: true)
    private let name = label("", size: 13, bold: true)
    private let first = label("", secondary: true)
    private let second = label("", secondary: true)
    var select: (() -> Void)?
    private var selected = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        graph.frame = NSRect(x: 12, y: 12, width: 72, height: 46)
        addSubview(graph)
        for (i, field) in [name, first, second].enumerated() {
            field.frame = NSRect(x: 94, y: 44 - i * 18, width: 126, height: 18)
            addSubview(field)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseDown(with event: NSEvent) { select?() }
    func update(_ row: PerformanceRow, selected: Bool) {
        if self.selected != selected { self.selected = selected; needsDisplay = true }
        name.stringValue = L(row.title) + row.suffix
        first.stringValue = row.first
        second.stringValue = row.second
        graph.update(row.graph, color: row.id.color())
        toolTip = [name.stringValue, row.first, row.second].joined(separator: "\n")
    }
    override func draw(_ dirtyRect: NSRect) {
        (selected ? palette.selectionBlue : palette.windowBackground2).color.setFill()
        bounds.fill()
        if selected {
            palette.sidebarAccentPill.color.setFill()
            NSBezierPath(roundedRect: NSRect(x: 2, y: 11, width: 3, height: bounds.height - 22),
                         xRadius: 1.5, yRadius: 1.5).fill()
        }
    }
}

private final class StatisticsView: NSView {
    var data: [PerformanceContent.Stat] = [] {
        didSet {
            toolTip = data.map { L($0.0) + "   " + $0.1 }.joined(separator: "\n")
            needsDisplay = true
        }
    }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let width = bounds.width / 3
        for (index, field) in data.enumerated() {
            let x = CGFloat(index % 3) * width, y = CGFloat(index / 3) * 44
            drawText(L(field.0), in: NSRect(x: x, y: y, width: width - 8, height: 17),
                     color: palette.textSecondary.color, font: .systemFont(ofSize: 11))
            let value = field.1 == "Yes" || field.1 == "No" ? L(field.1) : field.1
            drawText(value.isEmpty ? "—" : value, in: NSRect(x: x, y: y + 17, width: width - 8, height: 21),
                     color: palette.textPrimary.color, font: .monospacedDigitSystemFont(ofSize: 14, weight: .medium))
        }
    }
}

private final class CompositionView: NSView {
    var segments: [Double] = [] { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        drawText(L("Memory composition"), in: NSRect(x: 0, y: 24, width: bounds.width, height: 18),
                 color: palette.textSecondary.color)
        let colors = [palette.graphMemoryPrimary, palette.graphMemorySecondary, palette.graphGpuSecondary, palette.highlight]
        var offset = 0.0
        for (fraction, rgb) in zip(segments, colors) {
            rgb.color.setFill()
            NSRect(x: offset, y: 1, width: bounds.width * fraction, height: 20).fill()
            offset += bounds.width * fraction
        }
        palette.graphMemoryPrimary.color.setStroke()
        NSBezierPath(rect: NSRect(x: 0.5, y: 0.5, width: bounds.width - 1, height: 21)).stroke()
    }
}

final class PerformanceDetail: NSView {
    private let title = label("", size: 24)
    private let brand = label("", size: 14, secondary: true)
    private let mode = NSSegmentedControl(labels: [L("Overall"), L("Per core")], trackingMode: .selectOne, target: nil, action: nil)
    private let stats = StatisticsView()
    private lazy var card = GroupBox(L("Statistics"), stats)
    private let memory = CompositionView()
    private var columns = 1
    private(set) var graphs: [TaskManagerGraphView] = []
    var toggle: ((Bool) -> Void)?
    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        brand.alignment = .right
        mode.target = self
        mode.action = #selector(selectCoreLayout)
        card.frame = NSRect(x: 18, y: 0, width: max(50, frame.width - 36), height: 120)
        [title, brand, mode, card, memory].forEach { addSubview($0) }
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func selectCoreLayout() { toggle?(mode.selectedSegment == 1) }

    func update(_ content: PerformanceContent, perCore: Bool) {
        guard let row = content.rows.first(where: { $0.id == content.selection }) else { return }
        title.stringValue = L(row.title) + row.suffix
        brand.stringValue = content.model
        mode.isHidden = content.selection != .cpu
        mode.selectedSegment = perCore ? 1 : 0
        columns = content.columns
        while graphs.count > content.graphs.count { graphs.removeLast().removeFromSuperview() }
        while graphs.count < content.graphs.count {
            let graph = TaskManagerGraphView()
            addSubview(graph)
            graphs.append(graph)
        }
        for (i, entry) in content.graphs.enumerated() {
            let alternate = i % 2 == 1 && content.selection != .cpu
            graphs[i].update(entry.1, color: content.selection.color(secondary: alternate), title: L(entry.0))
        }
        stats.data = content.stats
        memory.isHidden = content.composition.isEmpty
        memory.segments = content.composition
        if !memory.isHidden {
            memory.toolTip = ["Active", "Wired", "Compressed", "Cached"].enumerated().map {
                L($0.element) + "  " + Formatters.percent(content.composition[$0.offset] * 100)
            }.joined(separator: "\n")
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let w = max(1, bounds.width - 36)
        title.frame = NSRect(x: 18, y: 12, width: w * 0.55, height: 34)
        brand.frame = NSRect(x: 18 + w * 0.55, y: 19, width: w * 0.45, height: 22)
        mode.frame = NSRect(x: 18, y: 49, width: 210, height: 26)
        let top: CGFloat = mode.isHidden ? 56 : 85
        let h = CGFloat((stats.data.count + 2) / 3) * 44 + 30
        card.frame = NSRect(x: 18, y: bounds.height - h - 15, width: w, height: h)
        memory.frame = NSRect(x: 18, y: card.frame.minY - 54, width: w, height: 44)
        let bottom = (memory.isHidden ? card : memory).frame.minY - 12
        let rows = max(1, (graphs.count + columns - 1) / columns)
        let dx = (w + 8) / CGFloat(columns), dy = max(10, bottom - top + 8) / CGFloat(rows)
        for (i, view) in graphs.enumerated() {
            view.frame = NSRect(x: 18 + dx * CGFloat(i % columns), y: top + dy * CGFloat(i / columns),
                                width: max(1, dx - 8), height: max(1, dy - 8)).integral
        }
    }
}

final class PerformanceWindowController: NSWindowController, NSWindowDelegate {
    private let sidebar = NSScrollView()
    private let sidebarContent = FlippedView()
    private var detail = PerformanceDetail()
    private var items: [PerformanceSection: SidebarItem] = [:]
    private var order: [PerformanceSection] = []
    private var selected: PerformanceSection = .cpu
    private var perCore = false
    private var snapshot: SystemSnapshot?
    private var worker: Task<PerformanceContent, Never>?
    private var dragWatcher: Task<Void, Never>?
    private var resizing = false, moving = false
    private var paused: Bool { resizing || moving }
    private var graphs: [TaskManagerGraphView] { detail.graphs + items.values.map(\.graph) }
    var visibilityChanged: ((Bool) -> Void)?
    private(set) var visible = false

    init() {
        let panel = makeWindow(L("System Information"), width: 1000, height: 680, minWidth: 820, minHeight: 500)
        super.init(window: panel)
        panel.delegate = self
        sidebar.hasVerticalScroller = true
        sidebar.autohidesScrollers = true
        sidebar.documentView = sidebarContent
        sidebar.width(240)
        rebuild()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(startResize), name: NSWindow.willStartLiveResizeNotification, object: panel)
        center.addObserver(self, selector: #selector(endResize), name: NSWindow.didEndLiveResizeNotification, object: panel)
        center.addObserver(self, selector: #selector(startMove), name: NSWindow.willMoveNotification, object: panel)
    }
    required init?(coder: NSCoder) { fatalError() }

    func rebuild() {
        let offset = sidebar.contentView.bounds.origin
        window?.title = L("System Information")
        window?.backgroundColor = palette.windowBackground.color
        sidebar.backgroundColor = palette.windowBackground2.color
        items.values.forEach { $0.removeFromSuperview() }
        items.removeAll()
        order.removeAll()
        sidebar.removeFromSuperview()
        detail = PerformanceDetail()
        detail.toggle = { [weak self] value in self?.perCore = value; self?.render() }
        let content = NSView()
        content.pin(split([sidebar, detail]))
        window?.contentView = content
        sidebar.contentView.scroll(to: offset)
        setMenu()
        render()
    }

    func open() {
        if !visible && window?.isMiniaturized != true {
            selected = .cpu
            perCore = false
        }
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        showWindow(nil)
        show(true)
    }
    private func show(_ flag: Bool) {
        guard flag != visible else { return }
        visible = flag
        if !flag {
            worker?.cancel()
            dragWatcher?.cancel()
            resizing = false
            moving = false
            graphs.forEach { $0.paused = false }
            snapshot = nil
        }
        visibilityChanged?(flag)
    }
    func windowWillClose(_ notification: Notification) { show(false) }
    func windowDidMiniaturize(_ notification: Notification) { show(false) }
    func windowDidDeminiaturize(_ notification: Notification) { show(true) }

    private func setMenu() {
        let menu = NSMenu()
        let toggle = ActionItem(L("Show aggregate sections")) { AppSettings.shared.sysInfoShowAggregateSections.toggle() }
        toggle.state = AppSettings.shared.sysInfoShowAggregateSections ? .on : .off
        menu.addItem(toggle)
        sidebarContent.menu = menu
        sidebar.menu = menu
        items.values.forEach { $0.menu = menu }
    }
    func aggregatesChanged() { setMenu(); render() }

    @objc private func startResize() { resizing = true; pause() }
    @objc private func endResize() { resizing = false; resume() }
    @objc private func startMove() {
        moving = true
        pause()
        dragWatcher?.cancel()
        dragWatcher = Task { [weak self] in
            while NSEvent.pressedMouseButtons & 1 != 0 {
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            }
            self?.moving = false
            self?.resume()
        }
    }
    private func pause() {
        worker?.cancel()
        graphs.forEach { $0.paused = true }
    }
    private func resume() {
        guard !paused, visible else { return }
        render()
    }

    func update(_ sample: SystemSnapshot) {
        guard visible else { return }
        snapshot = sample
        render()
    }
    private func render() {
        guard visible, !paused, let snapshot else { return }
        worker?.cancel()
        let aggregates = AppSettings.shared.sysInfoShowAggregateSections
        let task = Task.detached(priority: .userInitiated) { [selected, perCore] in
            PerformanceContent(snapshot: snapshot, selected: selected, perCore: perCore, aggregates: aggregates)
        }
        worker = task
        Task { [weak self] in
            let content = await task.value
            guard let self, !task.isCancelled, visible, !paused else { return }
            selected = content.selection
            let next = content.rows.map(\.id)
            if next != order {
                order = next
                for id in items.keys.filter({ !next.contains($0) }) { items.removeValue(forKey: id)?.removeFromSuperview() }
                sidebarContent.frame.size = NSSize(width: 240, height: 70 * next.count)
                for (i, id) in next.enumerated() {
                    let view = items[id] ?? SidebarItem(frame: .zero)
                    view.frame = NSRect(x: 0, y: 70 * i, width: 240, height: 70)
                    view.menu = sidebarContent.menu
                    view.select = { [weak self] in self?.selected = id; self?.render() }
                    if items[id] == nil { sidebarContent.addSubview(view); items[id] = view }
                }
            }
            for row in content.rows {
                items[row.id]?.update(row, selected: row.id == selected)
            }
            detail.update(content, perCore: perCore)
            graphs.forEach { $0.paused = false }
        }
    }
}

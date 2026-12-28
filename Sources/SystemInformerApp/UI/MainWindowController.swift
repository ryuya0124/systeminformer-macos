import AppKit

extension MonitorTab {
    static let topRow: [Self] = [.startupApps, .devices]
    static let bottomRow: [Self] = [.processes, .services, .network, .disk, .firewall, .appHistory, .ssdWrites]
    var titleKey: String {
        switch self {
        case .startupApps: "Startup Apps"
        case .devices: "Devices"
        case .processes: "Processes"
        case .services: "Services"
        case .network: "Network"
        case .disk: "Disk"
        case .firewall: "Firewall"
        case .appHistory: "App history"
        case .ssdWrites: "SSD Writes"
        }
    }
}

final class MainWindowController: NSWindowController, NSWindowDelegate, NSSearchFieldDelegate {
    private let engine: SystemMonitorEngine
    private(set) var content = NSView()
    private var host = NSView()
    private var tabs: [MonitorTab: ActionButton] = [:]
    private var panes: [MonitorTab: MonitorPane] = [:]
    private var query = NSSearchField()
    private var search = SearchFilter()
    private var status = label()
    private var identity = ""
    private var helperState = HelperState.checking
    private var helperButtons: [ActionButton] = []
    private(set) var current = MonitorTab.processes
    private(set) var visible = false
    var visibleTab: MonitorTab? { visible ? current : nil }
    var visibilityChanged: (() -> Void)?
    var openOptions: (() -> Void)?
    var openFind: (() -> Void)?
    var openPerformance: (() -> Void)?
    var openProperties: ((ProcessEntry) -> Void)?
    var checkHelper: (() -> Void)?

    convenience init(engine: SystemMonitorEngine) {
        self.init(engine: engine, panel: makeWindow("System Informer", width: 1150, height: 740,
                                                    minWidth: 930, minHeight: 440))
    }

    init(engine: SystemMonitorEngine, panel: NSWindow?) {
        self.engine = engine
        super.init(window: panel)
        panel?.delegate = self
        rebuild()
        Task { [weak self] in
            let text = await Task.detached(priority: .utility) {
                "[\(ProcessInfo.processInfo.hostName)\\\(NSUserName())]"
            }.value
            self?.identity = text
            self?.updateTitle()
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    private func updateTitle() {
        window?.title = "System Informer " + identity + (helperState == .connected ? " (Administrator)" : "")
    }
    func updateHelper(_ value: HelperState) {
        helperState = value
        for (index, button) in helperButtons.enumerated() {
            button.title = (index == 0 ? "" : L("Privileged helper") + " · ") + value.text
            button.state = value == .connected ? .on : .off
            button.invalidateIntrinsicContentSize()
            button.toolTip = L("Privileged helper") + " · " + value.text
        }
        updateTitle()
    }

    func rebuild() {
        panes[current]?.setActive(false)
        panes.removeAll()
        tabs.removeAll()
        host = NSView()
        status = label("", size: 11)
        status.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        content = NSView()
        window?.backgroundColor = palette.windowBackground.color
        let refresh = ActionButton(L("Refresh"), symbol: "arrow.clockwise") { [weak self] in self?.refresh() }
        let options = ActionButton(L("Options"), symbol: "gearshape") { [weak self] in self?.openOptions?() }
        let find = ActionButton(L("Find handles or files"), symbol: "doc.text.magnifyingglass") { [weak self] in self?.openFind?() }
        let info = ActionButton(L("System Information"), symbol: "chart.xyaxis.line") { [weak self] in self?.openPerformance?() }
        info.toolTip = L("System Information") + " (⌘I)"
        helperButtons = [ActionButton("", symbol: "lock.shield") { [weak self] in self?.openOptions?() },
                         ActionButton("") { [weak self] in self?.openOptions?() }]
        helperButtons[0].isPill = true
        updateHelper(helperState)
        query = NSSearchField()
        query.stringValue = search.text
        query.delegate = self
        query.sendsSearchStringImmediately = true
        query.widthAnchor.constraint(greaterThanOrEqualToConstant: 195).isActive = true
        let sensitive = ActionButton("Aa", toggle: true) { [weak self] in
            self?.search.caseSensitive.toggle()
            self?.applySearch()
        }
        let regex = ActionButton(".*", toggle: true) { [weak self] in
            self?.search.regularExpression.toggle()
            self?.applySearch()
        }
        sensitive.toolTip = L("Case sensitive")
        regex.toolTip = L("Regular expression")
        sensitive.state = search.caseSensitive ? .on : .off
        regex.state = search.regularExpression ? .on : .off
        let toolbar = horizontal([refresh, options, find, info, helperButtons[0], query, sensitive, regex], spacing: 4, inset: 6)
        let footer = horizontal([status, spacer(), helperButtons[1]], spacing: 3, inset: 3)
        toolbar.paint(palette.windowBackground2)
        footer.paint(palette.windowBackground2)
        content.pin(vertical([toolbar, tabRow(MonitorTab.topRow), tabRow(MonitorTab.bottomRow), host, footer], spacing: 1))
        window?.contentView = content
        select(current)
    }

    private func tabRow(_ row: [MonitorTab]) -> NSStackView {
        let buttons = row.map { tab in
            let button = ActionButton(L(tab.titleKey)) { [weak self] in self?.select(tab) }
            button.isTab = true
            button.setAccessibilityRole(.radioButton)
            button.toolTip = L(tab.titleKey)
            tabs[tab] = button
            return button
        }
        let stack = horizontal(buttons, spacing: 1)
        stack.distribution = .fillEqually
        return stack
    }
    private func create(_ tab: MonitorTab) -> MonitorPane {
        switch tab {
        case .processes:
            let pane = ProcessesTabView(engine: engine)
            pane.showProperties = { [weak self] item in self?.openProperties?(item) }
            return pane
        case .services: return ServicesTabView(engine: engine)
        case .network: return NetworkTabView(engine: engine)
        case .disk: return DiskTabView(engine: engine)
        case .firewall: return FirewallTabView(engine: engine)
        case .appHistory: return AppHistoryTabView(engine: engine)
        case .ssdWrites: return SsdWritesTabView(engine: engine)
        case .devices: return DevicesTabView(engine: engine)
        case .startupApps: return StartupAppsTabView(engine: engine)
        }
    }
    func select(_ tab: MonitorTab) {
        if current == tab, panes[tab] != nil { return }
        panes[current]?.setActive(false)
        panes[current]?.removeFromSuperview()
        current = tab
        for (id, button) in tabs {
            button.selectedTab = id == tab
            button.setAccessibilityValue(id == tab)
        }
        query.placeholderString = tab == .processes
            ? L("Search Processes (Ctrl+K)").replacingOccurrences(of: "Ctrl+K", with: "⌘K")
            : L(tab.titleKey) + " · " + L("Find") + " (⌘K)"
        let pane = panes[tab] ?? create(tab)
        panes[tab] = pane
        host.pin(pane)
        applySearch()
        pane.setActive(visible)
        if visible { visibilityChanged?() }
    }

    func controlTextDidChange(_ obj: Notification) {
        search.text = query.stringValue
        applySearch()
    }
    private func applySearch() {
        let invalid = search.regularExpression && (try? NSRegularExpression(pattern: search.text)) == nil && !search.text.isEmpty
        query.textColor = invalid ? .systemRed : palette.textPrimary.color
        panes[current]?.filter = search
    }
    func focusSearch() { open(); window?.makeFirstResponder(query) }
    func refresh() {
        if visible { panes[current]?.refresh() }
        checkHelper?()
        Task { await engine.refresh() }
    }

    func update(_ sample: SystemSnapshot) {
        guard visible else { return }
        let m = sample.performance.memory
        func usage(_ value: UInt64) -> String { Formatters.gigabytes(value) + " (" + Formatters.share(value, m.total) + ")" }
        status.stringValue = [L("CPU usage: ") + Formatters.percent(sample.performance.cpu.usage),
                              L("Physical memory: ") + usage(m.used), L("Free memory: ") + usage(m.free)].joined(separator: "    ")
        status.toolTip = sample.storageError ?? status.stringValue
        panes[current]?.update(sample)
    }
    func open() {
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        if let window, window.frame.width < 930 {
            window.setContentSize(NSSize(width: 1150, height: 740))
            window.center()
        }
        showWindow(nil)
        setVisible(true)
        NSApp.activate()
    }
    private func setVisible(_ flag: Bool) {
        guard visible != flag else { return }
        visible = flag
        panes[current]?.setActive(flag)
        visibilityChanged?()
    }
    func suspendUpdates(_ suspended: Bool) {
        panes[current]?.setActive(visible && !suspended)
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if AppSettings.shared.hideOnClose {
            sender.orderOut(nil)
            setVisible(false)
            return false
        }
        return true
    }
    func windowWillClose(_ notification: Notification) { setVisible(false) }
    func windowDidMiniaturize(_ notification: Notification) { setVisible(false) }
    func windowDidDeminiaturize(_ notification: Notification) { setVisible(true) }
}

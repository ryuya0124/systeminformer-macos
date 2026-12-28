import AppKit

final class DevicesTabView: MonitorPane {
    private let category = NSPopUpButton()
    private var categories: [String] = []
    private let list = DataTable([("Category", 105), ("Name", 260), ("Driver", 230)])
    private var devices: [DeviceEntry] = []
    private let details = DataTable([("Properties", 126), ("Value", 205)])
    private var displayed: DeviceEntry?

    override init(engine: SystemMonitorEngine) {
        super.init(engine: engine)
        category.target = self
        category.action = #selector(filterChanged)
        list.onSelection = { [weak self] in self?.showProperties() }
        let properties = GroupBox(L("Properties"), details).width(365)
        let panes = split([list, properties])
        panes.spacing = 10
        pin(vertical([horizontal([label(L("Category")), category.width(185), spacer()]), panes]), inset: 8)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func filterChanged() { render() }
    override func update(_ sample: SystemSnapshot) {
        guard active else { return }
        if devices == sample.devices && category.numberOfItems > 0 {
            if displayed == nil, list.selectedID != nil { showProperties() }
            return
        }
        devices = sample.devices
        let previous = category.titleOfSelectedItem
        categories = Array(Set(devices.map(\.category))).sorted()
        category.removeAllItems()
        category.addItems(withTitles: [L("All")] + categories)
        if let previous, categories.contains(previous) { category.selectItem(withTitle: previous) }
        render()
    }
    override func render() {
        let matches = filter.predicate()
        let selected = category.indexOfSelectedItem > 0 ? category.titleOfSelectedItem : nil
        list.update(devices.compactMap { item in
            guard selected == nil || item.category == selected,
                  [item.name, item.driver, item.category, item.path].contains(where: matches) else { return nil }
            return TableRow(String(item.id), [item.category, item.name, item.driver])
        })
        if list.selectedID == nil, !list.rows.isEmpty { list.table.selectRowIndexes([0], byExtendingSelection: false) }
        showProperties()
    }
    override func setActive(_ value: Bool) {
        super.setActive(value)
        if !value { displayed = nil }
    }
    private func showProperties() {
        guard active else { return }
        let item = devices.first(where: { String($0.id) == list.selectedID })
        guard displayed != item else { return }
        job?.cancel()
        displayed = item
        guard let item else { details.update([]); return }
        let base = [("Name", item.name), ("Category", item.category), ("Driver", item.driver),
                    ("IORegistry ID", "0x" + String(item.id, radix: 16)), ("Path", item.path)]
            .map { TableRow($0.0, [L($0.0), $0.1]) }
        details.update(base)
        job = Task { [weak self] in
            let properties = await DevicePropertyProvider.read(id: item.id)
            guard !Task.isCancelled else { return }
            self?.details.update(base + properties.map { TableRow($0.0, [$0.0, $0.1]) })
        }
    }
}

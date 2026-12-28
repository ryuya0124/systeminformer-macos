import AppKit

struct WriteSummary: Sendable {
    let days: [TableRow]
    let ranking: [TableRow]

    init(records: [SsdDailyRecord], disk: String?, day: String?, filter: SearchFilter) {
        var totals: [String: (online: UInt64, offline: UInt64)] = [:]
        var apps: [String: UInt64] = [:]
        let matches = filter.predicate()
        for row in records {
            if row.kind == .process {
                guard day == nil || day == row.day else { continue }
                let name = AppHistoryStore.applicationName(for: row.name)
                apps[name, default: 0] &+= row.bytes
            } else if disk == nil || disk == row.name {
                if row.kind == .offline { totals[row.day, default: (0, 0)].offline &+= row.bytes }
                else { totals[row.day, default: (0, 0)].online &+= row.bytes }
            }
        }
        days = totals.keys.sorted(by: >).compactMap { key in
            guard let data = totals[key] else { return nil }
            return TableRow(key, [key, Formatters.bytes(data.online), Formatters.bytes(data.offline),
                                  Formatters.bytes(data.online &+ data.offline)])
        }
        ranking = apps.filter { matches($0.key) }.sorted { $0.value > $1.value }.enumerated().map { index, app in
            TableRow(app.key, [String(index + 1), app.key, Formatters.bytes(app.value)])
        }
    }
}

final class SsdWritesTabView: MonitorPane {
    private let picker = NSPopUpButton()
    private let daily = DataTable([("Date", 180), ("Disk write bytes", 225), ("Offline writes", 240), ("Total", 190)])
    private let apps = DataTable([("#", 65), ("Application", 610), ("Disk write bytes", 205)])
    private let notice = label("", secondary: true)
    private var ids: [String] = []

    override init(engine: SystemMonitorEngine) {
        super.init(engine: engine)
        picker.target = self
        picker.action = #selector(diskChanged)
        daily.onSelection = { [weak self] in self?.render() }
        let save = ActionButton(L("Save now")) { [weak self] in
            Task {
                do { try await engine.saveNow(); self?.notice.stringValue = L("Saved") }
                catch { showError(error.localizedDescription, window: self?.window) }
            }
        }
        let open = ActionButton(L("Open log folder")) { [weak self] in
            Task {
                do { NSWorkspace.shared.open(try await engine.createLogDirectory()) }
                catch { showError(error.localizedDescription, window: self?.window) }
            }
        }
        let bar = horizontal([picker.width(260), save, open, spacer(), notice])
        let all = ActionButton(L("All dates")) { [weak self] in self?.daily.table.deselectAll(nil) }
        pin(vertical([bar, daily.height(175), horizontal([label(L("Application") + " · " + L("All disks"),
            bold: true), spacer(), all]), apps]), inset: 8)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func diskChanged() { render() }
    private var selectedDisk: String? {
        let index = picker.indexOfSelectedItem - 1
        return ids.indices.contains(index) ? ids[index] : nil
    }
    override func render() {
        guard let snapshot else { return }
        let disks = snapshot.performance.disks.filter(\.solidState)
        let current = disks.map(\.id)
        if current != ids || picker.numberOfItems == 0 {
            let old = selectedDisk
            ids = current
            picker.removeAllItems()
            picker.addItems(withTitles: [L("All disks")] + disks.map { $0.bsd + "  " + $0.model })
            if let old, let index = ids.firstIndex(of: old) { picker.selectItem(at: index + 1) }
        }
        if let error = snapshot.storageError { notice.stringValue = error }
        job?.cancel()
        let task = Task.detached(priority: .utility) { [filter, disk = selectedDisk, day = daily.selectedID] in
            WriteSummary(records: snapshot.ssdWrites, disk: disk, day: day, filter: filter)
        }
        job = Task { [weak self] in
            let result = await task.value
            guard !Task.isCancelled else { return }
            self?.daily.update(result.days)
            if !Task.isCancelled { self?.apps.update(result.ranking) }
        }
    }
}

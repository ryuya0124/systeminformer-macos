import AppKit

final class DiskTabView: MonitorPane {
    private let disks = DataTable([("Disk", 90), ("Model", 260), ("Capacity", 120), ("Read rate", 125),
                                   ("Write rate", 125), ("IOPS", 85), ("Active time", 110)])
    private let list = DataTable([("Process", 260), ("PID", 75), ("Read rate", 145), ("Write rate", 145),
                                  ("Disk read bytes", 145), ("Disk write bytes", 145)])
    override init(engine: SystemMonitorEngine) {
        super.init(engine: engine)
        pin(vertical([disks.height(118), list], spacing: 3))
    }
    required init?(coder: NSCoder) { fatalError() }

    override func render() {
        guard let snapshot else { return }
        disks.update(snapshot.performance.disks.map { d in
            TableRow(d.id, [d.bsd, d.model, Formatters.bytes(d.size), Formatters.rate(d.readPerSecond),
                            Formatters.rate(d.writePerSecond), d.iops.map { String(format: "%.1f", $0) } ?? "—",
                            d.activePercent.map(Formatters.percent) ?? "—"])
        })
        job?.cancel()
        let task = Task.detached(priority: .utility) { [filter] in
            let matches = filter.predicate()
            return snapshot.processes.filter {
                $0.readBytes != nil && (matches($0.name) || matches(String($0.pid)) || matches($0.path))
            }.sorted { $0.ioRate > $1.ioRate }.map { p in
                TableRow(p.id.key, [p.name, String(p.pid), Formatters.rate(p.readPerSecond),
                                    Formatters.rate(p.writePerSecond), p.readBytes.map(Formatters.bytes) ?? "—",
                                    p.writtenBytes.map(Formatters.bytes) ?? "—"])
            }
        }
        job = Task { [weak self] in
            let rows = await task.value
            if !Task.isCancelled { self?.list.update(rows) }
        }
    }
}

extension ProcessEntry {
    var ioRate: Double { readPerSecond + writePerSecond }
}

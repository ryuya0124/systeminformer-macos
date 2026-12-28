import AppKit

final class AppHistoryTabView: MonitorPane {
    private let list = DataTable([("Application", 345), ("CPU time", 145), ("Disk write bytes", 175),
                                  ("Receive bytes", 145), ("Send bytes", 145)])
    private let note = label("", secondary: true)
    override init(engine: SystemMonitorEngine) {
        super.init(engine: engine)
        let reset = ActionButton(L("Reset")) { [weak self] in
            confirm(L("App history") + " · " + L("Reset") + "?", in: self?.window) {
                Task {
                    do { try await engine.resetAppHistory(); await engine.refresh() }
                    catch { showError(error.localizedDescription, window: self?.window) }
                }
            }
        }
        pin(vertical([horizontal([reset, spacer(), note], inset: 5), list], spacing: 0))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func render() {
        guard let snapshot else { return }
        let available = snapshot.appTrafficAvailable
        note.stringValue = snapshot.storageError ?? (available ? "" : L("Network") + " · " + L("Unavailable"))
        job?.cancel()
        let task = Task.detached(priority: .utility) { [filter] in
            let matches = filter.predicate()
            return snapshot.appHistory.filter { matches($0.application) }.sorted { $0.cpuNs > $1.cpuNs }.map { app in
                TableRow(app.application, [app.application, Formatters.uptime(Double(app.cpuNs) / 1e9),
                    Formatters.bytes(app.writtenBytes), available || app.receivedBytes > 0 ? Formatters.bytes(app.receivedBytes) : "—",
                    available || app.sentBytes > 0 ? Formatters.bytes(app.sentBytes) : "—"])
            }
        }
        job = Task { [weak self] in
            let rows = await task.value
            if !Task.isCancelled { self?.list.update(rows) }
        }
    }
}

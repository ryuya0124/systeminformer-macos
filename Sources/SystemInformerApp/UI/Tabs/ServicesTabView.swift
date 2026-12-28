import AppKit

final class ServicesTabView: MonitorPane {
    private let provider = LaunchdAndStartupProvider()
    private let list = DataTable([("Label", 320), ("State", 105), ("PID", 70), ("Domain", 110), ("Path", 410)])
    private var entries: [ServiceEntry] = []
    private let count = label("", secondary: true)

    override init(engine: SystemMonitorEngine) {
        super.init(engine: engine)
        let buttons = [("Start", ServiceAction.start), ("Stop", .stop), ("Restart", .restart)].map { text, action in
            ActionButton(L(text)) { [weak self] in self?.perform(action, title: L(text)) }
        }
        pin(vertical([horizontal(buttons + [spacer(), count], inset: 5), list], spacing: 0))
    }
    required init?(coder: NSCoder) { fatalError() }

    override func refresh() {
        job?.cancel()
        count.stringValue = "…"
        job = Task { [weak self, provider] in
            let result = await provider.services()
            guard let self, !Task.isCancelled else { return }
            entries = result
            render()
        }
    }
    private func key(_ item: ServiceEntry) -> String { "\(item.domain)/\(item.label)" }
    private func perform(_ action: ServiceAction, title: String) {
        guard let item = entries.first(where: { key($0) == list.selectedID }) else { NSSound.beep(); return }
        confirm("\(title) · \(key(item))", in: window) { [weak self, provider] in
            Task { self?.report(await provider.control(item, action: action)) }
        }
    }
    override func render() {
        let matches = filter.predicate()
        list.update(entries.compactMap { item in
            let status = item.pid != nil ? "Running" : !item.enabled ? "Disabled" : item.loaded ? "Waiting" : "Stopped"
            let fields = [item.label, L(status), item.pid.map(String.init) ?? "—",
                          item.domain == .user ? "gui/\(getuid())" : "system", item.plist?.path ?? "—"]
            return fields.contains(where: matches) ? TableRow(key(item), fields) : nil
        })
        count.stringValue = "\(list.rows.count) / \(entries.count)"
    }
    override func update(_ sample: SystemSnapshot) {}
}

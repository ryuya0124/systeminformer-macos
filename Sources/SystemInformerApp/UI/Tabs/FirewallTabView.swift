import AppKit

final class FirewallTabView: MonitorPane {
    private let application = label("…", size: 16, bold: true)
    private let packetFilter = label("…", size: 16, bold: true)
    private let list = DataTable([("Application", 265), ("Status", 240), ("Path", 520)])
    private var rules: [TableRow] = []
    private let message = label("", secondary: true)

    override init(engine: SystemMonitorEngine) {
        super.init(engine: engine)
        let cards = split([GroupBox("Application Firewall · socketfilterfw", application), GroupBox("pf", packetFilter)], equal: true)
        cards.spacing = 10
        pin(vertical([cards, message, list]), inset: 10)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func refresh() {
        job?.cancel()
        job = Task { [weak self] in
            async let state = FirewallProvider.fetch()
            let rows = await Task.detached(priority: .utility) {
                SystemCommand.run("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--listapps"]).output.map(Self.parse)
            }.value
            let status = await state
            guard let self, !Task.isCancelled else { return }
            @MainActor func show(_ field: NSTextField, _ enabled: Bool?, _ raw: String?) {
                field.stringValue = L(enabled.map { $0 ? "Enabled" : "Disabled" } ?? "Unavailable")
                field.toolTip = raw
                field.textColor = (enabled == true ? palette.graphDiskPrimary : palette.textSecondary).color
            }
            show(application, status.applicationEnabled, status.application)
            show(packetFilter, status.packetFilterEnabled, status.packetFilter)
            rules = rows ?? []
            message.stringValue = L("Application") + " · " + (rows.map { String($0.count) } ?? L("Unavailable"))
            render()
        }
    }

    nonisolated static func parse(_ text: String) -> [TableRow] {
        var result: [TableRow] = []
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2, Int(parts[0].trimmingCharacters(in: .whitespaces)) != nil {
                let path = parts[1].trimmingCharacters(in: .whitespaces)
                result.append(TableRow(path, [(path as NSString).lastPathComponent, "—", path]))
            } else if let last = result.last, line.contains("(") {
                let rule = line.trimmingCharacters(in: CharacterSet(charactersIn: " \t()"))
                result[result.count - 1] = TableRow(last.id, [last.values[0], rule, last.id])
            }
        }
        return result
    }
    override func render() {
        let matches = filter.predicate()
        list.update(rules.filter { $0.values.contains(where: matches) })
    }
    override func update(_ sample: SystemSnapshot) {}
}

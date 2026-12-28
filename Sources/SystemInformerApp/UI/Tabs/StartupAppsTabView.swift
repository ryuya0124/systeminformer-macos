import AppKit

final class StartupAppsTabView: MonitorPane {
    private let provider = LaunchdAndStartupProvider()
    private let list = DataTable([("Name", 315), ("Type", 145), ("Status", 100), ("Path", 450)])
    private let status = label("", secondary: true)
    private var entries: [StartupEntry] = []
    private var disabled: [String: StartupEntry] = [:]
    private lazy var toggle = ActionButton(L("Enable")) { [weak self] in self?.change() }
    private var selected: StartupEntry? { entries.first { key($0) == list.selectedID } }

    override init(engine: SystemMonitorEngine) {
        super.init(engine: engine)
        let reveal = ActionButton(L("Show in Finder")) { [weak self] in
            if let url = self?.selected?.url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
        list.onSelection = { [weak self] in self?.updateButton() }
        pin(vertical([horizontal([toggle, reveal, spacer(), status], inset: 5), list], spacing: 0))
        updateButton()
    }
    required init?(coder: NSCoder) { fatalError() }
    private func updateButton() {
        toggle.title = L(selected?.enabled == true ? "Disable" : "Enable")
        toggle.isEnabled = selected != nil
    }
    private func key(_ item: StartupEntry) -> String { item.url?.path ?? item.name }

    override func refresh() {
        job?.cancel()
        status.stringValue = "…"
        job = Task { [weak self, provider] in
            let services = await provider.services()
            guard !Task.isCancelled else { return }
            var result: [StartupEntry]
            var note = ""
            do { result = try await provider.startupItems(services: services) }
            catch {
                result = (try? await provider.startupItems(services: services, includeLoginItems: false)) ?? []
                note = L("Login items") + " · " + error.localizedDescription
            }
            guard let self, !Task.isCancelled else { return }
            for item in result { disabled[key(item)] = nil }
            entries = result + disabled.values
            status.stringValue = note
            render()
        }
    }
    private func change() {
        guard let item = selected else { return }
        let action: ServiceAction = item.enabled ? .disable : .enable
        confirm(L(item.enabled ? "Disable" : "Enable") + " · " + item.name, in: window) { [weak self] in
            guard let self else { return }
            Task {
                do {
                    let code = try await self.provider.control(item, action: action)
                    if code == 0, case .loginItem = item.source {
                        self.disabled[self.key(item)] = item.enabled
                            ? StartupEntry(name: item.name, url: item.url, enabled: false, source: .loginItem) : nil
                    }
                    self.report(code)
                } catch { showError(error.localizedDescription, window: self.window) }
            }
        }
    }
    override func render() {
        let matches = filter.predicate()
        list.update(entries.compactMap { item in
            let type: String
            switch item.source {
            case .service(let entry): type = entry.domain == .system ? "LaunchDaemons" : "LaunchAgents"
            default: type = L("Login items")
            }
            let fields = [item.name, type, L(item.enabled ? "Enabled" : "Disabled"), item.url?.path ?? "—"]
            return fields.contains(where: matches) ? TableRow(key(item), fields) : nil
        })
        updateButton()
    }
    override func update(_ sample: SystemSnapshot) {}
}

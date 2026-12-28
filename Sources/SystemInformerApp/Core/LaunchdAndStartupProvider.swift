import AppKit
import ServiceManagement

actor LaunchdAndStartupProvider {
    private var userDomain: String { "gui/\(getuid())" }

    // ドメインごとに一括取得し、各サービスに対するコマンドの連続起動を避ける。
    func services() -> [ServiceEntry] {
        let userLibrary = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library")
        let agents = [userLibrary.appendingPathComponent("LaunchAgents"),
                      URL(fileURLWithPath: "/Library/LaunchAgents"),
                      URL(fileURLWithPath: "/System/Library/LaunchAgents")]
        let daemons = [URL(fileURLWithPath: "/Library/LaunchDaemons"),
                       URL(fileURLWithPath: "/System/Library/LaunchDaemons")]
        return inventory(.user, roots: agents) + inventory(.system, roots: daemons)
    }

    private func inventory(_ domain: ServiceEntry.Domain, roots: [URL]) -> [ServiceEntry] {
        let target = domain == .system ? "system" : userDomain
        let status = SystemCommand.run("/bin/launchctl", ["print", target]).output ?? ""
        let overrides = SystemCommand.run("/bin/launchctl", ["print-disabled", target]).output ?? ""
        var loaded: [String: Int32] = [:]
        var enabled: [String: Bool] = [:]
        var reading = false
        for line in status.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            if !reading { reading = text == "services = {"; continue }
            if text == "}" { break }
            let parts = text.split(maxSplits: 2, whereSeparator: { $0.isWhitespace })
            if parts.count == 3, let pid = Int32(parts[0]) { loaded[String(parts[2])] = pid }
        }
        for line in overrides.split(separator: "\n") {
            let pair = line.components(separatedBy: " => ")
            guard pair.count == 2 else { continue }
            let label = pair[0].trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\"")))
            let state = pair[1].trimmingCharacters(in: .whitespaces)
            if ["enabled", "disabled"].contains(state) { enabled[label] = state == "enabled" }
        }
        var entries: [String: ServiceEntry] = [:]
        for root in roots {
            let files = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            for file in files ?? [] where file.pathExtension == "plist" {
                guard let data = try? Data(contentsOf: file, options: .mappedIfSafe),
                      let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                      let label = info["Label"] as? String, entries[label] == nil else { continue }
                let active = enabled[label] ?? !(info["Disabled"] as? Bool ?? false)
                let pid = loaded[label] ?? 0
                entries[label] = ServiceEntry(domain: domain, label: label, plist: file, pid: pid > 0 ? pid : nil,
                                              enabled: active, loaded: loaded[label] != nil)
            }
        }
        for (label, pid) in loaded where entries[label] == nil && !label.hasPrefix("application.") {
            entries[label] = ServiceEntry(domain: domain, label: label, plist: nil, pid: pid > 0 ? pid : nil,
                                          enabled: enabled[label] ?? true, loaded: true)
        }
        return entries.values.sorted { $0.label < $1.label }
    }

    func control(_ entry: ServiceEntry, action: ServiceAction) async -> Int32 {
        if entry.domain == .system {
            return await PrivilegedHelperManager.shared.controlSystemService(entry.label, action: action)
        }
        guard let arguments = action.arguments(label: entry.label, domain: userDomain) else { return EINVAL }
        return SystemCommand.run("/bin/launchctl", arguments).code
    }

    // 他アプリのログイン項目は利用者が一覧を要求したときにだけ System Events へ問い合わせる。
    private struct LoginItem: Decodable {
        let name, path: String
    }

    func startupItems(services: [ServiceEntry], includeLoginItems: Bool = true) throws -> [StartupEntry] {
        var result = services.compactMap { service -> StartupEntry? in
            guard let file = service.plist else { return nil }
            return StartupEntry(name: service.label, url: file, enabled: service.enabled, source: .service(service))
        }
        result.append(StartupEntry(name: "System Informer", url: Bundle.main.bundleURL,
                                   enabled: SMAppService.mainApp.status == .enabled, source: .mainApp))
        if includeLoginItems {
            let script = """
            JSON.stringify(Application('System Events').loginItems().map(item => ({
                name: item.name(), path: item.path() || ''
            })))
            """
            let query = SystemCommand.run("/usr/bin/osascript", ["-l", "JavaScript", "-e", script])
            guard let text = query.output else { throw CocoaError(.fileReadNoPermission) }
            let items = try JSONDecoder().decode([LoginItem].self, from: Data(text.utf8))
            for item in items where !item.path.isEmpty && item.path != Bundle.main.bundlePath {
                result.append(StartupEntry(name: item.name, url: URL(fileURLWithPath: item.path),
                                           enabled: true, source: .loginItem))
            }
        }
        return result
    }

    func control(_ entry: StartupEntry, action: ServiceAction) async throws -> Int32 {
        if case let .service(service) = entry.source { return await control(service, action: action) }
        guard let url = entry.url, url.isFileURL else { return EINVAL }
        switch action {
        case .restart: return EINVAL
        case .start:
            guard url.pathExtension == "app" else { return EINVAL }
            return await MainActor.run { NSWorkspace.shared.open(url) ? 0 : EIO }
        case .stop:
            return await MainActor.run {
                guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL == url })
                else { return ESRCH }
                return app.terminate() ? 0 : EPERM
            }
        case .enable, .disable:
            if case .mainApp = entry.source {
                if action == .enable { try SMAppService.mainApp.register() }
                else { try await SMAppService.mainApp.unregister() }
                return 0
            }
            // 項目のパスは常に引数として渡し、スクリプト本文へ展開しない。
            let script = """
            function run(argv) {
                const events = Application('System Events')
                const found = events.loginItems().filter(item => item.path() === argv[1])
                if (argv[0] === 'enable') {
                    if (!found.length) events.loginItems.push(events.LoginItem({path: argv[1], hidden: false}))
                } else {
                    found.forEach(item => events.delete(item))
                }
            }
            """
            return SystemCommand.run("/usr/bin/osascript",
                                     ["-l", "JavaScript", "-e", script, action.rawValue, url.path]).code
        }
    }
}

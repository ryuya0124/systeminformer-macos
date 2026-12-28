import Foundation

enum FirewallProvider {
    static func fetch() async -> FirewallStatus {
        if let status = await PrivilegedHelperManager.shared.firewall() { return status }
        return await Task.detached(priority: .utility) {
            let result = SystemCommand.firewall()
            return FirewallStatus(application: result.0, packetFilter: result.1)
        }.value
    }
}

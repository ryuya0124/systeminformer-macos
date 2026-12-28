import Foundation
import Security

private final class HelperService: NSObject, SystemInformerHelperProtocol, NSXPCListenerDelegate {
    private let requirement: PeerIdentity

    init?(executable: URL) {
        let contents = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let app = contents.deletingLastPathComponent()
        guard let rule = PeerIdentity.requirement(identifier: applicationIdentifier, localPeer: app) else { return nil }
        requirement = rule
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        // 開発署名では別の実効ユーザーへの権限移譲を許可しない。
        if requirement.requiresSameUser, connection.effectiveUserIdentifier != geteuid() { return false }
        connection.setCodeSigningRequirement(requirement.rule)
        connection.exportedInterface = NSXPCInterface(with: SystemInformerHelperProtocol.self)
        connection.exportedObject = self
        connection.resume()
        return true
    }

    func ping(withReply reply: @escaping (Bool) -> Void) { reply(true) }

    func fetchPrivilegedProcessDetails(_ pid: Int32, withReply reply: @escaping (Data?) -> Void) {
        guard let details = ProcessDetails.read(pid) else { reply(nil); return }
        reply(try? JSONEncoder().encode(details))
    }

    func sendSignal(_ pid: Int32, startMicros: UInt64, signal: Int32, withReply reply: @escaping (Int32) -> Void) {
        guard ProcessDetails.read(pid)?.startMicros == startMicros else { reply(ESRCH); return }
        reply(ProcessControl.signal(pid, signal))
    }

    func setProcessPriority(_ pid: Int32, startMicros: UInt64, priority: Int32, withReply reply: @escaping (Int32) -> Void) {
        guard ProcessDetails.read(pid)?.startMicros == startMicros else { reply(ESRCH); return }
        reply(ProcessControl.priority(pid, priority))
    }

    func controlLaunchdService(_ label: String, action: String, withReply reply: @escaping (Int32) -> Void) {
        guard label != helperServiceName, !label.hasPrefix("com.apple."),
              let operation = ServiceAction(rawValue: action),
              let args = operation.arguments(label: label, domain: "system") else { reply(EINVAL); return }
        reply(SystemCommand.run("/bin/launchctl", args).code)
    }

    func fetchFirewallStatus(withReply reply: @escaping (String?, String?) -> Void) {
        let result = SystemCommand.firewall()
        reply(result.0, result.1)
    }

    func fetchNvmeSmartBytesWritten(_ bsd: String, withReply reply: @escaping (NSNumber?) -> Void) {
        guard (5...12).contains(bsd.utf8.count), bsd.hasPrefix("disk"),
              bsd.utf8.dropFirst(4).allSatisfy({ (48...57).contains($0) }) else { reply(nil); return }
        var bytes: UInt64 = 0
        reply(si_smart_bytes(bsd, &bytes) ? NSNumber(value: bytes) : nil)
    }
}

@main
enum HelperMain {
    static func main() {
        guard let executable = Bundle.main.executableURL, let service = HelperService(executable: executable)
        else { exit(EXIT_FAILURE) }
        let listener = NSXPCListener(machServiceName: helperServiceName)
        listener.delegate = service
        listener.resume()
        withExtendedLifetime((listener, service)) { dispatchMain() }
    }
}

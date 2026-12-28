import Foundation
import ServiceManagement

// サービスの登録状態と接続の寿命はこのアクターだけが管理する。
actor PrivilegedHelperManager {
    static let shared = PrivilegedHelperManager()
    private let service = SMAppService.daemon(plistName: helperServiceName + ".plist")
    private var connection: NSXPCConnection?
    private var generation = 0

    var status: SMAppService.Status { service.status }

    func register() throws { try service.register() }

    func unregister() async throws {
        disconnect()
        try await service.unregister()
    }

    func disconnect() {
        generation += 1
        connection?.invalidate()
        connection = nil
    }

    private func invalidate(_ token: Int) {
        if generation == token { disconnect() }
    }

    private func connect() -> NSXPCConnection? {
        guard status == .enabled else { disconnect(); return nil }
        if let connection { return connection }
        let peer = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LaunchServices/" + helperServiceName)
        guard let rule = PeerIdentity.requirement(identifier: helperServiceName, localPeer: peer) else { return nil }
        let channel = NSXPCConnection(machServiceName: helperServiceName, options: .privileged)
        channel.setCodeSigningRequirement(rule.rule)
        channel.remoteObjectInterface = NSXPCInterface(with: SystemInformerHelperProtocol.self)
        let token = generation
        let closed: @Sendable () -> Void = { [weak self] in
            Task { await self?.invalidate(token) }
        }
        channel.invalidationHandler = closed
        channel.interruptionHandler = closed
        connection = channel
        channel.resume()
        return channel
    }

    // タイムアウト、切断、通常応答の競合時も継続を一度だけ再開する。
    private final class Response<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Value?, Never>?

        init(_ continuation: CheckedContinuation<Value?, Never>) { self.continuation = continuation }

        func finish(_ result: Value?) {
            let pending = lock.withLock {
                defer { continuation = nil }
                return continuation
            }
            pending?.resume(returning: result)
        }
    }

    private func request<Value: Sendable>(
        _ call: (SystemInformerHelperProtocol, @escaping @Sendable (Value) -> Void) -> Void
    ) async -> Value? {
        guard let channel = connect() else { return nil }
        return await withCheckedContinuation { continuation in
            let response = Response(continuation)
            let proxy = channel.remoteObjectProxyWithErrorHandler { _ in response.finish(nil) }
            guard let helper = proxy as? SystemInformerHelperProtocol else { response.finish(nil); return }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 12) { response.finish(nil) }
            call(helper) { response.finish($0) }
        }
    }

    func ping() async -> Bool { await request { $0.ping(withReply: $1) } ?? false }

    func processDetails(_ pid: Int32) async -> ProcessDetails? {
        let data: Data? = await request { proxy, done in
            proxy.fetchPrivilegedProcessDetails(pid) { done($0 ?? Data()) }
        }
        if let data, let details = try? JSONDecoder().decode(ProcessDetails.self, from: data) { return details }
        return ProcessDetails.read(pid)
    }

    func sendSignal(_ id: ProcessIdentity, signal: Int32) async -> Int32 {
        let pid = id.pid
        guard ProcessDetails.read(pid)?.startMicros == id.startMicros else { return ESRCH }
        let result = ProcessControl.signal(pid, signal)
        guard result == EPERM else { return result }
        return await request { $0.sendSignal(pid, startMicros: id.startMicros, signal: signal, withReply: $1) } ?? result
    }

    func setProcessPriority(_ id: ProcessIdentity, priority: Int32) async -> Int32 {
        let pid = id.pid
        guard ProcessDetails.read(pid)?.startMicros == id.startMicros else { return ESRCH }
        let result = ProcessControl.priority(pid, priority)
        guard result == EACCES || result == EPERM else { return result }
        return await request { $0.setProcessPriority(pid, startMicros: id.startMicros, priority: priority, withReply: $1) } ?? result
    }

    func controlSystemService(_ label: String, action: ServiceAction) async -> Int32 {
        guard label != helperServiceName, !label.hasPrefix("com.apple."),
              let args = action.arguments(label: label, domain: "system") else { return EINVAL }
        if status != .enabled { return SystemCommand.run("/bin/launchctl", args).code }
        // 応答を失った場合、操作の二重実行を避ける。
        return await request { $0.controlLaunchdService(label, action: action.rawValue, withReply: $1) } ?? EIO
    }

    func firewall() async -> FirewallStatus? {
        await request { helper, done in
            helper.fetchFirewallStatus { done(FirewallStatus(application: $0, packetFilter: $1)) }
        }
    }

    func smartBytes(_ bsd: String) async -> UInt64? {
        let result: UInt64?? = await request { helper, done in
            helper.fetchNvmeSmartBytesWritten(bsd) { done($0?.uint64Value) }
        }
        return result ?? nil
    }
}

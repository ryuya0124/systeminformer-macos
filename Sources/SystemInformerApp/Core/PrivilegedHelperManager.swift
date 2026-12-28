import Foundation
import Security
import ServiceManagement

enum HelperInstallError: LocalizedError {
    case cancelled
    case missingBundledHelper
    case invalidBundledSignature
    case scriptFailed(String)

    var errorDescription: String? {
        switch self {
        case .cancelled:
            return nil
        case .missingBundledHelper:
            return "アプリ内の特権ヘルパーが見つかりません。"
        case .invalidBundledSignature:
            return "特権ヘルパーの署名検証に失敗しました。"
        case .scriptFailed(let message):
            return message
        }
    }
}

// サービスの登録状態と接続の寿命はこのアクターだけが管理する。
actor PrivilegedHelperManager {
    static let shared = PrivilegedHelperManager()
    static let installedHelperPath = "/Library/PrivilegedHelperTools/\(helperServiceName)"
    static let installedPlistPath = "/Library/LaunchDaemons/\(helperServiceName).plist"

    private let service = SMAppService.daemon(plistName: helperServiceName + ".plist")
    private var connection: NSXPCConnection?
    private var generation = 0

    // /Library/LaunchDaemons + /Library/PrivilegedHelperTools に正規インストール済みかを確認する。
    var isDaemonInstalled: Bool {
        let fm = FileManager.default
        return fm.isExecutableFile(atPath: Self.installedHelperPath)
            && fm.fileExists(atPath: Self.installedPlistPath)
    }

    var status: SMAppService.Status {
        if isDaemonInstalled { return .enabled }
        return service.status == .enabled ? .enabled : .notRegistered
    }

    // ワンクリックで管理者認証（Touch ID / パスワード）を行い、その場で LaunchDaemon を登録・起動する。
    func register() async throws {
        let bundledHelper = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Library/LaunchServices/" + helperServiceName)
        guard FileManager.default.isExecutableFile(atPath: bundledHelper.path) else {
            throw HelperInstallError.missingBundledHelper
        }
        // コピー前に同梱ヘルパーのコード署名が有効であることを検証する。
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundledHelper as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode,
              SecStaticCodeCheckValidity(staticCode, [], nil) == errSecSuccess else {
            throw HelperInstallError.invalidBundledSignature
        }

        let plistContent = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(helperServiceName)</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(Self.installedHelperPath)</string>
            </array>
            <key>MachServices</key>
            <dict>
                <key>\(helperServiceName)</key>
                <true/>
            </dict>
            <key>ProcessType</key>
            <string>Background</string>
        </dict>
        </plist>
        """
        let tempPlist = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(helperServiceName)-\(UUID().uuidString).plist")
        try plistContent.write(to: tempPlist, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tempPlist) }

        let srcHelper = shellSingleQuoted(bundledHelper.path)
        let srcPlist = shellSingleQuoted(tempPlist.path)
        let dstHelper = shellSingleQuoted(Self.installedHelperPath)
        let dstPlist = shellSingleQuoted(Self.installedPlistPath)
        let label = shellSingleQuoted("system/\(helperServiceName)")

        let shellCommand = [
            "/bin/mkdir -p /Library/PrivilegedHelperTools /Library/LaunchDaemons",
            "/bin/launchctl bootout system \(dstPlist) >/dev/null 2>&1 || true",
            "/usr/bin/install -m 544 -o root -g wheel \(srcHelper) \(dstHelper)",
            "/usr/bin/install -m 644 -o root -g wheel \(srcPlist) \(dstPlist)",
            "/bin/launchctl enable \(label) >/dev/null 2>&1 || true",
            "/bin/launchctl bootstrap system \(dstPlist)"
        ].joined(separator: " && ")

        try await runPrivilegedShell(shellCommand)

        // 以前の SMAppService 承認待ちエントリが残っている場合は併せて掃除する。
        if service.status != .notRegistered {
            try? await service.unregister()
        }
        disconnect()
    }

    // ワンクリックで管理者認証を行い、LaunchDaemon を停止・削除する。
    func unregister() async throws {
        disconnect()
        if isDaemonInstalled || FileManager.default.fileExists(atPath: Self.installedPlistPath)
            || FileManager.default.fileExists(atPath: Self.installedHelperPath) {
            let dstHelper = shellSingleQuoted(Self.installedHelperPath)
            let dstPlist = shellSingleQuoted(Self.installedPlistPath)
            let shellCommand = [
                "/bin/launchctl bootout system \(dstPlist) >/dev/null 2>&1 || true",
                "/bin/rm -f \(dstPlist) \(dstHelper)"
            ].joined(separator: " && ")
            try await runPrivilegedShell(shellCommand)
        }
        if service.status != .notRegistered {
            try? await service.unregister()
        }
    }

    private func shellSingleQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // AppleScript の標準管理者認証シート（Touch ID / パスワード）経由で固定コマンドを実行する。
    private func runPrivilegedShell(_ command: String) async throws {
        let escaped = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let source = "do shell script \"\(escaped)\" with administrator privileges"
        let failure: (code: Int, message: String?)? = await MainActor.run {
            var error: NSDictionary?
            let script = NSAppleScript(source: source)
            _ = script?.executeAndReturnError(&error)
            guard let error else { return nil }
            let code = (error[NSAppleScript.errorNumber] as? Int) ?? -1
            let message = error[NSAppleScript.errorMessage] as? String
            return (code, message)
        }
        if let failure {
            if failure.code == -128 { throw HelperInstallError.cancelled }
            throw HelperInstallError.scriptFailed(
                failure.message ?? "管理者権限での操作に失敗しました (code \(failure.code))。"
            )
        }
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
        let installedURL = URL(fileURLWithPath: Self.installedHelperPath)
        let bundledURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LaunchServices/" + helperServiceName)
        let peer = FileManager.default.isExecutableFile(atPath: installedURL.path) ? installedURL : bundledURL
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

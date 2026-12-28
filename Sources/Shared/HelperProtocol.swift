import Foundation
import Security

let helperServiceName = "com.ryuya0124.systeminformer.helper"
let applicationIdentifier = "com.ryuya0124.systeminformer"

@objc protocol SystemInformerHelperProtocol {
    func ping(withReply reply: @escaping (Bool) -> Void)
    func fetchPrivilegedProcessDetails(_ pid: Int32, withReply reply: @escaping (Data?) -> Void)
    func sendSignal(_ pid: Int32, startMicros: UInt64, signal: Int32, withReply reply: @escaping (Int32) -> Void)
    func setProcessPriority(_ pid: Int32, startMicros: UInt64, priority: Int32, withReply reply: @escaping (Int32) -> Void)
    func controlLaunchdService(_ label: String, action: String, withReply reply: @escaping (Int32) -> Void)
    func fetchFirewallStatus(withReply reply: @escaping (String?, String?) -> Void)
    func fetchNvmeSmartBytesWritten(_ bsd: String, withReply reply: @escaping (NSNumber?) -> Void)
}

// C の固定長配列を終端の有無にかかわらず配列内だけで読み取る。
func nativeString<T>(_ field: T) -> String {
    withUnsafeBytes(of: field) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
}

struct ProcessDetails: Codable, Sendable {
    let pid: Int32
    let startMicros: UInt64
    let username, path: String
    let resident, footprint, cpuNs: UInt64
    let readBytes, writtenBytes: UInt64?

    static func read(_ pid: Int32) -> Self? {
        var process = SIProcess()
        guard si_process(pid, &process) else { return nil }
        return Self(pid: pid, startMicros: process.startMicros, username: nativeString(process.username),
                    path: nativeString(process.path), resident: process.resident, footprint: process.footprint,
                    cpuNs: process.cpuNs, readBytes: process.hasUsage ? process.readBytes : nil,
                    writtenBytes: process.hasUsage ? process.writtenBytes : nil)
    }
}

enum ServiceAction: String, Sendable {
    case start, stop, restart, enable, disable

    func arguments(label: String, domain: String) -> [String]? {
        guard !label.isEmpty, label.utf8.count <= 255, label.first != "-", !label.contains(".."),
              label.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0)
                  || (97...122).contains($0) || [45, 46, 95].contains($0) }) else { return nil }
        let target = domain + "/" + label
        switch self {
        case .start: return ["kickstart", target]
        case .restart: return ["kickstart", "-k", target]
        case .stop: return ["kill", "SIGTERM", target]
        case .enable, .disable: return [rawValue, target]
        }
    }
}

enum ProcessControl {
    static func signal(_ pid: Int32, _ number: Int32) -> Int32 {
        guard pid > 1, pid != getpid(), [SIGTERM, SIGKILL, SIGSTOP, SIGCONT, SIGINT, SIGHUP].contains(number)
        else { return EINVAL }
        return kill(pid, number) == 0 ? 0 : errno
    }

    static func priority(_ pid: Int32, _ value: Int32) -> Int32 {
        guard pid > 1, pid != getpid(), (-20...20).contains(value) else { return EINVAL }
        return setpriority(PRIO_PROCESS, UInt32(pid), value) == 0 ? 0 : errno
    }
}

// 一覧の明示的な更新と操作に限って使用する。毎秒の計測経路からは呼ばない。
enum SystemCommand {
    static func run(_ executable: String, _ arguments: [String]) -> (code: Int32, output: String?) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"]
        let pipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return (EIO, nil) }
        let deadline = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 10, execute: deadline)
        defer { deadline.cancel() }
        let data = try? pipe.fileHandleForReading.readToEnd()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return (process.terminationStatus, nil) }
        return (0, data.map { String(decoding: $0, as: UTF8.self) } ?? "")
    }

    static func firewall() -> (String?, String?) {
        let firewall = run("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"])
        let packetFilter = run("/sbin/pfctl", ["-s", "info"])
        return (firewall.output, packetFilter.output)
    }
}

struct PeerIdentity {
    let rule: String
    let requiresSameUser: Bool

    static func requirement(identifier: String, localPeer: URL) -> Self? {
        guard identifier == applicationIdentifier || identifier == helperServiceName else { return nil }
        var running: SecCode?
        var ownCode: SecStaticCode?
        guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
              SecCodeCopyStaticCode(running, [], &ownCode) == errSecSuccess, let ownCode,
              let info = signingInfo(ownCode) else { return nil }
        let prefix = "identifier \"\(identifier)\" and "
        if let team = info[kSecCodeInfoTeamIdentifier] as? String, !team.isEmpty,
           team.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) }) {
            return Self(rule: prefix + "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\"",
                        requiresSameUser: false)
        }
        #if DEBUG
        // 開発時は同梱バイナリの署名ハッシュも照合し、同名の別ビルドを受け入れない。
        guard isAdHoc(info) else { return nil }
        return developmentRequirement(identifier: identifier, localPeer: localPeer)
        #else
        return nil
        #endif
    }

    #if DEBUG
    private static func isAdHoc(_ info: NSDictionary) -> Bool {
        guard let flags = info[kSecCodeInfoFlags] as? NSNumber else { return false }
        return SecCodeSignatureFlags(rawValue: flags.uint32Value).contains(.adhoc)
    }

    static func developmentRequirement(identifier: String, localPeer: URL) -> Self? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(localPeer as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess,
              let peer = signingInfo(code), isAdHoc(peer), peer[kSecCodeInfoIdentifier] as? String == identifier,
              let digest = peer[kSecCodeInfoUnique] as? Data, digest.count == 20 else { return nil }
        let hash = digest.map { String(format: "%02x", $0) }.joined()
        return Self(rule: "identifier \"\(identifier)\" and cdhash H\"\(hash)\"", requiresSameUser: true)
    }
    #endif

    private static func signingInfo(_ code: SecStaticCode) -> NSDictionary? {
        var dictionary: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &dictionary) == errSecSuccess else { return nil }
        return dictionary as NSDictionary?
    }
}

import Foundation

enum Formatters {
    static let unavailable = "—"
    private static let units = ["B", "kB", "MB", "GB", "TB"]

    static func bytes(_ value: UInt64) -> String { scaled(Double(value)) }
    static func rate(_ value: Double) -> String {
        guard value.isFinite, value >= 0 else { return unavailable }
        return scaled(value) + "/s"
    }

    static func scaled(_ value: Double) -> String {
        guard value.isFinite, value >= 0 else { return unavailable }
        var number = value
        var index = 0
        while index + 1 < units.count && number >= 1024 {
            number /= 1024
            index += 1
        }
        return String(format: index == 0 ? "%.0f " : "%.2f ", number) + units[index]
    }

    static func gigabytes(_ value: UInt64) -> String { String(format: "%.2f GB", Double(value) / 1_073_741_824) }
    static func percent(_ value: Double) -> String {
        value.isFinite && value >= 0 ? String(format: "%.2f%%", value) : unavailable
    }
    static func share(_ part: UInt64, _ total: UInt64) -> String {
        total > 0 ? percent(100 * Double(part) / Double(total)) : unavailable
    }
    static func uptime(_ interval: TimeInterval) -> String {
        guard interval.isFinite, interval >= 0, interval < Double(Int.max) else { return unavailable }
        let seconds = Int(interval)
        let days = seconds / 86400
        let clock = String(format: "%02d:%02d:%02d", seconds / 3600 % 24, seconds / 60 % 60, seconds % 60)
        return days > 0 ? "\(days):" + clock : clock
    }
}

struct SearchFilter: Sendable {
    var text = ""
    var caseSensitive = false
    var regularExpression = false

    func predicate() -> (String) -> Bool {
        if text.isEmpty { return { _ in true } }
        if regularExpression {
            guard let regex = try? NSRegularExpression(pattern: text, options: caseSensitive ? [] : .caseInsensitive)
            else { return { _ in false } }
            return { value in regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil }
        }
        let options: String.CompareOptions = caseSensitive ? .literal : .caseInsensitive
        return { $0.range(of: text, options: options) != nil }
    }
}

extension SocketEntry {
    var transport: String { tcp ? "TCP" : "UDP" }
    var localAddress: String { Self.address(local, port: localPort) }
    var remoteAddress: String { Self.address(remote, port: remotePort) }
    private static func address(_ ip: String, port: UInt16) -> String {
        ip.contains(":") ? "[\(ip)]:\(port)" : "\(ip):\(port)"
    }
    var stateText: String {
        let states = ["CLOSED", "LISTEN", "SYN_SENT", "SYN_RECEIVED", "ESTABLISHED", "CLOSE_WAIT",
                      "FIN_WAIT_1", "CLOSING", "LAST_ACK", "FIN_WAIT_2", "TIME_WAIT"]
        guard let state, states.indices.contains(Int(state)) else { return Formatters.unavailable }
        return states[Int(state)]
    }
}

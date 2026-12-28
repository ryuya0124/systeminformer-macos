import Foundation

final class AppHistoryStore {
    private let log: AppendLog
    private var totals: [String: AppHistoryEntry] = [:]
    private var changes: [String: AppHistoryEntry] = [:]

    init(url: URL) throws {
        log = AppendLog(url: url)
        try log.replay { fields in
            if fields == ["reset"] { totals.removeAll(); return }
            guard fields.count == 5, let app = fields[0].removingPercentEncoding,
                  let cpu = UInt64(fields[1]), let writes = UInt64(fields[2]),
                  let received = UInt64(fields[3]), let sent = UInt64(fields[4]) else { return }
            Self.add(AppHistoryEntry(application: app, cpuNs: cpu, writtenBytes: writes,
                                     receivedBytes: received, sentBytes: sent), to: &totals)
        }
    }

    private static func add(_ entry: AppHistoryEntry, to table: inout [String: AppHistoryEntry]) {
        let app = entry.application
        var current = table[app] ?? AppHistoryEntry(application: app)
        current.cpuNs &+= entry.cpuNs
        current.writtenBytes &+= entry.writtenBytes
        current.receivedBytes &+= entry.receivedBytes
        current.sentBytes &+= entry.sentBytes
        table[app] = current
    }

    // 同じアプリ内の補助プロセスは外側のアプリにまとめる。
    static func applicationName(for executable: String) -> String {
        guard let range = executable.range(of: ".app/Contents/", options: .literal) else { return executable }
        return String(executable[..<range.lowerBound]) + ".app"
    }

    func record(_ delta: AppHistoryEntry) {
        guard delta.cpuNs | delta.writtenBytes | delta.receivedBytes | delta.sentBytes != 0 else { return }
        Self.add(delta, to: &totals)
        Self.add(delta, to: &changes)
    }

    func entries() -> [AppHistoryEntry] {
        totals.values.sorted { $0.application < $1.application }
    }

    func flush() throws {
        let lines = changes.values.map { row in
            [AppendLog.field(row.application), String(row.cpuNs), String(row.writtenBytes),
             String(row.receivedBytes), String(row.sentBytes)].joined(separator: "\t")
        }
        try log.append(lines.sorted())
        changes.removeAll(keepingCapacity: true)
    }

    func reset() throws {
        try log.append(["reset"])
        totals.removeAll()
        changes.removeAll()
    }
}

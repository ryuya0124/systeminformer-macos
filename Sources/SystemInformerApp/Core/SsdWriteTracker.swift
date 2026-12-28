import Foundation

// 計測キューからのみ使う。途中で終了した書き込みは次回の読み込みで無視する。
struct AppendLog {
    let url: URL

    static func field(_ value: String) -> String {
        value.replacingOccurrences(of: "%", with: "%25")
            .replacingOccurrences(of: "\t", with: "%09")
            .replacingOccurrences(of: "\n", with: "%0A")
            .replacingOccurrences(of: "\r", with: "%0D")
    }

    func append(_ lines: [String]) throws {
        guard !lines.isEmpty else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path, O_CREAT | O_APPEND | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        let batch = "\nbegin\t\(lines.count)\n" + lines.joined(separator: "\n") + "\nend\n"
        try file.write(contentsOf: Data(batch.utf8))
    }

    func replay(_ consume: ([String]) -> Void) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var buffer = Data()
        var expected: Int?
        var rows: [[String]] = []
        while let chunk = try file.read(upToCount: 64 * 1024), !chunk.isEmpty {
            buffer.append(chunk)
            while let end = buffer.firstIndex(of: 10) {
                let line = String(decoding: buffer[..<end], as: UTF8.self)
                buffer.removeSubrange(...end)
                if line.isEmpty { continue }
                if line.hasPrefix("begin\t") {
                    rows.removeAll(keepingCapacity: true)
                    expected = Int(line.dropFirst(6))
                } else if line == "end" {
                    if rows.count == expected { rows.forEach(consume) }
                    expected = nil
                } else if let count = expected, rows.count < count {
                    rows.append(line.components(separatedBy: "\t"))
                } else {
                    expected = nil
                }
            }
        }
    }
}

final class SsdWriteTracker {
    static let interval: TimeInterval = 30 * 60
    struct Counter: Sendable, Equatable {
        let id: String
        let bootID: String
        let registryID: UInt64
        let written: UInt64
        let smart: UInt64?

        func difference(from previous: Counter, offline: Bool) -> UInt64 {
            guard id == previous.id else { return 0 }
            if offline, let current = smart, let old = previous.smart, current >= old {
                return current - old
            }
            guard !bootID.isEmpty, bootID == previous.bootID, registryID == previous.registryID,
                  written >= previous.written else { return 0 }
            return written - previous.written
        }
    }

    private struct Key: Hashable {
        let day: String
        let kind: SsdDailyRecord.Kind
        let name: String
    }

    private let log: AppendLog
    private var totals: [Key: UInt64] = [:]
    private var pending: [Key: UInt64] = [:]
    private var saved: [String: Counter] = [:]
    private var last: [String: Counter] = [:]
    private var lastFlush: TimeInterval
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = .autoupdatingCurrent
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    init(url: URL, uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) throws {
        log = AppendLog(url: url)
        lastFlush = uptime
        try log.replay { fields in
            guard fields.count >= 4, let name = fields[2].removingPercentEncoding,
                  let bytes = UInt64(fields[3]) else { return }
            if fields[0] == "counter", fields.count == 6, let registryID = UInt64(fields[4]) {
                saved[name] = Counter(id: name, bootID: fields[1], registryID: registryID,
                                      written: bytes, smart: UInt64(fields[5]))
            } else if let kind = SsdDailyRecord.Kind(rawValue: fields[0]) {
                totals[Key(day: fields[1], kind: kind, name: name), default: 0] &+= bytes
            }
        }
    }

    func due(at uptime: TimeInterval) -> Bool { uptime - lastFlush >= Self.interval }

    func record(at date: Date, disks: [Counter], processDeltas: [String: UInt64]) {
        let day = formatter.string(from: date)
        func add(_ kind: SsdDailyRecord.Kind, _ name: String, _ bytes: UInt64) {
            guard bytes > 0 else { return }
            let key = Key(day: day, kind: kind, name: name)
            pending[key, default: 0] &+= bytes
            totals[key, default: 0] &+= bytes
        }
        for current in disks {
            let id = current.id
            if let prior = last[id] {
                add(.disk, id, current.difference(from: prior, offline: false))
            } else if let prior = saved[id] {
                // 停止中の書き込みは再開日に計上し、特定プロセスへは配分しない。
                add(.offline, id, current.difference(from: prior, offline: true))
            }
            last[id] = current
        }
        // libproc のプロセス別 I/O と物理ディスクの値は別集計とし、合算しない。
        for (app, bytes) in processDeltas { add(.process, app, bytes) }
    }

    func records() -> [SsdDailyRecord] {
        totals.map { SsdDailyRecord(day: $0.key.day, kind: $0.key.kind, name: $0.key.name, bytes: $0.value) }
            .sorted { ($0.day, $0.kind.rawValue, $0.name) < ($1.day, $1.kind.rawValue, $1.name) }
    }

    func flush(at uptime: TimeInterval, force: Bool = false) throws {
        guard force || due(at: uptime) else { return }
        var lines = pending.map { key, bytes in
            [key.kind.rawValue, key.day, AppendLog.field(key.name), String(bytes)].joined(separator: "\t")
        }
        for (id, current) in last where current != saved[id] {
            lines.append(["counter", current.bootID, AppendLog.field(id), String(current.written),
                          String(current.registryID), current.smart.map(String.init) ?? "-"].joined(separator: "\t"))
        }
        try log.append(lines.sorted())
        saved.merge(last) { _, newer in newer }
        pending.removeAll(keepingCapacity: true)
        lastFlush = uptime
    }
}

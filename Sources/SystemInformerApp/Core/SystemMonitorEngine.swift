import AppKit
import CoreGraphics
import Metal
import Foundation

// C の所有権をここで終え、ポインタを次のサンプルへ持ち越さない。
func nativeRows<Row, Result>(_ read: (UnsafeMutablePointer<Int>?) -> UnsafeMutablePointer<Row>?,
                             _ convert: (Row) -> Result) -> [Result] {
    var count = 0
    guard let ptr = read(&count) else { return [] }
    defer { si_free(ptr) }
    return UnsafeBufferPointer(start: ptr, count: count).map(convert)
}

enum SampleMath {
    static func delta(_ current: UInt64, _ previous: UInt64?) -> UInt64 {
        guard let previous, current >= previous else { return 0 }
        return current - previous
    }

    static func networkDelta(_ current: UInt64, _ previous: UInt64?, wide: Bool) -> UInt64 {
        guard let previous else { return 0 }
        if !wide && previous >= 0xc0000000 && current < 0x40000000 {
            return (1 << 32) - previous + current
        }
        return delta(current, previous)
    }

    static func percent(_ ns: UInt64, seconds: Double, cores: Int = 1) -> Double {
        guard seconds > 0, cores > 0 else { return 0 }
        return min(100, Double(ns) / (seconds * Double(cores) * 10_000_000))
    }

    static func ticks(_ current: SITicks, _ previous: SITicks) -> (busy: UInt64, total: UInt64) {
        let busy = UInt64(current.user &- previous.user) + UInt64(current.system &- previous.system)
                 + UInt64(current.nice &- previous.nice)
        return (busy, busy + UInt64(current.idle &- previous.idle))
    }
}

actor SystemMonitorEngine {
    typealias Handler = @MainActor @Sendable (SystemSnapshot) -> Void
    nonisolated private let queue = DispatchSerialQueue(label: "com.ryuya0124.systeminformer.sampling",
                                                       qos: .utility, autoreleaseFrequency: .workItem)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private var timer: DispatchSourceTimer?
    private var handler: Handler?
    private var tab: MonitorTab? = .processes
    private var performanceVisible = false
    private var inspectorVisible = false
    private lazy var gpuNames = Dictionary(MTLCopyAllDevices().map { ($0.registryID, $0.name) },
                                           uniquingKeysWith: { first, _ in first })
    private var groupByWindow = true
    private var sampling = false
    private var stopping = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private let storageRoot: URL?
    private var tracker: SsdWriteTracker?
    private var appStore: AppHistoryStore?
    private var storageError: String?
    private var initialized = false
    private var lastSave: TimeInterval?
    private var lastSample: TimeInterval?
    private var lastNetwork: TimeInterval?
    private var lastWindows: TimeInterval?
    private var lastDevices: TimeInterval?
    private var history = RingBuffer<PerformanceSample>(capacity: 60)
    private lazy var hardware = si_hardware()
    private var previousTicks: [SITicks] = []
    private var previousDisks: [UInt64: DiskSnapshot] = [:]
    private var previousInterfaces: [UInt32: SIInterface] = [:]
    private var previousProcesses: [ProcessIdentity: ProcessEntry] = [:]
    private var previousClients: [UInt64: SIGpuClient] = [:]
    private var previousTraffic: [UInt64: SITraffic] = [:]
    private var trafficAvailable = false
    private var retryTrafficAfter: TimeInterval = 0
    private var windowOwners: Set<Int32> = []
    private var devices: [DeviceEntry] = []

    init(directory: URL? = nil) { storageRoot = directory }

    func start(intervalMs: Int = 1000, groupByWindow: Bool = true, handler: @escaping Handler) {
        self.handler = handler
        stopping = false
        configure(intervalMs: intervalMs, groupByWindow: groupByWindow)
    }

    func configure(intervalMs: Int, groupByWindow: Bool) {
        self.groupByWindow = groupByWindow
        let interval = min(60_000, max(250, intervalMs))
        let capacity = (60_000 + interval - 1) / interval
        if capacity != history.capacity {
            let samples = history.elements.suffix(capacity)
            history = RingBuffer(capacity: capacity)
            for sample in samples { history.append(sample) }
        }
        guard handler != nil else { return }
        timer?.cancel()
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now(), repeating: .milliseconds(interval), leeway: .milliseconds(min(100, interval / 10)))
        source.setEventHandler { [weak self] in Task { await self?.tick() } }
        timer = source
        source.resume()
    }

    func setVisible(tab: MonitorTab?, performance: Bool, inspector: Bool = false) {
        if self.tab != tab { lastWindows = nil; lastDevices = nil }
        self.tab = tab
        performanceVisible = performance
        inspectorVisible = inspector
    }

    func refresh() async {
        lastWindows = nil
        lastDevices = nil
        while sampling && !stopping { await withCheckedContinuation { waiters.append($0) } }
        guard !Task.isCancelled else { return }
        await tick(manual: true)
    }

    var logDirectory: URL {
        storageRoot ?? URL.applicationSupportDirectory.appending(path: "SystemInformer", directoryHint: .isDirectory)
    }

    func createLogDirectory() throws -> URL {
        try FileManager.default.createDirectory(at: logDirectory, withIntermediateDirectories: true)
        return logDirectory
    }

    func saveNow() async throws {
        while sampling { await withCheckedContinuation { waiters.append($0) } }
        guard !stopping else { return }
        let current = await sample(final: true)
        if let error = current.storageError {
            throw NSError(domain: applicationIdentifier, code: 1, userInfo: [NSLocalizedDescriptionKey: error])
        }
    }

    func openFiles(pid: Int32) -> [String] {
        nativeRows({ si_files(pid, $0) }) { nativeString($0.path) }
    }

    func socketEntries(pid: Int32) -> [SocketEntry] {
        nativeRows({ si_sockets(pid, $0) }) { row in
            SocketEntry(pid: row.pid, fd: row.fd, tcp: row.tcp, local: nativeString(row.local),
                        remote: nativeString(row.remote), localPort: row.localPort,
                        remotePort: row.remotePort, state: row.tcp ? row.state : nil)
        }
    }

    func resetAppHistory() throws {
        try appStore?.reset()
        previousProcesses.removeAll()
        previousTraffic.removeAll()
    }

    private func tick(manual: Bool = false) async {
        guard !sampling, !stopping, let handler else { return }
        // 常駐のみの間は履歴の差分を取り続けつつ、全プロセス列挙の頻度を下げる。
        if !manual, tab == nil, !performanceVisible, !inspectorVisible,
           let lastSample, ProcessInfo.processInfo.systemUptime - lastSample < 5 { return }
        let snapshot = await sample()
        if !stopping { await handler(snapshot) }
    }

    func stop() async throws {
        stopping = true
        timer?.cancel()
        timer = nil
        handler = nil
        while sampling { await withCheckedContinuation { waiters.append($0) } }
        guard initialized else { return }
        _ = await sample(final: true)
        if let storageError { throw NSError(domain: applicationIdentifier, code: 1,
                                            userInfo: [NSLocalizedDescriptionKey: storageError]) }
    }

    private func initialize(at time: TimeInterval) {
        initialized = true
        let directory = logDirectory
        do { tracker = try SsdWriteTracker(url: directory.appending(path: "ssd-writes.tsv"), uptime: time) }
        catch { storageError = error.localizedDescription }
        do { appStore = try AppHistoryStore(url: directory.appending(path: "app-history.tsv")) }
        catch { storageError = error.localizedDescription }
    }

    private func cpuSnapshot() -> CpuSnapshot {
        let ticks = nativeRows(si_cpu_ticks) { $0 }
        var busy: UInt64 = 0, total: UInt64 = 0
        let percentages = ticks.enumerated().map { index, tick -> Double in
            guard previousTicks.count == ticks.count else { return 0 }
            let delta = SampleMath.ticks(tick, previousTicks[index])
            busy += delta.busy
            total += delta.total
            return delta.total == 0 ? 0 : 100 * Double(delta.busy) / Double(delta.total)
        }
        previousTicks = ticks
        return CpuSnapshot(brand: nativeString(hardware.brand), performanceCores: Int(hardware.performanceCores),
                           efficiencyCores: Int(hardware.efficiencyCores),
                           usage: total == 0 ? 0 : 100 * Double(busy) / Double(total), coreUsage: percentages)
    }

    private func memorySnapshot() -> MemorySnapshot {
        let m = si_memory()
        return MemorySnapshot(total: m.total, free: m.freeBytes, active: m.active, inactive: m.inactive,
                              wired: m.wired, compressed: m.compressed, speculative: m.speculative,
                              purgeable: m.purgeable, swapTotal: m.swapTotal, swapUsed: m.swapUsed,
                              pageIns: m.pageIns, pageOuts: m.pageOuts)
    }

    private func diskSnapshots(seconds: Double, readSmart: Bool) async -> [DiskSnapshot] {
        let disks = nativeRows({ si_disks(readSmart, $0) }) { $0 }
        var result: [DiskSnapshot] = []
        var next: [UInt64: DiskSnapshot] = [:]
        for disk in disks {
            let bsd = nativeString(disk.bsd)
            let model = nativeString(disk.model).trimmingCharacters(in: .whitespacesAndNewlines)
            let serial = nativeString(disk.serial).trimmingCharacters(in: .whitespacesAndNewlines)
            let old = previousDisks[disk.registryID]
            // シリアルのない媒体は別の起動で同じ BSD 名が再利用されても紐づけない。
            let id = serial.isEmpty ? "\(nativeString(hardware.bootID))/\(disk.registryID)/\(bsd)" : "\(model)/\(serial)"
            var smart: UInt64? = disk.hasSmart ? disk.smartBytes : nil
            if readSmart, disk.nvme, smart == nil {
                smart = await PrivilegedHelperManager.shared.smartBytes(bsd)
            }
            let snapshot = DiskSnapshot(id: id, bsd: bsd, model: model, serial: serial,
                registryID: disk.registryID, size: disk.size, solidState: disk.solidState, nvme: disk.nvme,
                systemDisk: disk.systemDisk, operations: disk.hasOperations ? disk.operations : nil,
                busyNs: disk.hasTime ? disk.busyNs : nil,
                iops: disk.hasOperations ? old?.operations.map { Double(SampleMath.delta(disk.operations, $0)) / seconds } : nil,
                activePercent: disk.hasTime ? old?.busyNs.map { SampleMath.percent(SampleMath.delta(disk.busyNs, $0), seconds: seconds) } : nil,
                temperatureC: disk.hasTemperature ? Int(disk.temperatureC) : old?.temperatureC,
                smartBytes: readSmart ? smart : old?.smartBytes, readBytes: disk.readBytes, writtenBytes: disk.writtenBytes,
                readPerSecond: Double(SampleMath.delta(disk.readBytes, old?.readBytes)) / seconds,
                writePerSecond: Double(SampleMath.delta(disk.writtenBytes, old?.writtenBytes)) / seconds)
            next[disk.registryID] = snapshot
            result.append(snapshot)
        }
        previousDisks = next
        return result
    }

    private func interfaces(at now: TimeInterval) -> [NetworkInterfaceSnapshot] {
        let seconds = max(0.000001, now - (lastNetwork ?? now))
        var next: [UInt32: SIInterface] = [:]
        let rows = nativeRows(si_interfaces) { row -> NetworkInterfaceSnapshot in
            let name = nativeString(row.name)
            var old = previousInterfaces[row.index]
            if let before = old, before.wideCounters != row.wideCounters || nativeString(before.name) != name { old = nil }
            next[row.index] = row
            let rx = SampleMath.networkDelta(row.received, old?.received, wide: row.wideCounters)
            let tx = SampleMath.networkDelta(row.sent, old?.sent, wide: row.wideCounters)
            return NetworkInterfaceSnapshot(id: row.index, name: name, mac: nativeString(row.mac),
                ipv4: nativeString(row.ipv4).split(separator: ",").map(String.init),
                ipv6: nativeString(row.ipv6).split(separator: ",").map(String.init),
                up: row.up, running: row.running, bitsPerSecond: row.bitsPerSecond,
                received: row.received, sent: row.sent, packetsIn: row.packetsIn, packetsOut: row.packetsOut,
                receivePerSecond: Double(rx) / seconds, sendPerSecond: Double(tx) / seconds)
        }
        lastNetwork = now
        previousInterfaces = next
        return rows
    }

    private func gpuSnapshots() -> [GpuSnapshot] {
        func valid(_ percent: Double) -> Double? { (0...100).contains(percent) ? percent : nil }
        return nativeRows(si_gpus) { row in
            GpuSnapshot(id: row.registryID, name: gpuNames[row.registryID] ?? nativeString(row.name), device: valid(row.device),
                        renderer: valid(row.renderer), tiler: valid(row.tiler),
                        allocated: row.allocated, inUse: row.inUse)
        }
    }

    private func gpuUsage() -> [Int32: (total: UInt64, delta: UInt64, dedicated: UInt64?)] {
        var output: [Int32: (total: UInt64, delta: UInt64, dedicated: UInt64?)] = [:]
        var next: [UInt64: SIGpuClient] = [:]
        for row in nativeRows(si_gpu_clients, { $0 }) {
            next[row.clientID] = row
            output[row.pid, default: (0, 0, nil)].total &+= row.timeNs
            if row.hasDedicatedBytes {
                let previous = output[row.pid]?.dedicated ?? 0
                output[row.pid]?.dedicated = previous &+ row.dedicatedBytes
            }
            if let old = previousClients[row.clientID], old.pid == row.pid {
                output[row.pid, default: (0, 0, nil)].delta &+= SampleMath.delta(row.timeNs, old.timeNs)
            }
        }
        previousClients = next
        return output
    }

    private func trafficDeltas(at time: TimeInterval) -> [Int32: (rx: UInt64, tx: UInt64)] {
        guard time >= retryTrafficAfter else { return [:] }
        var output: [Int32: (rx: UInt64, tx: UInt64)] = [:]
        var next: [UInt64: SITraffic] = [:]
        var available = false
        let rows = nativeRows({ si_traffic(&available, $0) }) { $0 }
        trafficAvailable = available
        // 権限不足などで取得できないときは 1 分後まで再試行を控える。
        if !available { retryTrafficAfter = time + 60 }
        for row in rows {
            next[row.generation] = row
            guard let old = previousTraffic[row.generation], old.pid == row.pid else { continue }
            output[row.pid, default: (0, 0)].rx &+= SampleMath.delta(row.received, old.received)
            output[row.pid, default: (0, 0)].tx &+= SampleMath.delta(row.sent, old.sent)
        }
        previousTraffic = next
        return output
    }

    private func refreshWindows(at time: TimeInterval) {
        if let lastWindows, time - lastWindows < 3 { return }
        lastWindows = time
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        let regular = Set(apps.map(\.processIdentifier))
        let windows = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        windowOwners = Set(windows.compactMap { row in
            guard let pid = row[kCGWindowOwnerPID as String] as? Int32,
                  regular.contains(pid), row[kCGWindowLayer as String] as? Int == 0 else { return nil }
            return pid
        })
    }

    private func processEntries(seconds: Double, cores: Int, now: TimeInterval, visible: Bool,
                                processWrites: inout [String: UInt64]) -> [ProcessEntry] {
        let classify = visible && groupByWindow
        if classify { refreshWindows(at: now) }
        let gpu = visible ? gpuUsage() : [:]
        if !visible { previousClients.removeAll(keepingCapacity: true) }
        let traffic = trafficDeltas(at: now)
        var next: [ProcessIdentity: ProcessEntry] = [:]
        next.reserveCapacity(previousProcesses.count)
        let rows = nativeRows(si_processes) { p -> ProcessEntry in
            let id = ProcessIdentity(pid: p.pid, startMicros: p.startMicros)
            let old = previousProcesses[id]
            let cpu = SampleMath.delta(p.cpuNs, old?.cpuNs)
            let reads = p.hasUsage ? SampleMath.delta(p.readBytes, old?.readBytes) : 0
            let writes = p.hasUsage ? SampleMath.delta(p.writtenBytes, old?.writtenBytes) : 0
            let name = nativeString(p.name)
            let path = nativeString(p.path)
            let executable = path.isEmpty ? name : path
            if writes > 0 { processWrites[executable, default: 0] &+= writes }
            let app = AppHistoryStore.applicationName(for: executable)
            let bytes = old == nil ? nil : traffic[p.pid]
            appStore?.record(AppHistoryEntry(application: app, cpuNs: cpu, writtenBytes: writes,
                                              receivedBytes: bytes?.rx ?? 0, sentBytes: bytes?.tx ?? 0))
            let client = gpu[p.pid]
            let entry = ProcessEntry(id: id, parentPID: p.parentPID, name: name, path: path,
                username: nativeString(p.username), uid: p.uid, isWindowed: classify && windowOwners.contains(p.pid),
                threads: p.threads, niceValue: p.niceValue, resident: p.resident, virtualSize: p.virtualSize,
                footprint: p.footprint, dedicatedBytes: client?.dedicated, cpuNs: p.cpuNs, gpuNs: client?.total ?? 0,
                cpuPercent: SampleMath.percent(cpu, seconds: seconds, cores: cores),
                gpuPercent: SampleMath.percent(old == nil ? 0 : client?.delta ?? 0, seconds: seconds),
                readBytes: p.hasUsage ? p.readBytes : nil, writtenBytes: p.hasUsage ? p.writtenBytes : nil,
                readPerSecond: Double(reads) / seconds, writePerSecond: Double(writes) / seconds)
            next[id] = entry
            return entry
        }
        previousProcesses = next
        return rows
    }

    private func deviceEntries(at now: TimeInterval) -> [DeviceEntry] {
        if let lastDevices, now - lastDevices < 30 { return devices }
        lastDevices = now
        devices = nativeRows(si_devices) { row in
            DeviceEntry(id: row.registryID, category: nativeString(row.category), name: nativeString(row.name),
                        driver: nativeString(row.driver), path: nativeString(row.path))
        }
        return devices
    }

    private func sample(final: Bool = false) async -> SystemSnapshot {
        sampling = true
        defer {
            sampling = false
            waiters.forEach { $0.resume() }
            waiters.removeAll()
        }
        let now = ProcessInfo.processInfo.systemUptime
        if !initialized { initialize(at: now) }
        let date = Date()
        let seconds = max(0.000001, now - (lastSample ?? now))
        let save = final || now - (lastSave ?? now) >= SsdWriteTracker.interval
        let readSmart = lastSample == nil || save
        if lastSave == nil { lastSave = now }
        lastSample = now
        let cpu = cpuSnapshot()
        let memory = memorySnapshot()
        var writes: [String: UInt64] = [:]
        let processes = processEntries(seconds: seconds, cores: max(1, cpu.coreUsage.count), now: now,
                                       visible: !final && tab == .processes, processWrites: &writes)
        let showNetwork = !final && (performanceVisible || tab == .network)
        let nics = showNetwork ? interfaces(at: now) : []
        if !showNetwork { lastNetwork = nil; previousInterfaces.removeAll(keepingCapacity: true) }
        let gpus = performanceVisible && !final ? gpuSnapshots() : []
        let disks = await diskSnapshots(seconds: seconds, readSmart: readSmart)
        let bootID = nativeString(hardware.bootID)
        let counters = disks.filter(\.solidState).map {
            SsdWriteTracker.Counter(id: $0.id, bootID: bootID, registryID: $0.registryID,
                                    written: $0.writtenBytes, smart: readSmart ? $0.smartBytes : nil)
        }
        tracker?.record(at: date, disks: counters, processDeltas: writes)
        if save {
            lastSave = now
            if tracker != nil && appStore != nil { storageError = nil }
            do { try tracker?.flush(at: now, force: final) } catch { storageError = error.localizedDescription }
            do { try appStore?.flush() } catch { storageError = error.localizedDescription }
        }
        let io = processes.reduce((0.0, 0.0)) { ($0.0 + $1.readPerSecond, $0.1 + $1.writePerSecond) }
        let performance = PerformanceSample(ioRead: io.0, ioWrite: io.1,
                                            uptime: now, date: date, cpu: cpu, memory: memory, disks: disks,
                                            interfaces: nics, gpus: gpus)
        if !final { history.append(performance) }
        let sockets = tab == .network && !final ? processes.flatMap { socketEntries(pid: $0.pid) } : []
        return SystemSnapshot(performance: performance, processes: processes, sockets: sockets,
            devices: tab == .devices && !final ? deviceEntries(at: now) : [],
            history: history.elements.filter { date.timeIntervalSince($0.date) < 60 },
            appHistory: !final && tab == .appHistory ? appStore?.entries() ?? [] : [],
            appTrafficAvailable: trafficAvailable,
            ssdWrites: !final && tab == .ssdWrites ? tracker?.records() ?? [] : [], storageError: storageError)
    }
}

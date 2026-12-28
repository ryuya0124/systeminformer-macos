import Foundation

enum PerformanceSection: Hashable, Sendable {
    case cpu, memory, disk(UInt64), network(UInt32), gpu(UInt64)
    case io, allDisks, allNetworks, allGPUs

    @MainActor func color(secondary: Bool = false) -> UInt32 {
        switch self {
        case .cpu: secondary ? palette.graphCpuSecondary : palette.graphCpuPrimary
        case .memory: secondary ? palette.graphMemorySecondary : palette.graphMemoryPrimary
        case .io, .disk, .allDisks: secondary ? palette.graphDiskSecondary : palette.graphDiskPrimary
        case .network, .allNetworks: secondary ? palette.graphNetworkSecondary : palette.graphNetworkPrimary
        case .gpu, .allGPUs: secondary ? palette.graphGpuSecondary : palette.graphGpuPrimary
        }
    }
}

struct PerformanceRow: Sendable {
    let id: PerformanceSection
    let title, suffix, first, second: String
    let graph: GraphSeries
}

struct PerformanceContent: Sendable {
    typealias Section = PerformanceSection
    typealias Stat = (String, String)
    let rows: [PerformanceRow]
    let selection: Section
    let model: String
    let graphs: [(String, GraphSeries)]
    let columns: Int
    let stats: [Stat]
    let composition: [Double]

    static func order(_ sample: PerformanceSample, aggregates: Bool) -> [Section] {
        let disks = sample.disks.sorted { $0.bsd.localizedStandardCompare($1.bsd) == .orderedAscending }
        func rank(_ nic: NetworkInterfaceSnapshot) -> Int {
            if nic.name == "lo0" { return 4 }
            guard nic.up && nic.running else { return 3 }
            if !nic.ipv4.isEmpty { return 0 }
            return nic.ipv6.isEmpty ? 2 : 1
        }
        let interfaces = sample.interfaces.sorted { (rank($0), $0.id) < (rank($1), $1.id) }
        var ids: [Section] = [.cpu, .memory]
        ids += disks.map { .disk($0.registryID) }
        ids += interfaces.map { .network($0.id) }
        ids += sample.gpus.map { .gpu($0.id) }
        if aggregates { ids += [.io, .allDisks, .allNetworks, .allGPUs] }
        return ids
    }

    init(snapshot: SystemSnapshot, selected: Section, perCore: Bool, aggregates: Bool) {
        let current = snapshot.performance
        let history = snapshot.history
        let dates = history.map(\.date)
        let order = Self.order(current, aggregates: aggregates)
        let active = order.contains(selected) ? selected : .cpu
        var sidebar: [PerformanceRow] = []
        var charts: [(String, GraphSeries)] = []
        var values: [Stat] = []
        var brand = ""
        var grid = 1
        var segments: [Double] = []
        let bytes = Formatters.bytes, rate = Formatters.rate, percent = Formatters.percent
        func series(_ unit: GraphSeries.Unit = .percent, scale: Double? = nil,
                    _ value: (PerformanceSample) -> Double?) -> GraphSeries {
            GraphSeries(history.map(value), dates: dates, unit: unit, scale: scale)
        }
        var diskIndex = 0, gpuIndex = 0
        for id in order {
            if Task.isCancelled { break }
            func add(_ title: String, _ suffix: String, _ first: String, _ second: String, _ graph: GraphSeries) {
                sidebar.append(PerformanceRow(id: id, title: title, suffix: suffix, first: first, second: second, graph: graph))
                if active == id { charts = [(title, graph)] }
            }
            switch id {
            case .cpu:
                let cpu = current.cpu
                add("CPU", "", percent(cpu.usage), "\(cpu.performanceCores)P  \(cpu.efficiencyCores)E", series { $0.cpu.usage })
                if active == id {
                    brand = cpu.brand
                    if perCore && !cpu.coreUsage.isEmpty {
                        grid = Int(ceil(sqrt(Double(cpu.coreUsage.count))))
                        charts = cpu.coreUsage.indices.map { i in
                            ("CPU \(i)", series { $0.cpu.coreUsage.indices.contains(i) ? $0.cpu.coreUsage[i] : nil })
                        }
                    }
                    values = [("CPU usage", percent(cpu.usage)), ("P cores", "\(cpu.performanceCores)"),
                              ("E cores", "\(cpu.efficiencyCores)"), ("Processes", "\(snapshot.processes.count)"),
                              ("Threads", "\(snapshot.processes.reduce(0) { $0 + Int($1.threads) })"),
                              ("Uptime", Formatters.uptime(current.uptime))]
                }
            case .memory:
                let m = current.memory
                add("Memory", "", bytes(m.used), Formatters.share(m.used, m.total),
                    series(.bytes, scale: Double(m.total)) { Double($0.memory.used) })
                if active == id {
                    brand = bytes(m.total)
                    let total = Double(max(m.total, 1))
                    segments = [m.active, m.wired, m.compressed, m.inactive].map { Double($0) / total }
                    values = [("In use", bytes(m.used)), ("Compressed", bytes(m.compressed)), ("Cached", bytes(m.inactive)),
                              ("Free", bytes(m.free)), ("Swap", bytes(m.swapUsed) + " / " + bytes(m.swapTotal)),
                              ("Wired", bytes(m.wired))]
                }
            case .disk(let identifier):
                func disk(_ s: PerformanceSample) -> DiskSnapshot? { s.disks.first { $0.registryID == identifier } }
                guard let d = disk(current) else { continue }
                add("Disk", " \(diskIndex) · \(d.bsd)", "R  " + rate(d.readPerSecond), "W  " + rate(d.writePerSecond),
                    series(.rate) { disk($0).map { $0.readPerSecond + $0.writePerSecond } })
                diskIndex += 1
                if active == id {
                    brand = d.model
                    charts = [("Read", series(.rate) { disk($0)?.readPerSecond }),
                              ("Write", series(.rate) { disk($0)?.writePerSecond })]
                    values = [("Read rate", rate(d.readPerSecond)), ("Write rate", rate(d.writePerSecond)),
                              ("Active time", d.activePercent.map(percent) ?? "—"),
                              ("IOPS", d.iops.map { String(format: "%.1f", $0) } ?? "—"),
                              ("Disk read bytes", bytes(d.readBytes)), ("Disk write bytes", bytes(d.writtenBytes)),
                              ("Capacity", bytes(d.size)), ("Type", d.nvme ? "NVMe SSD" : d.solidState ? "SSD" : "HDD"),
                              ("System disk", d.systemDisk ? "Yes" : "No")]
                }
            case .network(let identifier):
                func nic(_ s: PerformanceSample) -> NetworkInterfaceSnapshot? { s.interfaces.first { $0.id == identifier } }
                guard let n = nic(current) else { continue }
                add("Network", " · " + n.name, "↑  " + rate(n.sendPerSecond), "↓  " + rate(n.receivePerSecond),
                    series(.rate) { nic($0).map { $0.sendPerSecond + $0.receivePerSecond } })
                if active == id {
                    brand = n.name
                    charts = [("Send", series(.rate) { nic($0)?.sendPerSecond }),
                              ("Receive", series(.rate) { nic($0)?.receivePerSecond })]
                    let speed = n.bitsPerSecond == 0 ? "—" : String(format: "%.1f Mbps", Double(n.bitsPerSecond) / 1e6)
                    values = [("Send rate", rate(n.sendPerSecond)), ("Receive rate", rate(n.receivePerSecond)),
                              ("Link speed", speed), ("IPv4", n.ipv4.joined(separator: ", ")),
                              ("IPv6", n.ipv6.joined(separator: ", ")), ("MAC", n.mac)]
                }
            case .gpu(let identifier):
                func gpu(_ s: PerformanceSample) -> GpuSnapshot? { s.gpus.first { $0.id == identifier } }
                guard let g = gpu(current) else { continue }
                add("GPU", " \(gpuIndex)", g.device.map(percent) ?? "—", bytes(g.inUse), series { gpu($0)?.device })
                gpuIndex += 1
                if active == id {
                    grid = 2
                    brand = g.name
                    charts = [("3D / Device", series { gpu($0)?.device }), ("Renderer", series { gpu($0)?.renderer }),
                              ("Tiler", series { gpu($0)?.tiler }),
                              ("GPU memory", series(.bytes) { gpu($0).map { Double($0.inUse) } })]
                    values = [("Allocated", bytes(g.allocated)), ("In use", bytes(g.inUse)),
                              ("3D / Device", g.device.map(percent) ?? "—"), ("Renderer", g.renderer.map(percent) ?? "—"),
                              ("Tiler", g.tiler.map(percent) ?? "—"), ("Model", g.name)]
                }
            case .io, .allDisks, .allNetworks:
                let network = id == .allNetworks
                func speeds(_ sample: PerformanceSample) -> (Double, Double)? {
                    if id == .io { return (sample.ioRead, sample.ioWrite) }
                    if network {
                        guard !sample.interfaces.isEmpty else { return nil }
                        return sample.interfaces.reduce((0, 0)) { ($0.0 + $1.receivePerSecond, $0.1 + $1.sendPerSecond) }
                    }
                    guard !sample.disks.isEmpty else { return nil }
                    return sample.disks.reduce((0, 0)) { ($0.0 + $1.readPerSecond, $0.1 + $1.writePerSecond) }
                }
                let a = network ? "Receive" : "Read", b = network ? "Send" : "Write"
                let first = speeds(current).map { rate($0.0) } ?? "—"
                let second = speeds(current).map { rate($0.1) } ?? "—"
                add(id == .io ? "I/O" : network ? "All networks" : "Aggregate disk", "", "↓  " + first, "↑  " + second,
                    series(.rate) { speeds($0).map { $0.0 + $0.1 } })
                if active == id {
                    charts = [(a, series(.rate) { speeds($0)?.0 }), (b, series(.rate) { speeds($0)?.1 })]
                    values = [(a, first), (b, second)]
                }
            case .allGPUs:
                func utilization(_ sample: PerformanceSample) -> Double? {
                    let data = sample.gpus.compactMap(\.device)
                    return data.isEmpty ? nil : data.reduce(0, +) / Double(data.count)
                }
                let used = bytes(current.gpus.reduce(0) { $0 &+ $1.inUse })
                let usage = utilization(current).map(percent) ?? "—"
                add("All GPUs", "", usage, used, series { utilization($0) })
                if active == id { values = [("GPU", usage), ("In use", used)] }
            }
        }
        rows = sidebar
        selection = active
        model = brand
        graphs = charts
        columns = grid
        stats = values
        composition = segments
    }
}

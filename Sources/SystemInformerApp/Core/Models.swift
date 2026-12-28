import Foundation

struct RingBuffer<Element> {
    let capacity: Int
    private var storage: [Element] = []
    private var head = 0

    init(capacity: Int) {
        precondition(capacity > 0)
        self.capacity = capacity
        storage.reserveCapacity(capacity)
    }

    var count: Int { storage.count }
    var elements: [Element] {
        guard head != 0 else { return storage }
        return Array(storage[head...] + storage[..<head])
    }

    mutating func append(_ value: Element) {
        if storage.count < capacity {
            storage.append(value)
        } else {
            storage[head] = value
            head = (head + 1) % capacity
        }
    }

    mutating func removeAll() {
        storage.removeAll(keepingCapacity: true)
        head = 0
    }
}
extension RingBuffer: Sendable where Element: Sendable {}

enum MonitorTab: String, Sendable, CaseIterable {
    case processes, services, network, disk, firewall, devices
    case startupApps = "startup_apps", appHistory = "app_history", ssdWrites = "ssd_writes"
}

struct ProcessIdentity: Hashable, Sendable {
    let pid: Int32
    let startMicros: UInt64
}

struct ProcessEntry: Sendable, Identifiable {
    let id: ProcessIdentity
    var pid: Int32 { id.pid }
    let parentPID: Int32
    let name, path, username: String
    let uid: UInt32
    let isWindowed: Bool
    let threads, niceValue: Int32
    let resident, virtualSize, footprint: UInt64
    let dedicatedBytes: UInt64?
    let cpuNs, gpuNs: UInt64
    let cpuPercent, gpuPercent: Double
    let readBytes, writtenBytes: UInt64?
    let readPerSecond, writePerSecond: Double
}

struct CpuSnapshot: Sendable {
    let brand: String
    let performanceCores, efficiencyCores: Int
    let usage: Double
    let coreUsage: [Double]
}

struct MemorySnapshot: Sendable {
    let total, free, active, inactive, wired, compressed, speculative, purgeable: UInt64
    let swapTotal, swapUsed, pageIns, pageOuts: UInt64
    var used: UInt64 { min(total, active + wired + compressed) }
}

struct DiskSnapshot: Sendable, Identifiable {
    let id, bsd, model, serial: String
    let registryID, size: UInt64
    let solidState, nvme: Bool
    let systemDisk: Bool
    let operations, busyNs: UInt64?
    let iops, activePercent: Double?
    let temperatureC: Int?
    let smartBytes: UInt64?
    let readBytes, writtenBytes: UInt64
    let readPerSecond, writePerSecond: Double
}

struct NetworkInterfaceSnapshot: Sendable, Identifiable {
    let id: UInt32
    let name, mac: String
    let ipv4, ipv6: [String]
    let up, running: Bool
    let bitsPerSecond, received, sent, packetsIn, packetsOut: UInt64
    let receivePerSecond, sendPerSecond: Double
}

struct GpuSnapshot: Sendable, Identifiable {
    let id: UInt64
    let name: String
    let device, renderer, tiler: Double?
    let allocated, inUse: UInt64
}

struct SocketEntry: Sendable {
    let pid, fd: Int32
    let tcp: Bool
    let local, remote: String
    let localPort, remotePort: UInt16
    let state: Int32?
}

struct ServiceEntry: Sendable {
    enum Domain: Sendable { case system, user }
    let domain: Domain
    let label: String
    let plist: URL?
    let pid: Int32?
    let enabled: Bool
    let loaded: Bool
}

struct StartupEntry: Sendable {
    enum Source: Sendable { case service(ServiceEntry), loginItem, mainApp }
    let name: String
    let url: URL?
    let enabled: Bool
    let source: Source
}

struct DeviceEntry: Sendable, Identifiable, Equatable {
    let id: UInt64
    let category, name, driver, path: String
}

struct FirewallStatus: Sendable {
    let application, packetFilter: String?
    var applicationEnabled: Bool? {
        guard let text = application?.lowercased() else { return nil }
        if text.contains("disabled") { return false }
        return text.contains("enabled") ? true : nil
    }
    var packetFilterEnabled: Bool? {
        guard let text = packetFilter?.lowercased() else { return nil }
        if text.contains("status: disabled") { return false }
        return text.contains("status: enabled") ? true : nil
    }
}

struct AppHistoryEntry: Codable, Sendable {
    let application: String
    var cpuNs: UInt64 = 0
    var writtenBytes: UInt64 = 0
    var receivedBytes: UInt64 = 0
    var sentBytes: UInt64 = 0
}

struct SsdDailyRecord: Sendable, Hashable {
    enum Kind: String, Sendable { case disk, process, offline }
    let day: String
    let kind: Kind
    let name: String
    let bytes: UInt64
}

struct PerformanceSample: Sendable {
    let ioRead, ioWrite: Double
    let uptime: TimeInterval
    let date: Date
    let cpu: CpuSnapshot
    let memory: MemorySnapshot
    let disks: [DiskSnapshot]
    let interfaces: [NetworkInterfaceSnapshot]
    let gpus: [GpuSnapshot]
}

struct SystemSnapshot: Sendable {
    let performance: PerformanceSample
    let processes: [ProcessEntry]
    let sockets: [SocketEntry]
    let devices: [DeviceEntry]
    let history: [PerformanceSample]
    let appHistory: [AppHistoryEntry]
    let appTrafficAvailable: Bool
    let ssdWrites: [SsdDailyRecord]
    let storageError: String?
}

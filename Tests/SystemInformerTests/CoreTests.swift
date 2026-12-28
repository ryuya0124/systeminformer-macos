import Security
import XCTest
@testable import SystemInformer

final class CoreTests: XCTestCase {
    @MainActor
    func testDefaults() throws {
        let suite = "SystemInformerTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(AppSettings.defaultEnableThemeSupport, 1)
        XCTAssertEqual(AppSettings.defaultThemeMode, 0)
        XCTAssertEqual(AppSettings.defaultTaskManagerColors, 1)
        XCTAssertEqual(AppSettings.defaultHideOnClose, 0)
        XCTAssertEqual(AppSettings.defaultSysInfoShowAggregateSections, 0)
        XCTAssertTrue(settings.enableThemeSupport)
        XCTAssertEqual(settings.themeMode, 0)
        XCTAssertTrue(settings.taskManagerColors)
        XCTAssertFalse(settings.hideOnClose)
        XCTAssertFalse(settings.sysInfoShowAggregateSections)
        XCTAssertTrue(settings.groupProcessesByWindow)
        XCTAssertFalse(settings.showProcessTree)
        XCTAssertEqual(settings.refreshIntervalMs, 1000)
        settings.refreshIntervalMs = 2000
        XCTAssertEqual(AppSettings(defaults: defaults).refreshIntervalMs, 2000)
    }

    @MainActor
    func testLocalization() async throws {
        let suite = "SystemInformerTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = LocalizationManager(settings: AppSettings(defaults: defaults))
        try await manager.load(bundle: Bundle(for: AppDelegate.self))
        XCTAssertEqual(manager.catalogs.count, 22)
        XCTAssertTrue(manager.catalogs.values.allSatisfy { !$0.messages.isEmpty })
        XCTAssertEqual(manager.resolve(["ja-JP"]), "ja")
        XCTAssertEqual(manager.resolve(["zh-Hant-HK"]), "zh-HK")
        XCTAssertEqual(manager.resolve(["pt-PT"]), "pt-PT")
        manager.select("ja")
        XCTAssertEqual(manager.translate("Processes"), "プロセス")
        XCTAssertEqual(manager.translate("Memory"), "メモリ")
        XCTAssertEqual(manager.translate("Startup Apps"), "スタートアップ アプリ")
        XCTAssertEqual(manager.translate("unknown-key"), "unknown-key")
        manager.select("en")
        XCTAssertEqual(manager.translate("Processes"), "Processes")
        XCTAssertEqual(manager.translate("Startup Apps"), "Startup Apps")
    }

    func testRingBuffer() {
        var ring = RingBuffer<Int>(capacity: 3)
        XCTAssertTrue(ring.elements.isEmpty)
        for number in 1...8 { ring.append(number) }
        XCTAssertEqual(ring.count, 3)
        XCTAssertEqual(ring.elements, [6, 7, 8])
        ring.removeAll()
        ring.append(9)
        XCTAssertEqual(ring.elements, [9])
    }
}

extension CoreTests {
    private func temporaryDirectory() throws -> URL {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    private func counter(_ raw: UInt64, _ smart: UInt64? = nil, boot: String = "a",
                         id: String = "ssd1") -> SsdWriteTracker.Counter {
        .init(id: id, bootID: boot, registryID: 101, written: raw, smart: smart)
    }

    func testAppendIntervalShutdownAndReplay() throws {
        let file = try temporaryDirectory().appendingPathComponent("writes.tsv")
        let tracker = try SsdWriteTracker(url: file, uptime: 0)
        let today = Date()
        let tomorrow = today.addingTimeInterval(86400)
        let app = "a%09b\tc\nd"
        tracker.record(at: today, disks: [counter(100)], processDeltas: [:])
        tracker.record(at: today, disks: [counter(120)], processDeltas: [app: 12])
        try tracker.flush(at: 1799)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        try tracker.flush(at: 1800)
        let initial = try Data(contentsOf: file)
        XCTAssertFalse(initial.isEmpty)
        tracker.record(at: tomorrow, disks: [counter(170)], processDeltas: [app: 18])
        try tracker.flush(at: 1810, force: true)
        let appended = try Data(contentsOf: file)
        XCTAssertTrue(appended.starts(with: initial))
        XCTAssertGreaterThan(appended.count, initial.count)
        try tracker.flush(at: 1811, force: true)
        XCTAssertEqual(appended, try Data(contentsOf: file))
        let reloaded = try SsdWriteTracker(url: file)
        XCTAssertEqual(reloaded.records(), tracker.records())
        XCTAssertEqual(reloaded.records().filter { $0.name == app }.map(\.bytes), [12, 18])
        XCTAssertEqual(reloaded.records().filter { $0.kind == .disk }.map(\.bytes), [20, 50])
    }

    func testOfflineSmartAndRawCounters() throws {
        let file = try temporaryDirectory().appendingPathComponent("writes.tsv")
        let date = Date()
        let tracker = try SsdWriteTracker(url: file)
        tracker.record(at: date, disks: [counter(900, 10_000), counter(400, id: "ssd2"),
                                         counter(1000, id: "ssd3"), counter(800, id: "ssd4")], processDeltas: [:])
        try tracker.flush(at: 1, force: true)
        let resumed = try SsdWriteTracker(url: file)
        resumed.record(at: date, disks: [counter(10, 10_555, boot: "b"), counter(430, id: "ssd2"),
                                        counter(1100, boot: "b", id: "ssd3"), counter(10, id: "ssd4")], processDeltas: [:])
        resumed.record(at: date, disks: [counter(60, 10_600, boot: "b")], processDeltas: [:])
        let offline = resumed.records().filter { $0.kind == .offline }
        XCTAssertEqual(offline.map(\.bytes), [555, 30])
        XCTAssertEqual(resumed.records().filter { $0.kind == .disk }.map(\.bytes), [50])
        try resumed.flush(at: 2, force: true)
        let again = try SsdWriteTracker(url: file)
        again.record(at: date, disks: [counter(60, 10_600, boot: "b")], processDeltas: [:])
        XCTAssertEqual(again.records(), resumed.records())
    }

    func testHistoryResetAndInterruptedAppend() throws {
        let file = try temporaryDirectory().appendingPathComponent("apps.tsv")
        let store = try AppHistoryStore(url: file)
        store.record(AppHistoryEntry(application: "Safari", cpuNs: 55, writtenBytes: 9, receivedBytes: 6, sentBytes: 8))
        try store.flush()
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("\nbegin\t2\nSafari\t11\t2\t0\t1\n".utf8))
        try handle.close()
        let reloaded = try AppHistoryStore(url: file)
        let app = try XCTUnwrap(reloaded.entries().first)
        XCTAssertEqual(app.cpuNs, 55)
        XCTAssertEqual(app.writtenBytes, 9)
        XCTAssertEqual(app.receivedBytes, 6)
        XCTAssertEqual(app.sentBytes, 8)
        try reloaded.reset()
        XCTAssertTrue(try AppHistoryStore(url: file).entries().isEmpty)
    }

    func testCounterMath() {
        XCTAssertEqual(SampleMath.percent(500_000_000, seconds: 2, cores: 2), 12.5)
        XCTAssertEqual(SampleMath.percent(100, seconds: 0), 0)
        XCTAssertEqual(SampleMath.delta(55, 100), 0)
        XCTAssertEqual(SampleMath.networkDelta(4, 4_294_967_290, wide: false), 10)
        XCTAssertEqual(SampleMath.networkDelta(4, 4_294_967_290, wide: true), 0)
        let delta = SampleMath.ticks(SITicks(user: 1, system: 2, idle: 8, nice: 0),
                                     SITicks(user: UInt32.max, system: 1, idle: 1, nice: 0))
        XCTAssertEqual(delta.busy, 3)
        XCTAssertEqual(delta.total, 10)
    }

    func testNativeCPUAndMemory() throws {
        let cpu = nativeRows(si_cpu_ticks) { $0 }
        XCTAssertFalse(cpu.isEmpty)
        XCTAssertTrue(cpu.contains { $0.user > 0 || $0.idle > 0 })
        let hardware = si_hardware()
        XCTAssertFalse(nativeString(hardware.brand).isEmpty)
        XCTAssertGreaterThan(hardware.performanceCores, 0)
        let memory = si_memory()
        XCTAssertEqual(memory.total, ProcessInfo.processInfo.physicalMemory)
        XCTAssertGreaterThan(memory.active, 0)
        XCTAssertGreaterThan(memory.wired, 0)
        XCTAssertLessThanOrEqual(memory.swapUsed, memory.swapTotal)
    }

    func testNativeProcessesAndFiles() throws {
        let processes = nativeRows(si_processes) { ($0.pid, $0.resident, nativeString($0.name)) }
        let own = try XCTUnwrap(processes.first { $0.0 == getpid() })
        XCTAssertGreaterThan(own.1, 0)
        XCTAssertFalse(own.2.isEmpty)
        XCTAssertNotNil(ProcessDetails.read(getpid()))
        let file = try temporaryDirectory().appendingPathComponent("probe.txt")
        try Data().write(to: file)
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let files = nativeRows({ si_files(getpid(), $0) }) { ($0.fd, nativeString($0.path)) }
        XCTAssertTrue(files.contains { $0.0 == handle.fileDescriptor && $0.1.hasSuffix("/probe.txt") })
    }

    func testNativeStorageNetworkGPU() throws {
        let disks = nativeRows({ si_disks(false, $0) }) { $0 }
        XCTAssertTrue(disks.contains { $0.size > 0 && nativeString($0.bsd).hasPrefix("disk") })
        let interfaces = nativeRows(si_interfaces) { $0 }
        XCTAssertTrue(interfaces.contains { nativeString($0.name) == "lo0" && $0.up })
        XCTAssertTrue(interfaces.contains { $0.received > 0 || $0.sent > 0 })
        let gpus = nativeRows(si_gpus) { $0 }
        let gpu = try XCTUnwrap(gpus.first)
        XCTAssertFalse(nativeString(gpu.name).isEmpty)
        XCTAssertTrue((0...100).contains(gpu.device))
        XCTAssertGreaterThan(gpu.allocated, 0)
        XCTAssertFalse(nativeRows(si_devices) { $0.registryID }.isEmpty)
    }

    func testOperationValidation() {
        for invalid in ["", "-a", "gui/501", "name;whoami", "..", "label\n", "x\u{0}y"] {
            XCTAssertNil(ServiceAction.start.arguments(label: invalid, domain: "system"))
        }
        XCTAssertEqual(ServiceAction.stop.arguments(label: "net.example.agent", domain: "system"),
                       ["kill", "SIGTERM", "system/net.example.agent"])
        XCTAssertEqual(ProcessControl.signal(0, SIGTERM), EINVAL)
        XCTAssertEqual(ProcessControl.priority(-1, 0), EINVAL)
        XCTAssertEqual(ProcessControl.signal(getpid(), SIGSTOP), EINVAL)
        XCTAssertEqual(ProcessControl.priority(1234, 21), EINVAL)
    }
}

extension CoreTests {
    @MainActor
    func testSamplingAndTermination() async throws {
        let folder = try temporaryDirectory()
        let monitor = SystemMonitorEngine(directory: folder)
        await monitor.setVisible(tab: .devices, performance: true)
        let (stream, producer) = AsyncStream.makeStream(of: SystemSnapshot.self, bufferingPolicy: .bufferingNewest(1))
        let timeout = Task {
            try await Task.sleep(for: .seconds(12))
            producer.finish()
        }
        defer { timeout.cancel() }
        await monitor.start(intervalMs: 250, groupByWindow: false) { snapshot in
            producer.yield(snapshot)
            if snapshot.history.count == 2 { producer.finish() }
        }
        var latest: SystemSnapshot?
        for await snapshot in stream { latest = snapshot }
        let sample = try XCTUnwrap(latest)
        XCTAssertNil(sample.storageError)
        XCTAssertEqual(sample.history.count, 2)
        XCTAssertGreaterThan(sample.performance.cpu.usage, 0)
        XCTAssertLessThanOrEqual(sample.performance.cpu.usage, 100)
        XCTAssertFalse(sample.performance.disks.isEmpty)
        XCTAssertFalse(sample.performance.interfaces.isEmpty)
        XCTAssertFalse(sample.performance.gpus.isEmpty)
        XCTAssertFalse(sample.devices.isEmpty)
        XCTAssertTrue(sample.sockets.isEmpty)
        XCTAssertTrue(sample.processes.contains { $0.pid == getpid() })
        let file = folder.appendingPathComponent("ssd-writes.tsv")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        try await monitor.stop()
        if sample.performance.disks.contains(where: \.solidState) {
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        }
        XCTAssertFalse(try AppHistoryStore(url: folder.appendingPathComponent("app-history.tsv")).entries().isEmpty)
    }

    func testBundleLayout() throws {
        let app = Bundle(for: AppDelegate.self)
        let contents = app.bundleURL.appendingPathComponent("Contents")
        let plist = contents.appendingPathComponent("Library/LaunchDaemons/\(helperServiceName).plist")
        let data = try Data(contentsOf: plist)
        let payload = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(payload["Label"] as? String, helperServiceName)
        XCTAssertEqual((payload["MachServices"] as? [String: Bool])?[helperServiceName], true)
        let program = try XCTUnwrap(payload["BundleProgram"] as? String)
        XCTAssertEqual(program, "Contents/Library/LaunchServices/" + helperServiceName)
        let helper = app.bundleURL.appendingPathComponent(program)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: helper.path))
        XCTAssertEqual(app.bundleIdentifier, applicationIdentifier)
        XCTAssertEqual(app.urls(forResourcesWithExtension: "json", subdirectory: "Localization")?.count, 22)
    }

    func testFirewallParsing() {
        let status = FirewallStatus(application: "Firewall is enabled. (State = 1)",
                                    packetFilter: "Status: Disabled for 1 day")
        XCTAssertEqual(status.applicationEnabled, true)
        XCTAssertEqual(status.packetFilterEnabled, false)
        XCTAssertNil(FirewallStatus(application: nil, packetFilter: nil).packetFilterEnabled)
    }
}

extension CoreTests {
    func testLocalSocketEnumeration() throws {
        let udp = socket(AF_INET, SOCK_DGRAM, 0)
        let tcp = socket(AF_INET6, SOCK_STREAM, 0)
        defer {
            if udp >= 0 { close(udp) }
            if tcp >= 0 { close(tcp) }
        }
        XCTAssertGreaterThanOrEqual(udp, 0)
        XCTAssertGreaterThanOrEqual(tcp, 0)
        let rows = nativeRows({ si_sockets(getpid(), $0) }) { $0 }
        let ipv4 = try XCTUnwrap(rows.first { $0.fd == udp })
        XCTAssertFalse(ipv4.tcp)
        XCTAssertEqual(nativeString(ipv4.local), "0.0.0.0")
        XCTAssertEqual(ipv4.localPort, 0)
        let ipv6 = try XCTUnwrap(rows.first { $0.fd == tcp })
        XCTAssertTrue(ipv6.tcp)
        XCTAssertEqual(nativeString(ipv6.local), "::")
        XCTAssertEqual(ipv6.state, 0)
    }

    #if DEBUG
    func testLocalPeerSignatures() throws {
        let app = Bundle(for: AppDelegate.self).bundleURL
        let helper = app.appendingPathComponent("Contents/Library/LaunchServices/" + helperServiceName)
        for (url, expected) in [(app, applicationIdentifier), (helper, helperServiceName)] {
            let identity = try XCTUnwrap(PeerIdentity.developmentRequirement(identifier: expected, localPeer: url))
            XCTAssertTrue(identity.requiresSameUser)
            var rule: SecRequirement?
            XCTAssertEqual(SecRequirementCreateWithString(identity.rule as CFString, [], &rule), errSecSuccess)
            var code: SecStaticCode?
            XCTAssertEqual(SecStaticCodeCreateWithPath(url as CFURL, [], &code), errSecSuccess)
            XCTAssertEqual(SecStaticCodeCheckValidity(try XCTUnwrap(code), [], try XCTUnwrap(rule)), errSecSuccess)
            XCTAssertNil(PeerIdentity.developmentRequirement(identifier: "invalid.identifier", localPeer: url))
        }
    }
    #endif
}

extension CoreTests {
    func testAppGrouping() {
        let bundle = "/Applications/Example.app"
        XCTAssertEqual(AppHistoryStore.applicationName(for: bundle + "/Contents/MacOS/Example"), bundle)
        XCTAssertEqual(AppHistoryStore.applicationName(for: bundle + "/Contents/Helpers/Child.app/Contents/MacOS/Child"), bundle)
        XCTAssertEqual(AppHistoryStore.applicationName(for: "/usr/bin/sample"), "/usr/bin/sample")
    }

    @MainActor
    func testDefaultSampling() async throws {
        let folder = try temporaryDirectory()
        let engine = SystemMonitorEngine(directory: folder)
        let (stream, producer) = AsyncStream.makeStream(of: SystemSnapshot.self, bufferingPolicy: .bufferingNewest(1))
        let timeout = Task {
            try await Task.sleep(for: .seconds(12))
            producer.finish()
        }
        defer { timeout.cancel() }
        await engine.start { snapshot in
            producer.yield(snapshot)
            producer.finish()
        }
        var iterator = stream.makeAsyncIterator()
        let result = await iterator.next()
        try await engine.stop()
        let first = try XCTUnwrap(result)
        XCTAssertFalse(first.processes.isEmpty)
        XCTAssertTrue(first.processes.allSatisfy { $0.cpuPercent == 0 && $0.writePerSecond == 0 })
        XCTAssertTrue(first.devices.isEmpty)
        XCTAssertTrue(first.sockets.isEmpty)
        XCTAssertTrue(first.performance.interfaces.isEmpty)
        XCTAssertTrue(first.performance.gpus.isEmpty)
        XCTAssertEqual(first.history.count, 1)
    }
}

extension CoreTests {
    @MainActor
    func testLaunchdInventoryWithoutChanges() async throws {
        let provider = LaunchdAndStartupProvider()
        let services = await provider.services()
        XCTAssertTrue(services.contains { $0.domain == .system && $0.plist != nil })
        XCTAssertTrue(services.contains { $0.domain == .user && $0.plist != nil })
        let items = try await provider.startupItems(services: services, includeLoginItems: false)
        XCTAssertTrue(items.contains { item in
            if case .mainApp = item.source { return true }
            return false
        })
    }
}

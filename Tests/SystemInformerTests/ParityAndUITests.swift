import AppKit
import XCTest
@testable import SystemInformer

final class ParityAndUITests: XCTestCase {
    private struct Contract: Decodable {
        struct Tab: Decodable { let id, key, macosAnchor: String }
        let tabs: [String: [Tab]]
        let themePalette: [String: [String: String]]
    }
    private var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }
    private func contract() throws -> Contract {
        try JSONDecoder().decode(Contract.self, from: Data(contentsOf: root.appending(path: "parity/feature-parity.json")))
    }

    func testEveryPaletteEntryByName() throws {
        let expected = try contract().themePalette
        for (name, colors) in ["dark": ThemePalette.dark, "light": ThemePalette.light] {
            var actual: [String: String] = [:]
            for field in Mirror(reflecting: colors).children {
                actual[try XCTUnwrap(field.label)] = String(format: "#%06X", try XCTUnwrap(field.value as? UInt32))
            }
            XCTAssertEqual(actual, expected[name])
        }
    }

    @MainActor func testTabContractAndJapanese() async throws {
        let suite = "SystemInformerTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = LocalizationManager(settings: AppSettings(defaults: defaults))
        try await manager.load(bundle: Bundle(for: AppDelegate.self))
        let tabs = try contract().tabs
        for (name, row) in [("topRow", MonitorTab.topRow), ("bottomRow", MonitorTab.bottomRow)] {
            let expected = try XCTUnwrap(tabs[name])
            XCTAssertEqual(row.map(\.rawValue), expected.map(\.id))
            XCTAssertEqual(row.map(\.titleKey), expected.map(\.key))
            for tab in expected { XCTAssertTrue(FileManager.default.fileExists(atPath: root.appending(path: tab.macosAnchor).path)) }
        }
        let all = MonitorTab.topRow + MonitorTab.bottomRow
        for language in manager.catalogs.keys {
            manager.select(language)
            XCTAssertEqual(manager.language, language)
            XCTAssertNotNil(manager.catalogs[language]?.messages["Privileged helper"])
            XCTAssertNotNil(manager.catalogs[language]?.messages["Hide on close"])
            XCTAssertTrue(all.allSatisfy { !manager.translate($0.titleKey).isEmpty })
        }
        manager.select("ja")
        XCTAssertEqual(all.map { manager.translate($0.titleKey) },
            ["スタートアップ アプリ", "デバイス", "プロセス", "サービス", "ネットワーク", "ディスク", "ファイアウォール", "アプリ履歴", "SSD 書き込み"])
    }

    func testFormatters() {
        XCTAssertEqual(Formatters.bytes(0), "0 B")
        XCTAssertEqual(Formatters.bytes(1023), "1023 B")
        XCTAssertEqual(Formatters.bytes(1024), "1.00 kB")
        XCTAssertEqual(Formatters.rate(1_572_864), "1.50 MB/s")
        XCTAssertEqual(Formatters.bytes(1 << 30), "1.00 GB")
        XCTAssertEqual(Formatters.bytes(1 << 40), "1.00 TB")
        XCTAssertEqual(Formatters.percent(4.1251), "4.13%")
        XCTAssertEqual(Formatters.share(1, 4), "25.00%")
        XCTAssertEqual(Formatters.share(1, 0), "—")
        XCTAssertEqual(Formatters.rate(.nan), "—")
        XCTAssertEqual(Formatters.uptime(0), "00:00:00")
        XCTAssertEqual(Formatters.uptime(93784), "1:02:03:04")
    }

    func testGraphScaleAndHover() {
        let data = GraphSeries([nil, -1, 1, .infinity, 2048], unit: .rate)
        XCTAssertEqual(data.values, [nil, nil, 1, nil, 2048])
        XCTAssertEqual(data.maximum, 2048)
        XCTAssertEqual(data.tooltip(at: 0.5), "1 B/s")
        XCTAssertEqual(data.tooltip(at: 1), "2.00 kB/s")
        XCTAssertNil(GraphSeries([]).tooltip(at: 0))
        let end = Date()
        let timed = GraphSeries([50, 60], dates: [end.addingTimeInterval(-30), end])
        XCTAssertEqual(timed.position(0), 0.5, accuracy: 0.001)
        XCTAssertNil(timed.tooltip(at: 0.1))
        XCTAssertEqual(timed.maximum, 100)
    }

    @MainActor func testGraphViewPauseAndResume() throws {
        let graph = TaskManagerGraphView()
        graph.frame = NSRect(x: 0, y: 0, width: 320, height: 160)
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: 320, height: 160, bitsPerComponent: 8,
            bytesPerRow: 320 * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let pixels = UnsafeRawBufferPointer(start: bitmap.data, count: 320 * 160 * 4)
        let previous = NSGraphicsContext.current
        defer { NSGraphicsContext.current = previous }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: true)
        graph.paused = true
        graph.update(GraphSeries([5, 10]), color: ThemePalette.dark.graphCpuPrimary)
        graph.update(GraphSeries([10, 25]), color: ThemePalette.light.graphCpuPrimary)
        graph.draw(graph.bounds)
        XCTAssertTrue(pixels.allSatisfy { $0 == 0 })
        XCTAssertEqual(graph.series.values, [10, 25])
        graph.paused = false
        graph.draw(graph.bounds)
        XCTAssertTrue(pixels.contains { $0 != 0 })
        XCTAssertGreaterThan(Set(pixels).count, 10)
    }

    func testSearchAndFirewall() {
        XCTAssertTrue(SearchFilter(text: "finder").predicate()("Finder"))
        XCTAssertFalse(SearchFilter(text: "finder", caseSensitive: true).predicate()("Finder"))
        XCTAssertTrue(SearchFilter(text: "^f.nd", regularExpression: true).predicate()("Finder"))
        XCTAssertFalse(SearchFilter(text: "[", regularExpression: true).predicate()("Finder"))
        let rules = FirewallTabView.parse("Total number of apps = 1\n1 : /Applications/Example.app\n ( Allow incoming connections )")
        XCTAssertEqual(rules.first?.values, ["Example.app", "Allow incoming connections", "/Applications/Example.app"])
    }

    func testDailyReconciliationAndAppScope() {
        let records: [SsdDailyRecord] = [
            .init(day: "2026-12-28", kind: .disk, name: "A", bytes: 64),
            .init(day: "2026-12-28", kind: .offline, name: "A", bytes: 32),
            .init(day: "2026-12-28", kind: .disk, name: "B", bytes: 72),
            .init(day: "2026-12-28", kind: .process, name: "X.app/Contents/MacOS/X", bytes: 10),
            .init(day: "2026-12-28", kind: .process, name: "X.app/Contents/Helpers/Y", bytes: 8)
        ]
        let summary = WriteSummary(records: records, disk: "A", day: nil, filter: SearchFilter())
        XCTAssertEqual(summary.days.first?.values, ["2026-12-28", "64 B", "32 B", "96 B"])
        XCTAssertEqual(summary.ranking.first?.values, ["1", "X.app", "18 B"])
    }

    func testInspectorAndServiceRestart() {
        XCTAssertFalse(ProcessInspection.threads(getpid()).isEmpty)
        XCTAssertEqual(ServiceAction.restart.arguments(label: "org.example.job", domain: "system"),
                       ["kickstart", "-k", "system/org.example.job"])
    }

    @MainActor func testVisibilityAndPerformanceLayout() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = SystemMonitorEngine(directory: folder)
        let (stream, sink) = AsyncStream.makeStream(of: SystemSnapshot.self)
        let timeout = Task { try await Task.sleep(for: .seconds(15)); sink.finish() }
        defer { timeout.cancel() }
        await engine.setVisible(tab: .network, performance: true)
        await engine.start(intervalMs: 60_000) { sink.yield($0) }
        var iterator = stream.makeAsyncIterator()
        let first = await iterator.next()
        let sample = try XCTUnwrap(first)
        let content = PerformanceContent(snapshot: sample, selected: .cpu, perCore: true, aggregates: false)
        XCTAssertEqual(content.graphs.count, sample.performance.cpu.coreUsage.count)
        XCTAssertEqual(Array(content.rows.prefix(2).map(\.id)), [.cpu, .memory])
        XCTAssertFalse(content.rows.contains { $0.id == .io })
        let gpu = try XCTUnwrap(sample.performance.gpus.first)
        let detail = PerformanceContent(snapshot: sample, selected: .gpu(gpu.id), perCore: false, aggregates: true)
        XCTAssertEqual(detail.graphs.count, 4)
        XCTAssertEqual(detail.columns, 2)
        let view = PerformanceDetail(frame: NSRect(x: 0, y: 0, width: 640, height: 500))
        view.update(detail, perCore: false)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.graphs.count, 4)
        for (index, graph) in view.graphs.enumerated() {
            XCTAssertTrue(view.bounds.contains(graph.frame))
            XCTAssertGreaterThan(graph.frame.width, 200)
            XCTAssertGreaterThan(graph.frame.height, 100)
            for other in view.graphs.prefix(index) { XCTAssertFalse(graph.frame.intersects(other.frame)) }
        }
        XCTAssertEqual(Array(detail.rows.suffix(4).map(\.id)), [.io, .allDisks, .allNetworks, .allGPUs])
        await engine.setVisible(tab: nil, performance: false)
        await engine.refresh()
        let next = await iterator.next()
        let hidden = try XCTUnwrap(next)
        XCTAssertTrue(hidden.performance.gpus.isEmpty)
        XCTAssertTrue(hidden.performance.interfaces.isEmpty)
        XCTAssertTrue(hidden.devices.isEmpty)
        XCTAssertTrue(hidden.sockets.isEmpty)
        try await engine.saveNow()
        try await engine.stop()
        sink.finish()
    }
}

extension ParityAndUITests {
    @MainActor func testTableKeepsIdentityAndScroll() throws {
        let pane = DataTable([("Name", 200), ("PID", 130)])
        pane.frame = NSRect(x: 0, y: 0, width: 340, height: 190)
        let rows = (0..<100).map { TableRow(String($0), ["P", String($0)]) }
        pane.update(rows)
        pane.layoutSubtreeIfNeeded()
        pane.table.selectRowIndexes(IndexSet(integer: 35), byExtendingSelection: false)
        pane.table.scrollRowToVisible(35)
        let offset = pane.contentView.bounds.origin
        pane.update(rows.reversed())
        XCTAssertEqual(pane.selectedID, "35")
        XCTAssertEqual(pane.table.selectedRow, 64)
        XCTAssertEqual(pane.contentView.bounds.origin, offset)
        pane.update(Array(rows.prefix(12)))
        XCTAssertNil(pane.selectedID)
    }

    @MainActor func testInactivePanesDoNotStartJobs() {
        let engine = SystemMonitorEngine()
        let panes: [MonitorPane] = [
            ProcessesTabView(engine: engine), ServicesTabView(engine: engine), DiskTabView(engine: engine),
            NetworkTabView(engine: engine), AppHistoryTabView(engine: engine), SsdWritesTabView(engine: engine),
            FirewallTabView(engine: engine), StartupAppsTabView(engine: engine), DevicesTabView(engine: engine)
        ]
        for pane in panes {
            pane.frame = NSRect(x: 0, y: 0, width: 1140, height: 600)
            pane.layoutSubtreeIfNeeded()
            XCTAssertFalse(pane.active)
            XCTAssertNil(pane.job)
            XCTAssertEqual(pane.subviews.first?.frame.width ?? 0, pane.bounds.width, accuracy: 24)
        }
    }
}

extension ParityAndUITests {
    @MainActor func testProcessOutlineKeepsExpansionAndIdentity() throws {
        func process(_ pid: Int32, start: UInt64 = 1, window: Bool = false) -> ProcessEntry {
            ProcessEntry(id: .init(pid: pid, startMicros: start), parentPID: 1, name: "P\(pid)", path: "",
                         username: "test", uid: 501, isWindowed: window, threads: 1, niceValue: 0,
                         resident: 1024, virtualSize: 4096, footprint: 512, dedicatedBytes: 256, cpuNs: 0, gpuNs: 0,
                         cpuPercent: 1, gpuPercent: 0, readBytes: 512, writtenBytes: 512, readPerSecond: 128, writePerSecond: 128)
        }
        let pane = ProcessesTabView(engine: SystemMonitorEngine())
        pane.frame = NSRect(x: 0, y: 0, width: 1100, height: 350)
        pane.layoutSubtreeIfNeeded()
        let scroll = try XCTUnwrap(pane.subviews.first as? NSScrollView)
        let outline = try XCTUnwrap(scroll.documentView as? NSOutlineView)
        var processes = [process(5, window: true)] + (10..<80).map { process(Int32($0)) }
        let list = ProcessList(processes, filter: SearchFilter(), column: 1, ascending: true)
        pane.apply(list, groupedByWindow: true)
        XCTAssertEqual(outline.numberOfRows, processes.count + 2)
        XCTAssertGreaterThanOrEqual(outline.headerView?.frame.height ?? 0, 40)
        XCTAssertEqual((outline.tableColumns[6].headerCell as? ColumnHeader)?.total, Formatters.bytes(71 * 256))
        let top = try XCTUnwrap(outline.item(atRow: 0))
        outline.collapseItem(top)
        outline.selectRowIndexes(IndexSet(integer: 20), byExtendingSelection: false)
        outline.scrollRowToVisible(20)
        let selected = try XCTUnwrap(outline.item(atRow: 20) as? NSObject)
        let origin = scroll.contentView.bounds.origin
        pane.apply(ProcessList(processes, filter: SearchFilter(), column: 1, ascending: false), groupedByWindow: true)
        XCTAssertFalse(outline.isItemExpanded(top))
        XCTAssertEqual(outline.item(atRow: outline.selectedRow) as? NSObject, selected)
        XCTAssertEqual(scroll.contentView.bounds.origin, origin)
        processes = processes.map { process($0.pid, start: 2, window: $0.isWindowed) }
        pane.apply(ProcessList(processes, filter: SearchFilter(), column: 1, ascending: false), groupedByWindow: true)
        XCTAssertEqual(outline.selectedRow, -1)
    }
}

extension ParityAndUITests {
    @MainActor func testCompactMainLayoutAndTabSwitching() throws {
        let main = MainWindowController(engine: SystemMonitorEngine(), panel: nil)
        // ウィンドウが通常提供する固定の外寸を画面外の検証にも与える。
        main.content.frame = NSRect(x: 0, y: 0, width: 1150, height: 740)
        main.content.width(1150).height(740)
        main.content.layoutSubtreeIfNeeded()
        let root = try XCTUnwrap(main.content.subviews.first as? NSStackView)
        XCTAssertEqual(root.arrangedSubviews.count, 5)
        XCTAssertEqual((root.arrangedSubviews[1] as? NSStackView)?.arrangedSubviews.count, 2)
        XCTAssertEqual((root.arrangedSubviews[2] as? NSStackView)?.arrangedSubviews.count, 7)
        XCTAssertEqual(main.current, .processes)
        for tab in MonitorTab.allCases {
            main.select(tab)
            main.content.layoutSubtreeIfNeeded()
            XCTAssertEqual(main.current, tab)
            let host = root.arrangedSubviews[3]
            XCTAssertEqual(host.subviews.count, 1)
            XCTAssertGreaterThan(host.frame.height, 520)
            XCTAssertEqual(host.frame.width, main.content.frame.width, accuracy: 1)
        }
    }
}

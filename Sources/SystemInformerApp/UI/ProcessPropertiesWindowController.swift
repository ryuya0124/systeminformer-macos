import AppKit

enum ProcessInspection {
    static func files(_ pid: Int32) -> [TableRow] {
        nativeRows({ si_files(pid, $0) }) { row in
            let path = nativeString(row.path)
            return TableRow("\(row.fd)/\(path)", [String(row.fd), path])
        }
    }
    static func sockets(_ pid: Int32) -> [TableRow] {
        nativeRows({ si_sockets(pid, $0) }) { row in
            let item = SocketEntry(pid: pid, fd: row.fd, tcp: row.tcp, local: nativeString(row.local),
                                   remote: nativeString(row.remote), localPort: row.localPort,
                                   remotePort: row.remotePort, state: row.tcp ? row.state : nil)
            return TableRow("\(row.fd)/\(item.localAddress)/\(item.remoteAddress)",
                            [String(item.fd), item.transport, item.localAddress, item.remoteAddress, item.stateText])
        }
    }
    static func threads(_ pid: Int32) -> [TableRow] {
        nativeRows({ si_threads(pid, $0) }) { row in
            let states = ["—", "Running", "Stopped", "Waiting", "Uninterruptible", "Halted"]
            let index = Int(row.state)
            return TableRow(String(row.id), [String(row.id), nativeString(row.name),
                states.indices.contains(index) ? states[index] : String(index), String(row.priority)])
        }
    }
}

final class ProcessPropertiesWindowController: NSWindowController, NSWindowDelegate {
    private(set) var process: ProcessEntry
    private var section = NSSegmentedControl()
    private var table = DataTable([])
    private var host = NSView()
    private var note = label()
    private var job: Task<Void, Never>?
    private var details: ProcessDetails?
    var onClose: (() -> Void)?
    var visibilityChanged: (() -> Void)?

    init(_ item: ProcessEntry) {
        process = item
        super.init(window: makeWindow("", width: 775, height: 525, minWidth: 630, minHeight: 390))
        window?.delegate = self
        rebuild()
    }
    required init?(coder: NSCoder) { fatalError() }

    func rebuild() {
        let index = max(0, section.selectedSegment)
        window?.title = "\(process.name) (\(process.pid)) · " + L("Properties")
        window?.backgroundColor = palette.windowBackground.color
        section = NSSegmentedControl(labels: [L("General"), L("Threads"), L("Open files") + " (FD)", L("Sockets")],
                                     trackingMode: .selectOne, target: self, action: #selector(selectPage))
        section.selectedSegment = index
        let refresh = ActionButton(L("Refresh")) { [weak self] in self?.loadPage() }
        let terminate = ActionButton(L("Terminate")) { [weak self] in
            guard let self else { return }
            ProcessActions.send(process, signal: SIGTERM, title: L("Terminate"), window: window)
        }
        let actions = ActionButton(L("Actions") + " ▾") { [weak self] in
            guard let self else { return }
            ProcessActions.menu(process, window: window).popUp(positioning: nil, at: .init(x: 12, y: 40), in: window?.contentView)
        }
        let close = ActionButton(L("Close")) { [weak self] in self?.close() }
        note = label("", secondary: true)
        host = NSView()
        let content = NSView()
        content.pin(vertical([horizontal([section, spacer(), refresh]), host, horizontal([actions, terminate, note, spacer(), close])]), inset: 10)
        window?.contentView = content
        selectPage()
    }
    @objc private func selectPage() {
        let columns: [(String, CGFloat)]
        switch section.selectedSegment {
        case 1: columns = [("ID", 135), ("Name", 270), ("State", 145), ("Priority", 90)]
        case 2: columns = [("FD", 70), ("Path", 650)]
        case 3: columns = [("FD", 55), ("Protocol", 90), ("Local address", 195), ("Remote address", 195), ("State", 120)]
        default: columns = [("Properties", 195), ("Value", 530)]
        }
        table.removeFromSuperview()
        table = DataTable(columns)
        host.pin(table)
        loadPage()
    }
    func update(_ sample: SystemSnapshot) {
        guard window?.isVisible == true, window?.isMiniaturized == false else { return }
        guard let entry = sample.processes.first(where: { $0.id == process.id }) else {
            job?.cancel()
            note.stringValue = L("Stopped")
            return
        }
        process = entry
        if section.selectedSegment == 0 { general() }
        else if job == nil { loadPage() }
    }
    private func general() {
        let p = process
        let info = details
        let data: [(String, String)] = [
            ("Name", p.name), ("PID", "\(p.pid)"), ("Parent PID", "\(p.parentPID)"),
            ("Path", p.path.isEmpty ? info?.path ?? "—" : p.path), ("User name", p.username),
            ("Start time", Date(timeIntervalSince1970: Double(p.id.startMicros) / 1e6).formatted()),
            ("CPU", Formatters.percent(p.cpuPercent)), ("CPU time", Formatters.uptime(Double(p.cpuNs) / 1e9)),
            ("Threads", "\(p.threads)"), ("Priority", "\(p.niceValue)"),
            ("RAM (WS)", Formatters.bytes(p.resident == 0 ? info?.resident ?? 0 : p.resident)),
            ("Commit", p.readBytes != nil ? Formatters.bytes(p.footprint) : info.map { Formatters.bytes($0.footprint) } ?? "—"),
            ("Disk read bytes", (p.readBytes ?? info?.readBytes).map(Formatters.bytes) ?? "—"),
            ("Disk write bytes", (p.writtenBytes ?? info?.writtenBytes).map(Formatters.bytes) ?? "—"),
            ("GPU", p.gpuNs == 0 ? "—" : Formatters.percent(p.gpuPercent))
        ]
        table.update(data.map { TableRow($0.0, [L($0.0), $0.1]) })
    }
    private func loadPage() {
        job?.cancel()
        let index = section.selectedSegment, id = process.id
        note.stringValue = "…"
        if index == 0 { general() }
        job = Task { [weak self] in
            if index == 0 {
                let result = await PrivilegedHelperManager.shared.processDetails(id.pid)
                guard let self, !Task.isCancelled else { return }
                details = result?.startMicros == id.startMicros ? result : nil
                note.stringValue = details == nil ? L("Unavailable") : ""
                general()
                job = nil
                return
            }
            let rows = await Task.detached(priority: .utility) { () -> [TableRow] in
                guard ProcessDetails.read(id.pid)?.startMicros == id.startMicros else { return [] }
                switch index {
                case 1: return ProcessInspection.threads(id.pid)
                case 2: return ProcessInspection.files(id.pid)
                default: return ProcessInspection.sockets(id.pid)
                }
            }.value
            guard let self, !Task.isCancelled else { return }
            table.update(index == 1 ? rows.map { row in
                var fields = row.values
                fields[2] = L(fields[2])
                return TableRow(row.id, fields)
            } : rows)
            note.stringValue = rows.isEmpty ? L("No accessible entries") : "\(rows.count)"
            job = nil
        }
    }
    func windowDidMiniaturize(_ notification: Notification) { visibilityChanged?() }
    func windowDidDeminiaturize(_ notification: Notification) { visibilityChanged?() }
    func windowWillClose(_ notification: Notification) { job?.cancel(); onClose?() }
}

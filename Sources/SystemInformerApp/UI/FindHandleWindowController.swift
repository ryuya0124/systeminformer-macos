import AppKit

final class FindHandleWindowController: NSWindowController, NSWindowDelegate {
    private let query = NSSearchField()
    private var results = DataTable([])
    private var status = label()
    private var scan: Task<[TableRow], Never>?
    init() {
        super.init(window: makeWindow("", width: 880, height: 490, minWidth: 640))
        window?.delegate = self
        rebuild()
    }
    required init?(coder: NSCoder) { fatalError() }

    func rebuild() {
        window?.title = L("Find handles or files")
        window?.backgroundColor = palette.windowBackground.color
        query.placeholderString = L("Path") + " / " + L("Sockets") + " / PID"
        query.target = self
        query.action = #selector(search)
        query.sendsWholeSearchString = true
        let start = ActionButton(L("Find")) { [weak self] in self?.search() }
        let cancel = ActionButton(L("Cancel")) { [weak self] in self?.scan?.cancel(); self?.status.stringValue = "" }
        status = label("", secondary: true)
        let previous = results.rows
        results = DataTable([("Process", 155), ("PID", 65), ("FD", 55), ("Type", 75), ("Name", 500)])
        results.update(previous)
        let content = NSView()
        content.pin(vertical([horizontal([query, start, cancel]), results, status]), inset: 10)
        window?.contentView = content
    }
    func open() {
        showWindow(nil)
        window?.makeFirstResponder(query)
    }
    @objc private func search() {
        scan?.cancel()
        let text = query.stringValue
        status.stringValue = "…"
        let task = Task.detached(priority: .utility) { () -> [TableRow] in
            let matches = SearchFilter(text: text).predicate()
            let processes = nativeRows(si_processes) { ($0.pid, nativeString($0.name)) }
            var rows: [TableRow] = []
            for (pid, name) in processes {
                if Task.isCancelled { return [] }
                let all = matches(name) || matches(String(pid))
                for (file, group) in [(true, ProcessInspection.files(pid)), (false, ProcessInspection.sockets(pid))] {
                    for entry in group where all || entry.values.contains(where: matches) {
                        let fields = entry.values
                        let detail = file ? fields[1] : fields.dropFirst(2).joined(separator: "   ")
                        rows.append(TableRow("\(pid)/\(entry.id)", [name, String(pid), fields[0], file ? "File" : fields[1], detail]))
                    }
                }
            }
            return rows
        }
        scan = task
        Task { [weak self] in
            let rows = await task.value
            guard let self, !task.isCancelled else { return }
            results.update(rows)
            status.stringValue = "\(rows.count)"
            scan = nil
        }
    }
    func windowWillClose(_ notification: Notification) { scan?.cancel() }
}

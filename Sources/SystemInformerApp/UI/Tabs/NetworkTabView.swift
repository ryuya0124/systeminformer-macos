import AppKit

extension ProcessIdentity {
    var key: String { "\(pid)@\(startMicros)" }
}

final class NetworkTabView: MonitorPane {
    private let list = DataTable([("Process", 200), ("PID", 70), ("Protocol", 90), ("Local address", 240),
                                  ("Remote address", 240), ("State", 130)])
    override init(engine: SystemMonitorEngine) {
        super.init(engine: engine)
        pin(list)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func render() {
        guard let snapshot else { return }
        job?.cancel()
        let task = Task.detached(priority: .utility) { [filter] in
            let matches = filter.predicate()
            let processes = Dictionary(snapshot.processes.map { ($0.pid, $0) }, uniquingKeysWith: { _, last in last })
            return snapshot.sockets.compactMap { socket -> TableRow? in
                guard !Task.isCancelled, let process = processes[socket.pid] else { return nil }
                let values = [process.name, String(socket.pid), socket.transport, socket.localAddress,
                              socket.remoteAddress, socket.stateText]
                guard values.contains(where: matches) else { return nil }
                return TableRow("\(process.id.key)/\(socket.fd)/\(socket.localAddress)/\(socket.remoteAddress)", values)
            }
        }
        job = Task { [weak self] in
            let rows = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            if !Task.isCancelled { self?.list.update(rows) }
        }
    }
}

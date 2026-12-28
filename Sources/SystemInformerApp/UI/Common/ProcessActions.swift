import AppKit

@MainActor enum ProcessActions {
    static func menu(_ item: ProcessEntry, window: NSWindow?, properties: ((ProcessEntry) -> Void)? = nil) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let properties {
            menu.addItem(ActionItem(L("Properties")) { properties(item) })
            menu.addItem(.separator())
        }
        let canControl = item.pid > 1 && item.pid != getpid()
        for (key, signal) in [("Terminate", SIGTERM), ("Force quit", SIGKILL), ("Suspend", SIGSTOP), ("Resume", SIGCONT)] {
            let button = ActionItem(L(key)) { [weak window] in
                send(item, signal: signal, title: L(key), window: window)
            }
            button.isEnabled = canControl
            menu.addItem(button)
        }
        let priorities = NSMenu()
        for (key, nice) in [("High", Int32(-10)), ("Normal", 0), ("Low", 10), ("Idle", 19)] {
            let action = ActionItem("\(L(key))  (\(nice))") { [weak window] in
                Task {
                    let code = await PrivilegedHelperManager.shared.setProcessPriority(item.id, priority: nice)
                    if code != 0 { showError(String(cString: strerror(code)), window: window) }
                }
            }
            action.state = item.niceValue == nice ? .on : .off
            priorities.addItem(action)
        }
        let priority = NSMenuItem(title: L("Priority"), action: nil, keyEquivalent: "")
        priority.submenu = priorities
        priority.isEnabled = canControl
        menu.addItem(priority)
        menu.addItem(.separator())
        let reveal = ActionItem(L("Show in Finder")) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path, isDirectory: false)])
        }
        let copy = ActionItem(L("Copy path")) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(item.path, forType: .string)
        }
        for button in [reveal, copy] { button.isEnabled = !item.path.isEmpty; menu.addItem(button) }
        return menu
    }

    static func send(_ item: ProcessEntry, signal: Int32, title: String, window: NSWindow?) {
        let execute = { @MainActor [weak window] in
            Task {
                let code = await PrivilegedHelperManager.shared.sendSignal(item.id, signal: signal)
                if code != 0 { showError(String(cString: strerror(code)), window: window) }
            }
        }
        if signal == SIGCONT { _ = execute() }
        else { confirm("\(title) · \(item.name) (\(item.pid))?", in: window) { _ = execute() } }
    }
}

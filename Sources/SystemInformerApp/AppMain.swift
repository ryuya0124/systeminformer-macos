import AppKit

@main
@MainActor
enum AppMain {
    static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let engine = SystemMonitorEngine()
    private let resident = StatusBarController()
    private var primary: MainWindowController?
    private var performance: PerformanceWindowController?
    private var options: OptionsWindowController?
    private var find: FindHandleWindowController?
    private var properties: [ProcessIdentity: ProcessPropertiesWindowController] = [:]
    private var helper = HelperState.checking
    private var helperCheck: Task<Void, Never>?
    private var appearance: NSKeyValueObservation?
    private var visibilityTask: Task<Void, Never>?
    private var shuttingDown = false
    private var hidden = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard NSClassFromString("XCTestCase") == nil,
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        Task { await launch() }
    }

    private func launch() async {
        do { try await LocalizationManager.shared.load() }
        catch { NSLog("翻訳辞書を読み込めませんでした。%@", error.localizedDescription) }
        guard !shuttingDown else { return }
        ThemeManager.apply()
        let main = MainWindowController(engine: engine)
        primary = main
        main.openProperties = { [weak self] item in self?.showProperties(item) }
        main.openFind = { [weak self] in self?.showFind() }
        main.openOptions = { [weak self] in self?.showOptions() }
        main.openPerformance = { [weak self] in self?.showPerformance() }
        main.visibilityChanged = { [weak self] in self?.syncVisibility() }
        main.checkHelper = { [weak self] in self?.checkHelper() }
        resident.openMain = { [weak self] in self?.primary?.open() }
        resident.openPerformance = main.openPerformance
        resident.openOptions = main.openOptions
        resident.sync()
        installMenus()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(settingsChanged), name: .settingsChanged, object: nil)
        center.addObserver(self, selector: #selector(rebuild), name: .languageChanged, object: nil)
        appearance = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in
                let old = palette
                ThemeManager.resolve()
                if old != palette { self?.rebuild() }
            }
        }
        main.open()
        checkHelper()
        let settings = AppSettings.shared
        await engine.start(intervalMs: settings.refreshIntervalMs, groupByWindow: settings.groupProcessesByWindow) {
            [weak self] snapshot in
            guard let self, !shuttingDown else { return }
            resident.update(snapshot.performance)
            guard !hidden else { return }
            primary?.update(snapshot)
            performance?.update(snapshot)
            for controller in properties.values { controller.update(snapshot) }
        }
    }

    private func syncVisibility() {
        let tab = hidden ? nil : primary?.visibleTab
        let showPerformance = !hidden && performance?.visible == true
        let inspector = !hidden && properties.values.contains { $0.window?.isMiniaturized == false }
        visibilityTask?.cancel()
        visibilityTask = Task {
            guard !shuttingDown, !Task.isCancelled else { return }
            await engine.setVisible(tab: tab, performance: showPerformance, inspector: inspector)
            if !Task.isCancelled, tab != nil || showPerformance { await engine.refresh() }
        }
    }
    private func checkHelper() {
        guard helperCheck == nil else { return }
        helperCheck = Task {
            helper = await HelperState.resolve()
            primary?.updateHelper(helper)
            options?.update(helper)
            helperCheck = nil
        }
    }
    private func showPerformance() {
        if performance == nil {
            let controller = PerformanceWindowController()
            controller.visibilityChanged = { [weak self] _ in self?.syncVisibility() }
            performance = controller
        }
        performance?.open()
        NSApp.activate()
    }
    private func showFind() {
        if find == nil { find = FindHandleWindowController() }
        find?.open()
    }
    private func showOptions() {
        if options == nil {
            options = OptionsWindowController()
            options?.checkHelper = { [weak self] in self?.checkHelper() }
        }
        options?.update(helper)
        options?.showWindow(nil)
        NSApp.activate()
        checkHelper()
    }
    private func showProperties(_ item: ProcessEntry) {
        let id = item.id
        if properties[id] == nil {
            let controller = ProcessPropertiesWindowController(item)
            controller.onClose = { [weak self] in self?.properties[id] = nil; self?.syncVisibility() }
            controller.visibilityChanged = { [weak self] in self?.syncVisibility() }
            properties[id] = controller
        }
        properties[id]?.showWindow(nil)
        syncVisibility()
    }

    @objc private func rebuild() {
        primary?.rebuild()
        options?.rebuild()
        find?.rebuild()
        properties.values.forEach { $0.rebuild() }
        performance?.rebuild()
        resident.sync()
        installMenus()
    }
    @objc private func settingsChanged(_ notification: Notification) {
        let settings = AppSettings.shared
        switch notification.userInfo?["key"] as? String {
        case "UiLanguage": LocalizationManager.shared.applyLanguage()
        case "ThemeMode", "EnableThemeSupport", "TaskManagerColors":
            ThemeManager.apply()
            rebuild()
        case "HideOnClose":
            resident.sync()
            if !settings.hideOnClose, primary?.visible == false { primary?.open() }
        case "SysInfoShowAggregateSections":
            performance?.aggregatesChanged()
            options?.rebuild()
        case "GroupProcessesByWindow", "RefreshIntervalMs":
            Task { await engine.configure(intervalMs: settings.refreshIntervalMs, groupByWindow: settings.groupProcessesByWindow) }
        default: break
        }
    }

    private func installMenus() {
        let bar = NSMenu()
        func addMenu(_ title: String) -> NSMenu {
            let menu = NSMenu(title: title)
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = menu
            bar.addItem(item)
            return menu
        }
        let app = addMenu("System Informer")
        app.addItem(withTitle: L("About") + " System Informer", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(ActionItem(L("Options") + "…", key: ",") { [weak self] in self?.showOptions() })
        app.addItem(.separator())
        app.addItem(withTitle: L("Hide") + " System Informer", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: L("Quit") + " System Informer", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let system = addMenu(L("System"))
        system.addItem(ActionItem("System Informer") { [weak self] in self?.primary?.open() })
        system.addItem(ActionItem(L("System Information"), key: "i") { [weak self] in self?.showPerformance() })
        system.addItem(withTitle: L("Close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let edit = addMenu(L("Edit"))
        for (name, action, key) in [("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"),
                                    ("Paste", #selector(NSText.paste(_:)), "v"), ("Select all", #selector(NSText.selectAll(_:)), "a")] {
            edit.addItem(withTitle: L(name), action: action, keyEquivalent: key)
        }
        let view = addMenu(L("View"))
        view.addItem(ActionItem(L("Refresh"), key: "r") { [weak self] in self?.primary?.refresh() })
        view.addItem(ActionItem(L("Find"), key: "k") { [weak self] in self?.primary?.focusSearch() })
        view.addItem(.separator())
        for tab in MonitorTab.topRow + MonitorTab.bottomRow {
            view.addItem(ActionItem(L(tab.titleKey)) { [weak self] in
                self?.primary?.open()
                self?.primary?.select(tab)
            })
        }
        let tools = addMenu(L("Tools"))
        tools.addItem(ActionItem(L("Find handles or files")) { [weak self] in self?.showFind() })
        tools.addItem(ActionItem(L("Options")) { [weak self] in self?.showOptions() })
        let users = addMenu(L("Users"))
        users.addItem(ActionItem(L("Users & Groups")) {
            if let url = URL(string: "x-apple.systempreferences:com.apple.Users-Groups-Settings.extension") { NSWorkspace.shared.open(url) }
        })
        let help = addMenu(L("Help"))
        help.addItem(withTitle: L("About") + " System Informer", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        NSApp.mainMenu = bar
        NSApp.helpMenu = help
    }

    func applicationDidHide(_ notification: Notification) {
        hidden = true
        primary?.suspendUpdates(true)
        syncVisibility()
    }
    func applicationDidUnhide(_ notification: Notification) {
        hidden = false
        primary?.suspendUpdates(false)
        syncVisibility()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if primary != nil { checkHelper() }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        primary?.open()
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !AppSettings.shared.hideOnClose
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !shuttingDown else { return .terminateLater }
        shuttingDown = true
        visibilityTask?.cancel()
        Task {
            do { try await engine.stop() }
            catch { NSLog("履歴の保存に失敗しました。%@", error.localizedDescription) }
            await PrivilegedHelperManager.shared.disconnect()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

import AppKit
import ServiceManagement

enum HelperState {
    case checking, unavailable, unregistered, approval, disconnected, connected
    var registered: Bool { self == .connected || self == .disconnected || self == .approval }
    @MainActor var text: String {
        switch self {
        case .checking: "…"
        case .unavailable: L("Unavailable")
        case .unregistered: L("Not registered")
        case .approval: L("Approval required")
        case .disconnected: L("Not connected")
        case .connected: L("Connected")
        }
    }
    static func resolve() async -> HelperState {
        let helper = PrivilegedHelperManager.shared
        switch await helper.status {
        case .enabled: return await helper.ping() ? .connected : .disconnected
        case .requiresApproval: return .approval
        case .notRegistered: return .unregistered
        default: return .unavailable
        }
    }
}

final class OptionsWindowController: NSWindowController {
    private let settings = AppSettings.shared
    private var languages: [String] = []
    private var intervals: [Int] = []
    private var state = HelperState.checking
    private var helperText = label()
    private lazy var registration = ActionButton("") { [weak self] in self?.toggleRegistration() }
    var checkHelper: (() -> Void)?

    init() {
        super.init(window: makeWindow("", width: 565, height: 530, minWidth: 520, minHeight: 505))
        rebuild()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func check(_ key: String, value: Bool, action: Selector) -> NSButton {
        let button = NSButton(checkboxWithTitle: L(key), target: self, action: action)
        button.state = value ? .on : .off
        return button
    }
    private func picker(_ key: String, choices: [String], index: Int, action: Selector) -> NSStackView {
        let menu = NSPopUpButton()
        menu.addItems(withTitles: choices)
        menu.selectItem(at: max(0, index))
        menu.target = self
        menu.action = action
        return horizontal([label(L(key)).width(177), menu])
    }
    func rebuild() {
        window?.title = L("Options")
        window?.backgroundColor = palette.windowBackground.color
        let catalogs = LocalizationManager.shared.catalogs
        languages = ["auto"] + catalogs.keys.sorted()
        let display = languages.map { catalogs[$0]?.name ?? L("Automatic") }
        let language = picker("Language", choices: display, index: languages.firstIndex(of: settings.uiLanguage) ?? 0,
                              action: #selector(selectLanguage))
        let mode = picker("Theme mode:", choices: ["Automatic", "Light", "Dark"].map { L($0) },
                          index: ThemeMode(rawValue: settings.themeMode)?.rawValue ?? 0, action: #selector(selectTheme))
        let general = GroupBox(L("General"), vertical([
            language, mode,
            check("Enable theme support", value: settings.enableThemeSupport, action: #selector(toggleTheme)),
            check("Task Manager blue style", value: settings.taskManagerColors, action: #selector(toggleColors)),
            check("Hide on close", value: settings.hideOnClose, action: #selector(toggleHide))
        ], spacing: 10))
        intervals = Array(Set([250, 500, 1000, 2000, 5000, 10000, 30000, 60000, settings.refreshIntervalMs])).sorted()
        let refresh = picker("Refresh interval", choices: intervals.map { "\($0) ms" },
                             index: intervals.firstIndex(of: settings.refreshIntervalMs) ?? 0, action: #selector(selectInterval))
        let performance = GroupBox(L("System Information"), vertical([
            refresh,
            check("Group processes by window", value: settings.groupProcessesByWindow, action: #selector(toggleGrouping)),
            check("Show aggregate sections", value: settings.sysInfoShowAggregateSections, action: #selector(toggleAggregates))
        ], spacing: 10))
        helperText = label("", secondary: true)
        let approvals = ActionButton(L("Login items")) { SMAppService.openSystemSettingsLoginItems() }
        let helper = GroupBox(L("Privileged helper"), horizontal([helperText, spacer(), registration, approvals]))
        let done = ActionButton(L("Close")) { [weak self] in self?.close() }
        let content = NSView()
        content.pin(vertical([general, performance, helper, spacer(), horizontal([spacer(), done])], spacing: 12), inset: 16)
        window?.contentView = content
        update(state)
    }

    func update(_ value: HelperState) {
        state = value
        helperText.stringValue = value.text
        registration.title = L(value.registered ? "Unregister" : "Register helper")
        registration.invalidateIntrinsicContentSize()
        registration.isEnabled = value != .checking
    }
    private func toggleRegistration() {
        let remove = state.registered
        update(.checking)
        Task {
            do {
                if remove {
                    try await PrivilegedHelperManager.shared.unregister()
                } else {
                    try await PrivilegedHelperManager.shared.register()
                }
            } catch {
                // SMAppService.daemon.register() は初回に「承認待ち」へ登録したうえで EPERM を投げるのが macOS 仕様。
                // 状態が .requiresApproval に遷移していればエラー扱いせず、システム設定のログイン項目を開く。
                let latestStatus = await PrivilegedHelperManager.shared.status
                if !remove && latestStatus == .requiresApproval {
                    SMAppService.openSystemSettingsLoginItems()
                } else {
                    showError(error.localizedDescription, window: window)
                }
            }
            checkHelper?()
        }
    }
    @objc private func selectLanguage(_ sender: NSPopUpButton) {
        LocalizationManager.shared.select(languages[sender.indexOfSelectedItem])
    }
    @objc private func selectTheme(_ sender: NSPopUpButton) { settings.themeMode = sender.indexOfSelectedItem }
    @objc private func selectInterval(_ sender: NSPopUpButton) { settings.refreshIntervalMs = intervals[sender.indexOfSelectedItem] }
    @objc private func toggleTheme(_ sender: NSButton) { settings.enableThemeSupport = sender.state == .on }
    @objc private func toggleColors(_ sender: NSButton) { settings.taskManagerColors = sender.state == .on }
    @objc private func toggleHide(_ sender: NSButton) { settings.hideOnClose = sender.state == .on }
    @objc private func toggleGrouping(_ sender: NSButton) { settings.groupProcessesByWindow = sender.state == .on }
    @objc private func toggleAggregates(_ sender: NSButton) { settings.sysInfoShowAggregateSections = sender.state == .on }
}

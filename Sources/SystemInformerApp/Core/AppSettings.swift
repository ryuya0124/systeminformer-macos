import Foundation

extension Notification.Name {
    static let settingsChanged = Notification.Name("SystemInformer.settingsChanged")
    static let languageChanged = Notification.Name("SystemInformer.languageChanged")
}

@MainActor
final class AppSettings {
    static let shared = AppSettings()
    static let defaultEnableThemeSupport = 1
    static let defaultThemeMode = 0
    static let defaultTaskManagerColors = 1
    static let defaultHideOnClose = 0
    static let defaultSysInfoShowAggregateSections = 0

    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            "EnableThemeSupport": Self.defaultEnableThemeSupport,
            "ThemeMode": Self.defaultThemeMode,
            "TaskManagerColors": Self.defaultTaskManagerColors,
            "HideOnClose": Self.defaultHideOnClose,
            "SysInfoShowAggregateSections": Self.defaultSysInfoShowAggregateSections,
            "UiLanguage": "auto", "RefreshIntervalMs": 1000,
            "GroupProcessesByWindow": true, "ShowProcessTree": false
        ])
    }

    private func set<T: Equatable>(_ value: T, for key: String) {
        guard defaults.object(forKey: key) as? T != value else { return }
        defaults.set(value, forKey: key)
        NotificationCenter.default.post(name: .settingsChanged, object: self, userInfo: ["key": key])
    }

    var enableThemeSupport: Bool {
        get { defaults.bool(forKey: "EnableThemeSupport") }
        set { set(newValue, for: "EnableThemeSupport") }
    }
    var themeMode: Int {
        get { defaults.integer(forKey: "ThemeMode") }
        set { set(newValue, for: "ThemeMode") }
    }
    var taskManagerColors: Bool {
        get { defaults.bool(forKey: "TaskManagerColors") }
        set { set(newValue, for: "TaskManagerColors") }
    }
    var hideOnClose: Bool {
        get { defaults.bool(forKey: "HideOnClose") }
        set { set(newValue, for: "HideOnClose") }
    }
    var sysInfoShowAggregateSections: Bool {
        get { defaults.bool(forKey: "SysInfoShowAggregateSections") }
        set { set(newValue, for: "SysInfoShowAggregateSections") }
    }
    var uiLanguage: String {
        get { defaults.string(forKey: "UiLanguage") ?? "auto" }
        set { set(newValue, for: "UiLanguage") }
    }
    var refreshIntervalMs: Int {
        get { min(60_000, max(250, defaults.integer(forKey: "RefreshIntervalMs"))) }
        set { set(min(60_000, max(250, newValue)), for: "RefreshIntervalMs") }
    }
    var groupProcessesByWindow: Bool {
        get { defaults.bool(forKey: "GroupProcessesByWindow") }
        set { set(newValue, for: "GroupProcessesByWindow") }
    }
    var showProcessTree: Bool {
        get { defaults.bool(forKey: "ShowProcessTree") }
        set { set(newValue, for: "ShowProcessTree") }
    }
}

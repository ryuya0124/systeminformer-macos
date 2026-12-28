import Foundation

@MainActor
final class LocalizationManager {
    struct Catalog: Decodable, Sendable {
        let locale, name, direction: String
        let messages: [String: String]
    }

    static let shared = LocalizationManager()
    private(set) var catalogs: [String: Catalog] = [:]
    private(set) var language = "en"
    private let settings: AppSettings

    init(settings: AppSettings = .shared) { self.settings = settings }

    func load(bundle: Bundle = .main) async throws {
        catalogs = try await Task.detached(priority: .utility) {
            let files = bundle.urls(forResourcesWithExtension: "json", subdirectory: "Localization") ?? []
            var result: [String: Catalog] = [:]
            let decoder = JSONDecoder()
            // 共通辞書の同期で macOS 固有の翻訳が消えないよう、読み込み時に結合する。
            let extra = try bundle.url(forResource: "MacMessages", withExtension: "json").map {
                try decoder.decode([String: [String: String]].self, from: Data(contentsOf: $0))
            } ?? [:]
            let aliases = ["Tools": "&Tools", "Users": "&Users", "Help": "&Help", "Refresh interval": "Refresh i&nterval"]
            for url in files {
                let catalog = try decoder.decode(Catalog.self, from: Data(contentsOf: url))
                var messages = catalog.messages
                for (name, alias) in aliases {
                    messages[name] = messages[alias]?
                        .replacingOccurrences(of: #"\(&[a-zA-Z]\)"#, with: "", options: .regularExpression)
                        .replacingOccurrences(of: "&", with: "")
                }
                messages.merge(extra[catalog.locale] ?? [:]) { _, value in value }
                result[catalog.locale] = Catalog(locale: catalog.locale, name: catalog.name,
                                                 direction: catalog.direction, messages: messages)
            }
            return result
        }.value
        applyLanguage()
    }

    func select(_ code: String) {
        guard code == "auto" || catalogs[code] != nil else { return }
        settings.uiLanguage = code
        applyLanguage()
    }

    func applyLanguage() {
        let preferred = settings.uiLanguage == "auto" ? Locale.preferredLanguages : [settings.uiLanguage]
        let resolved = resolve(preferred)
        guard resolved != language else { return }
        language = resolved
        NotificationCenter.default.post(name: .languageChanged, object: self)
    }

    func resolve(_ preferred: [String]) -> String {
        for identifier in preferred {
            let tag = identifier.replacingOccurrences(of: "_", with: "-")
            if catalogs[tag] != nil { return tag }
            let parts = tag.lowercased().split(separator: "-")
            guard let base = parts.first else { continue }
            if base == "zh" {
                if parts.contains("hk") || parts.contains("mo") { return "zh-HK" }
                return parts.contains("hant") || parts.contains("tw") ? "zh-TW" : "zh-CN"
            }
            if base == "pt" { return parts.dropFirst().contains("pt") ? "pt-PT" : "pt-BR" }
            if catalogs[String(base)] != nil { return String(base) }
        }
        return "en"
    }

    func translate(_ key: String) -> String {
        if let translated = catalogs[language]?.messages[key] { return translated }
        // 既存の共通辞書ではこのタブ名だけ短いキーを使っている。
        if key == "Startup Apps", language != "en", let startup = catalogs[language]?.messages["Startup"] {
            return startup
        }
        return catalogs["en"]?.messages[key] ?? key
    }
}

@MainActor func L(_ key: String) -> String { LocalizationManager.shared.translate(key) }

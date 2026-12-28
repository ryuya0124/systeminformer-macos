import AppKit

struct ThemePalette: Equatable, Sendable {
    let windowBackground: UInt32
    let windowBackground2: UInt32
    let windowForeground: UInt32
    let highlight: UInt32
    let selectionBlue: UInt32
    let groupBoxBorder: UInt32
    let textPrimary: UInt32
    let textSecondary: UInt32
    let textDisabled: UInt32
    let categoryHeaderBackground: UInt32
    let categoryHeaderText: UInt32
    let sidebarAccentPill: UInt32
    let graphCpuPrimary: UInt32
    let graphCpuSecondary: UInt32
    let graphMemoryPrimary: UInt32
    let graphMemorySecondary: UInt32
    let graphDiskPrimary: UInt32
    let graphDiskSecondary: UInt32
    let graphNetworkPrimary: UInt32
    let graphNetworkSecondary: UInt32
    let graphGpuPrimary: UInt32
    let graphGpuSecondary: UInt32

    static let dark = ThemePalette(
        windowBackground: 0x121212,
        windowBackground2: 0x1A1A1A,
        windowForeground: 0x1C1C1C,
        highlight: 0x343434,
        selectionBlue: 0x1E3248,
        groupBoxBorder: 0x2D2D2D,
        textPrimary: 0xFFFFFF,
        textSecondary: 0xA8A8A8,
        textDisabled: 0x9B9B9B,
        categoryHeaderBackground: 0x182C44,
        categoryHeaderText: 0x87C8FF,
        sidebarAccentPill: 0x4CC2FF,
        graphCpuPrimary: 0x38A8E8,
        graphCpuSecondary: 0x74CCFF,
        graphMemoryPrimary: 0xB86BE6,
        graphMemorySecondary: 0x4CC2FF,
        graphDiskPrimary: 0x52C45A,
        graphDiskSecondary: 0x2FA88E,
        graphNetworkPrimary: 0xE09638,
        graphNetworkSecondary: 0xF2B866,
        graphGpuPrimary: 0x38A8E8,
        graphGpuSecondary: 0x74CCFF
    )

    static let light = ThemePalette(
        windowBackground: 0xFFFFFF,
        windowBackground2: 0xF3F3F3,
        windowForeground: 0xEFEFEF,
        highlight: 0xDFDFDF,
        selectionBlue: 0xE5F1FB,
        groupBoxBorder: 0xD0D0D0,
        textPrimary: 0x1A1A1A,
        textSecondary: 0x5A5A5A,
        textDisabled: 0x888888,
        categoryHeaderBackground: 0xE8F3FF,
        categoryHeaderText: 0x005A9E,
        sidebarAccentPill: 0x0067C0,
        graphCpuPrimary: 0x117DBB,
        graphCpuSecondary: 0x0B5A8A,
        graphMemoryPrimary: 0x8B12AE,
        graphMemorySecondary: 0x0078D4,
        graphDiskPrimary: 0x4D9A2A,
        graphDiskSecondary: 0x2E7D6B,
        graphNetworkPrimary: 0xC67617,
        graphNetworkSecondary: 0xA85E0E,
        graphGpuPrimary: 0x117DBB,
        graphGpuSecondary: 0x0B5A8A
    )
}

extension UInt32 {
    var color: NSColor {
        NSColor(srgbRed: CGFloat(self >> 16 & 255) / 255, green: CGFloat(self >> 8 & 255) / 255,
                blue: CGFloat(self & 255) / 255, alpha: 1)
    }
}

enum ThemeMode: Int { case automatic, light, dark }

@MainActor
enum ThemeManager {
    static var palette: ThemePalette = .light
    static var categoryBackground: NSColor {
        (AppSettings.shared.taskManagerColors ? palette.categoryHeaderBackground : palette.windowForeground).color
    }
    static var categoryText: NSColor {
        (AppSettings.shared.taskManagerColors ? palette.categoryHeaderText : palette.textPrimary).color
    }

    static func apply() {
        let settings = AppSettings.shared
        let mode = settings.enableThemeSupport ? ThemeMode(rawValue: settings.themeMode) ?? .automatic : .light
        switch mode {
        case .automatic: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
        resolve()
    }

    static func resolve() {
        palette = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
    }
}

@MainActor var palette: ThemePalette { ThemeManager.palette }

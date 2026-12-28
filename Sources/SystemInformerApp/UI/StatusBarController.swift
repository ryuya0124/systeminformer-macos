import AppKit

@MainActor
final class StatusBarController {
    private var item: NSStatusItem?
    private let summary = NSMenuItem()
    var openMain: (() -> Void)?
    var openPerformance: (() -> Void)?
    var openOptions: (() -> Void)?

    func sync() {
        guard AppSettings.shared.hideOnClose else {
            if let item { NSStatusBar.system.removeStatusItem(item) }
            item = nil
            return
        }
        if item == nil { item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength) }
        item?.button?.image = NSImage(systemSymbolName: "waveform.path.ecg.rectangle", accessibilityDescription: "System Informer")
        let menu = NSMenu()
        menu.autoenablesItems = false
        summary.menu?.removeItem(summary)
        summary.title = "System Informer"
        summary.isEnabled = false
        menu.addItem(summary)
        menu.addItem(.separator())
        menu.addItem(ActionItem(L("Open") + " System Informer") { [weak self] in self?.openMain?() })
        menu.addItem(ActionItem(L("System Information")) { [weak self] in self?.openPerformance?() })
        menu.addItem(ActionItem(L("Options")) { [weak self] in self?.openOptions?() })
        menu.addItem(.separator())
        menu.addItem(ActionItem(L("Quit") + " System Informer") { NSApp.terminate(nil) })
        item?.menu = menu
    }

    func update(_ sample: PerformanceSample) {
        guard let item else { return }
        summary.title = "CPU  " + Formatters.percent(sample.cpu.usage) + "   ·   " + L("Memory") + "  " + Formatters.bytes(sample.memory.used)
        item.button?.toolTip = summary.title
    }
}

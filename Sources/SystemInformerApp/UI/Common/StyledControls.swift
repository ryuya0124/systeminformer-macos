import AppKit

@MainActor
func label(_ text: String = "", size: CGFloat = 12, bold: Bool = false, secondary: Bool = false) -> NSTextField {
    let field = NSTextField(labelWithString: text)
    field.font = .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
    field.textColor = (secondary ? palette.textSecondary : palette.textPrimary).color
    field.lineBreakMode = .byTruncatingTail
    field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return field
}

extension NSView {
    func pin(_ child: NSView, inset: CGFloat = 0) {
        addSubview(child)
        child.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: topAnchor, constant: inset),
            child.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset),
            child.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            child.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset)
        ])
    }

    @discardableResult func width(_ value: CGFloat) -> Self {
        widthAnchor.constraint(equalToConstant: value).isActive = true
        return self
    }

    @discardableResult func height(_ value: CGFloat) -> Self {
        heightAnchor.constraint(equalToConstant: value).isActive = true
        return self
    }

    func paint(_ rgb: UInt32) {
        wantsLayer = true
        layer?.backgroundColor = rgb.color.cgColor
    }
}

@MainActor func horizontal(_ views: [NSView], spacing: CGFloat = 6, inset: CGFloat = 0) -> NSStackView {
    let stack = NSStackView(views: views)
    stack.orientation = .horizontal
    stack.alignment = .centerY
    stack.spacing = spacing
    stack.edgeInsets = NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
    return stack
}

@MainActor func vertical(_ views: [NSView], spacing: CGFloat = 6) -> NSStackView {
    let stack = NSStackView(views: views)
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = spacing
    for view in views { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
    return stack
}

@MainActor func split(_ views: [NSView], equal: Bool = false) -> NSStackView {
    let stack = horizontal(views, spacing: 0)
    stack.alignment = .top
    if equal { stack.distribution = .fillEqually }
    for view in views { view.heightAnchor.constraint(equalTo: stack.heightAnchor).isActive = true }
    return stack
}

@MainActor func spacer() -> NSView {
    let view = NSView()
    view.setContentHuggingPriority(.defaultLow, for: .horizontal)
    return view
}

final class ActionButton: NSButton {
    var handler: (() -> Void)?
    var isPill = false
    var isTab = false
    private let isToggle: Bool
    var selectedTab = false { didSet { needsDisplay = true } }
    init(_ title: String, symbol: String? = nil, toggle: Bool = false, action: @escaping () -> Void) {
        self.isToggle = toggle
        super.init(frame: .zero)
        self.title = title
        handler = action
        // 通常ボタンは押下後にオン状態（青いトグル表示）が残らないよう瞬間押下型にする。
        setButtonType(toggle ? .toggle : .momentaryPushIn)
        if let symbol {
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        }
        isBordered = false
        font = .systemFont(ofSize: 12, weight: .medium)
        target = self
        self.action = #selector(performAction)
        setContentHuggingPriority(.defaultHigh, for: .horizontal)
        setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { fatalError() }
    @objc private func performAction() {
        if !isToggle && !isPill { state = .off }
        handler?()
        needsDisplay = true
    }
    override var intrinsicContentSize: NSSize {
        let text = (title as NSString).size(withAttributes: [.font: font ?? NSFont.systemFont(ofSize: 12)]).width
        return NSSize(width: ceil(text) + (image == nil ? 16 : 36), height: 26)
    }
    override func draw(_ dirtyRect: NSRect) {
        // タブ選択・明示的トグル・接続状態ピル以外は青ハイライト状態にしない。
        let selected = isTab ? selectedTab : ((isToggle || isPill) && state == .on)
        (isHighlighted ? palette.highlight : selected ? palette.selectionBlue : palette.windowForeground).color.setFill()
        let radius: CGFloat = isPill ? bounds.height / 2 : isTab ? 0 : 4
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 0.5), xRadius: radius, yRadius: radius).fill()
        if isTab && selected {
            palette.sidebarAccentPill.color.setFill()
            NSRect(x: 0, y: isFlipped ? bounds.height - 2 : 0, width: bounds.width, height: 2).fill()
        }
        let color = (isEnabled ? selected ? palette.sidebarAccentPill : palette.textPrimary : palette.textDisabled).color
        if let image {
            let rect = NSRect(x: title.isEmpty ? (bounds.width - 16) / 2 : 8, y: (bounds.height - 16) / 2, width: 16, height: 16)
            image.withSymbolConfiguration(.init(hierarchicalColor: color))?.draw(in: rect)
        }
        drawText(title, in: bounds.insetBy(dx: 3, dy: 0).offsetBy(dx: image == nil ? 0 : 10, dy: 0),
                 color: color, font: font, alignment: .center)
    }
}

final class ActionItem: NSMenuItem {
    private var handler: (() -> Void)?
    init(_ title: String, key: String = "", action: @escaping () -> Void) {
        handler = action
        super.init(title: title, action: #selector(invoke), keyEquivalent: key)
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func invoke() { handler?() }
}

@MainActor func drawText(_ text: String, in rect: NSRect, color: NSColor, font: NSFont? = nil,
                         alignment: NSTextAlignment = .left) {
    let style = NSMutableParagraphStyle()
    style.alignment = alignment
    style.lineBreakMode = .byTruncatingTail
    let face = font ?? .systemFont(ofSize: 12)
    let h = ceil(face.ascender - face.descender + face.leading)
    let area = NSRect(x: rect.minX, y: floor(rect.midY - h / 2), width: max(0, rect.width), height: h + 1)
    (text as NSString).draw(in: area, withAttributes: [.foregroundColor: color, .font: face, .paragraphStyle: style])
}

final class GroupBox: NSView {
    var title: String { didSet { needsDisplay = true } }
    init(_ title: String, _ content: NSView) {
        self.title = title
        super.init(frame: .zero)
        addSubview(content)
        content.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -11),
            content.topAnchor.constraint(equalTo: topAnchor, constant: 20),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        let w = min(bounds.width - 22, ceil((title as NSString).size(withAttributes: [.font: font]).width) + 8)
        let frame = NSRect(x: 0.5, y: 8.5, width: bounds.width - 1, height: bounds.height - 9)
        palette.groupBoxBorder.color.setStroke()
        let border = NSBezierPath()
        border.move(to: NSPoint(x: 9, y: 8.5))
        border.line(to: frame.origin)
        border.line(to: NSPoint(x: 0.5, y: frame.maxY))
        border.line(to: NSPoint(x: frame.maxX, y: frame.maxY))
        border.line(to: NSPoint(x: frame.maxX, y: 8.5))
        border.line(to: NSPoint(x: 9 + w, y: 8.5))
        border.lineWidth = 1
        border.stroke()
        drawText(title, in: NSRect(x: 13, y: 0, width: w, height: 16), color: palette.textPrimary.color, font: font)
    }
}

final class ColumnHeader: NSTableHeaderCell {
    var total = ""
    override func draw(withFrame rect: NSRect, in view: NSView) {
        palette.windowBackground2.color.setFill()
        rect.fill()
        palette.groupBoxBorder.color.setFill()
        NSRect(x: rect.maxX - 1, y: rect.minY, width: 1, height: rect.height).fill()
        NSRect(x: rect.minX, y: rect.maxY - 1, width: rect.width, height: 1).fill()
        let area = rect.insetBy(dx: 6, dy: 0)
        if rect.height > 30 {
            drawText(total, in: NSRect(x: area.minX, y: area.minY, width: area.width, height: 23),
                     color: palette.textPrimary.color, font: .monospacedDigitSystemFont(ofSize: 14, weight: .semibold),
                     alignment: alignment)
        }
        drawText(stringValue, in: NSRect(x: area.minX, y: area.maxY - 22, width: area.width, height: 21),
                 color: palette.textSecondary.color, alignment: alignment)
    }
}

final class DataRowView: NSTableRowView {
    var category = false
    override func drawBackground(in dirtyRect: NSRect) {
        (category ? ThemeManager.categoryBackground : palette.windowBackground.color).setFill()
        bounds.fill()
    }
    override func drawSelection(in dirtyRect: NSRect) {
        palette.selectionBlue.color.setFill()
        bounds.fill()
    }
}

@MainActor func makeWindow(_ title: String, width: CGFloat, height: CGFloat,
                           minWidth: CGFloat = 500, minHeight: CGFloat = 300) -> NSWindow {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                          styleMask: [.closable, .titled, .resizable, .miniaturizable], backing: .buffered, defer: false)
    window.title = title
    window.isReleasedWhenClosed = false
    window.contentMinSize = NSSize(width: minWidth, height: minHeight)
    window.backgroundColor = palette.windowBackground.color
    window.center()
    return window
}

@MainActor func showError(_ text: String, window: NSWindow?) {
    let alert = NSAlert()
    alert.messageText = "System Informer"
    alert.informativeText = text
    if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
}

@MainActor func confirm(_ text: String, in window: NSWindow?, action: @escaping @MainActor () -> Void) {
    guard let window else { return }
    let alert = NSAlert()
    alert.messageText = text
    alert.addButton(withTitle: "OK")
    alert.addButton(withTitle: L("Cancel"))
    alert.beginSheetModal(for: window) { response in
        if response == .alertFirstButtonReturn { action() }
    }
}

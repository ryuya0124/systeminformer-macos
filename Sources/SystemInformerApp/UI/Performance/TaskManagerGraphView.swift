import AppKit

struct GraphSeries: Sendable {
    enum Unit: Sendable {
        case percent, bytes, rate
        func format(_ value: Double) -> String {
            switch self {
            case .percent: Formatters.percent(value)
            case .bytes: Formatters.scaled(value)
            case .rate: Formatters.rate(value)
            }
        }
    }
    let values: [Double?]
    let dates: [Date]
    let maximum: Double
    let unit: Unit

    init(_ values: [Double?], dates: [Date] = [], unit: Unit = .percent, scale: Double? = nil) {
        self.values = values.map { value in
            guard let value, value.isFinite, value >= 0 else { return nil }
            return value
        }
        self.dates = dates
        self.unit = unit
        let largest = self.values.compactMap { $0 }.max() ?? 0
        let limit = scale ?? (unit == .percent ? 100 : largest)
        maximum = limit.isFinite && limit > 0 ? limit : 1
    }

    func position(_ index: Int) -> Double {
        if dates.count == values.count, let last = dates.last {
            return max(0, 1 - last.timeIntervalSince(dates[index]) / 60)
        }
        return values.count > 1 ? Double(index) / Double(values.count - 1) : 1
    }
    func tooltip(at fraction: Double) -> String? {
        guard !values.isEmpty else { return nil }
        var lo = 0, hi = values.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if position(mid) < fraction { lo = mid + 1 } else { hi = mid }
        }
        if lo > 0 && fraction - position(lo - 1) < position(lo) - fraction { lo -= 1 }
        if fraction < position(0) - 0.015 { return nil }
        let prefix = dates.indices.contains(lo) ? dates[lo].formatted(date: .omitted, time: .standard) + "  " : ""
        return prefix + (values[lo].map(unit.format) ?? "—")
    }
}

final class TaskManagerGraphView: NSView {
    private(set) var series = GraphSeries([])
    private var accent: UInt32 = 0
    private var title = ""
    private let miniature: Bool
    var paused = false {
        didSet {
            guard oldValue != paused else { return }
            needsDisplay = !paused
        }
    }

    init(miniature: Bool = false) {
        self.miniature = miniature
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        if !miniature {
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseMoved, .activeInKeyWindow],
                                          owner: self, userInfo: nil))
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if !paused { needsDisplay = true }
    }
    func update(_ data: GraphSeries, color: UInt32, title: String = "") {
        series = data
        accent = color
        self.title = title
        if !paused { needsDisplay = true }
    }

    override func mouseMoved(with event: NSEvent) {
        if !paused {
            toolTip = series.tooltip(at: convert(event.locationInWindow, from: nil).x / max(bounds.width, 1))
        }
    }
    override func hitTest(_ point: NSPoint) -> NSView? { miniature ? nil : super.hitTest(point) }

    override func draw(_ dirtyRect: NSRect) {
        guard !paused, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let color = accent.color
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        guard rect.width > 0, rect.height > 0 else { return }
        ctx.setFillColor(palette.windowBackground.color.cgColor)
        ctx.fill(bounds)
        ctx.setStrokeColor(color.withAlphaComponent(0.23).cgColor)
        ctx.setLineWidth(0.75)
        let step: CGFloat = miniature ? 12 : 28
        for x in stride(from: rect.maxX - step, to: rect.minX, by: -step) {
            ctx.move(to: CGPoint(x: x, y: rect.minY))
            ctx.addLine(to: CGPoint(x: x, y: rect.maxY))
        }
        for y in stride(from: rect.maxY - step, to: rect.minY, by: -step) {
            ctx.move(to: CGPoint(x: rect.minX, y: y))
            ctx.addLine(to: CGPoint(x: rect.maxX, y: y))
        }
        ctx.strokePath()
        ctx.setLineJoin(.round)
        ctx.setLineWidth(1.5)
        ctx.setStrokeColor(color.cgColor)
        ctx.setFillColor(color.withAlphaComponent(0.23).cgColor)
        var path = CGMutablePath()
        var start: CGFloat?
        func finishLine() {
            guard let x = start else { return }
            let end = path.currentPoint.x
            ctx.addPath(path)
            ctx.strokePath()
            path.addLine(to: CGPoint(x: end, y: rect.maxY))
            path.addLine(to: CGPoint(x: x, y: rect.maxY))
            path.closeSubpath()
            ctx.addPath(path)
            ctx.fillPath()
            path = CGMutablePath()
            start = nil
        }
        for (index, value) in series.values.enumerated() {
            guard let value else { finishLine(); continue }
            let point = CGPoint(x: rect.minX + rect.width * series.position(index),
                                y: rect.maxY - rect.height * min(1, value / series.maximum))
            if start == nil { start = point.x; path.move(to: point) } else { path.addLine(to: point) }
        }
        finishLine()
        ctx.setLineWidth(1)
        ctx.stroke(rect)
        if !miniature {
            let width = rect.width - 12
            let font = NSFont.systemFont(ofSize: 11, weight: .medium)
            let limit = series.unit == .percent ? "100%" : series.unit.format(series.maximum)
            drawText(title, in: NSRect(x: 6, y: 3, width: width - 65, height: 15),
                     color: palette.textPrimary.color, font: font)
            drawText(limit, in: NSRect(x: 6, y: 3, width: width, height: 15),
                     color: palette.textSecondary.color, font: font, alignment: .right)
        }
    }
}

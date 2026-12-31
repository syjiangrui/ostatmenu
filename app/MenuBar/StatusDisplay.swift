import AppKit
import CoreText
import MonitorCore

struct DisplayMode: OptionSet {
    let rawValue: Int
    static let network = Self(rawValue: 1)
    static let cpu = Self(rawValue: 2)
    static let memory = Self(rawValue: 4)
    static let all: Self = [.network, .memory, .cpu]

    // Legacy 1 and 2 were explicit single-metric choices. Zero was the default.
    static func restored(_ raw: Int) -> Self {
        (1...all.rawValue).contains(raw) ? Self(rawValue: raw) : .all
    }
}

enum MemoryStyle: Int, CaseIterable {
    case percent, meter, ring
    var label: String {
        switch self {
        case .percent: return "内存百分比"
        case .meter: return "内存负载条"
        case .ring: return "内存圆环"
        }
    }
    var width: CGFloat { self == .ring ? 20 : 26 }
}

enum CPUStyle: Int, CaseIterable {
    // Values are persisted in UserDefaults. The former history bars use the same ID.
    case percent = 0
    case meter = 1
    case history = 2
    case cores = 3

    var label: String {
        switch self {
        case .percent: return "百分比"
        case .meter: return "负载条"
        case .history: return "历史折线图"
        case .cores: return "逐核柱图"
        }
    }
}

// Keep a slot for every Mach processor index, including idle cores and missing samples.
struct CoreBars: Equatable {
    let loads: [Int?]
    var width: CGFloat {
        let count = CGFloat(loads.count)
        switch loads.count {
        case ...5: return 27
        case ...8: return count * 4 + 5
        case ...16: return count * 3 + 5
        default: return count * 2 + 5
        }
    }

    init(_ readings: [Double?]?, fallbackCount: Int) {
        if let readings, !readings.isEmpty {
            loads = readings.map { $0.map { Int(($0 * 100).rounded()) } }
        } else {
            loads = Array(repeating: nil, count: max(1, fallbackCount))
        }
    }

    func draw(in context: CGContext, plot: CGRect) {
        // Snap each boundary to the 2x grid, leaving 1 pt between adjacent bars.
        let pitch = (plot.width + 1) * 2 / CGFloat(loads.count)
        func edge(_ index: Int) -> CGFloat {
            plot.minX + (CGFloat(index) * pitch).rounded() / 2
        }
        context.saveGState()
        for (index, load) in loads.enumerated() {
            let x = edge(index)
            let slot = CGRect(x: x, y: plot.minY, width: edge(index + 1) - x - 1, height: plot.height)
            context.setFillColor(gray: 0, alpha: 0.22)
            context.fill(slot)
            if let load {
                guard load > 0 else { continue }
                let height = max(1, (slot.height * CGFloat(load) / 50).rounded() / 2)
                context.setFillColor(gray: 0, alpha: 1)
                context.fill(CGRect(x: slot.minX, y: slot.minY, width: slot.width, height: height))
            } else {
                context.setFillColor(gray: 0, alpha: 0.52)
                context.fill(CGRect(x: slot.minX, y: slot.midY - 0.5, width: slot.width, height: 1))
            }
        }
        context.restoreGState()
    }
}

struct StatusDisplay {
    let mode: DisplayMode
    let style: CPUStyle
    let memoryStyle: MemoryStyle
    let memoryLevel: Int
    let cpu, down, up: String
    let paused: Bool
    let level: Int
    let history: [Int?]
    let coreBars: CoreBars?

    private static let networkWidth: CGFloat = 54
    private static let gap: CGFloat = 5
    private static let historyCount = 12
    private static let hostCoreCount = ProcessInfo.processInfo.processorCount

    init(
        mode: DisplayMode, style: CPUStyle, snapshot: Snapshot, paused: Bool,
        memoryStyle: MemoryStyle = .percent, fallbackCoreCount: Int? = nil
    ) {
        self.mode = mode
        self.style = style
        self.paused = paused
        self.memoryStyle = memoryStyle
        let sample = snapshot.last
        memoryLevel = sample?.memory.map { Int(($0.fraction * 100).rounded()) } ?? -1
        level = sample?.cpu.map { Int(($0.total * 100).rounded()) } ?? -1
        cpu = level < 0 ? "—" : "\(level)%"
        down = Self.rate(sample?.network?.down)
        up = Self.rate(sample?.network?.up)
        history =
            style == .history && mode.contains(.cpu)
            ? snapshot.history.suffix(Self.historyCount).map { s in
                s.cpu.map { Int(($0.total * 100).rounded()) }
            } : []
        coreBars =
            style == .cores && mode.contains(.cpu)
            ? CoreBars(sample?.cpu?.cores, fallbackCount: fallbackCoreCount ?? Self.hostCoreCount) : nil
    }

    // Three numeric characters keep both rows legible even at the MB/s boundary.
    static func rate(_ speed: Double?) -> String {
        guard var v = speed, v.isFinite, v >= 0 else { return "—" }
        if v == 0 { return "0.0 KB/s" }
        let units = ["B/s", "KB/s", "MB/s", "GB/s", "TB/s"]
        var index = 0
        while v >= 999.5 && index < units.count - 1 {
            v /= 1000
            index += 1
        }
        let decimal = index != 0 && v < 9.95
        return String(format: decimal ? "%.1f " : "%.0f ", v) + units[index]
    }

    private var memoryText: String { memoryLevel < 0 ? "—" : "\(memoryLevel)%" }

    var summary: String {
        if paused { return "oStatMenu 已暂停" }
        let base = "上传 \(up)　下载 \(down)　CPU \(cpu)"
        let cores = coreBars.map { " · \($0.loads.count) 核" } ?? ""
        return "\(base)\(cores)　内存 \(memoryText)"
    }

    private var cpuWidth: CGFloat {
        switch style {
        case .percent, .meter: return 26
        case .history: return 41
        case .cores: return coreBars?.width ?? 0
        }
    }

    // Keep the status item anchored even when rates cross unit boundaries.
    var width: CGFloat {
        var result: CGFloat = 0
        if mode.contains(.network) { result += Self.networkWidth }
        if mode.contains(.memory) { result += memoryStyle.width }
        if mode.contains(.cpu) { result += cpuWidth }
        return result + CGFloat(mode.rawValue.nonzeroBitCount - 1) * Self.gap
    }
    var itemLength: CGFloat { width + 8 }

    func drawsSameImage(as other: StatusDisplay) -> Bool {
        if paused || other.paused { return paused == other.paused && width == other.width }
        guard mode == other.mode else { return false }
        if mode.contains(.network) && (up != other.up || down != other.down) { return false }
        if mode.contains(.memory) && (memoryStyle != other.memoryStyle || memoryLevel != other.memoryLevel) {
            return false
        }
        if !mode.contains(.cpu) { return true }
        guard style == other.style else { return false }
        switch style {
        case .percent, .meter: return level == other.level
        case .history: return history == other.history
        case .cores: return coreBars == other.coreBars
        }
    }

    @MainActor func image() -> NSImage {
        let size = NSSize(width: width, height: 22)
        let image = NSImage(size: size)
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(width) * 2, pixelsHigh: 44,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: rep)?.cgContext
        else { return image }
        context.scaleBy(x: 2, y: 2)
        context.setFillColor(gray: 0, alpha: 1)
        context.setStrokeColor(gray: 0, alpha: 1)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        if paused {
            for x in [width / 2 - 4, width / 2 + 1.25] {
                let rect = CGRect(x: x, y: 4.5, width: 2.75, height: 13)
                context.addPath(CGPath(roundedRect: rect, cornerWidth: 1, cornerHeight: 1, transform: nil))
                context.fillPath()
            }
        } else {
            if mode.contains(.network) { drawNetwork(context) }
            if mode.contains(.memory) {
                drawMemory(context, origin: mode.contains(.network) ? Self.networkWidth + Self.gap : 0)
            }
            if mode.contains(.cpu) { drawCPU(context, origin: width - cpuWidth) }
        }
        rep.size = size
        image.addRepresentation(rep)
        image.isTemplate = true
        image.accessibilityDescription = summary
        return image
    }

    // Baselines are snapped to the 2x grid. Only the longest readings need fitting.
    private func text(
        _ string: String, in context: CGContext, x: CGFloat, baseline: CGFloat,
        size: CGFloat, width: CGFloat, centered: Bool = false
    ) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold),
            .kern: -0.18, .foregroundColor: NSColor.black,
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
        let measured = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let spare = max(0, width - measured)
        let offset = centered ? spare / 2 : min(4.5, spare)
        context.saveGState()
        context.translateBy(x: ((x + offset) * 2).rounded() / 2, y: baseline)
        if measured > width { context.scaleBy(x: width / measured, y: 1) }
        context.textPosition = .zero
        CTLineDraw(line, context)
        context.restoreGState()
    }

    private func drawNetwork(_ context: CGContext) {
        for (value, y, direction) in [(up, CGFloat(16.5), CGFloat(1)), (down, 6.0, -1)] {
            let tip = CGPoint(x: 4, y: y + direction * 3.5)
            context.setLineWidth(1.3)
            context.move(to: CGPoint(x: 4, y: y - direction * 3.5))
            context.addLine(to: tip)
            context.move(to: CGPoint(x: 1, y: tip.y - direction * 3))
            context.addLine(to: tip)
            context.addLine(to: CGPoint(x: 7, y: tip.y - direction * 3))
            context.strokePath()
            text(value, in: context, x: 10, baseline: y - 3.5, size: 10.5, width: Self.networkWidth - 10)
        }
    }

    private func drawReading(
        _ context: CGContext, at x: CGFloat, title: String, value: String, level: Int, meter: Bool
    ) {
        text(title, in: context, x: x, baseline: 13, size: 9.5, width: 26, centered: true)
        guard meter, level >= 0 else {
            text(value, in: context, x: x, baseline: 2.5, size: 10.5, width: 26, centered: true)
            return
        }
        let track = CGRect(x: x + 1, y: 3, width: 24, height: 6)
        context.saveGState()
        context.addPath(CGPath(roundedRect: track, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil))
        context.clip()
        context.setFillColor(gray: 0, alpha: 0.22)
        context.fill(track)
        if level > 0 {
            context.setFillColor(gray: 0, alpha: 1)
            context.fill(
                CGRect(
                    x: track.minX, y: track.minY, width: max(1, track.width * CGFloat(level) / 100),
                    height: track.height))
        }
        context.restoreGState()
    }

    private func drawMemory(_ context: CGContext, origin x: CGFloat) {
        if memoryStyle != .ring {
            drawReading(
                context, at: x, title: "MEM", value: memoryText, level: memoryLevel,
                meter: memoryStyle == .meter)
            return
        }
        let center = CGPoint(x: x + 10, y: 11)
        context.saveGState()
        context.setLineWidth(3)
        context.setStrokeColor(gray: 0, alpha: 0.25)
        context.strokeEllipse(in: CGRect(x: x + 2, y: 3, width: 16, height: 16))
        if memoryLevel > 0 {
            context.setStrokeColor(gray: 0, alpha: 1)
            context.addArc(
                center: center, radius: 8, startAngle: .pi / 2,
                endAngle: .pi / 2 - .pi * CGFloat(memoryLevel) / 50, clockwise: true)
            context.strokePath()
        } else if memoryLevel < 0 {
            context.fill(CGRect(x: x + 7, y: 10.5, width: 6, height: 1))
        }
        context.restoreGState()
    }

    private func drawCPU(_ context: CGContext, origin x: CGFloat) {
        switch style {
        case .percent, .meter:
            drawReading(context, at: x, title: "CPU", value: cpu, level: level, meter: style == .meter)
        case .history, .cores:
            let frame = CGRect(x: x, y: 1, width: cpuWidth, height: 20)
            context.saveGState()
            context.setStrokeColor(gray: 0, alpha: 0.58)
            context.setLineWidth(1)
            context.addPath(
                CGPath(
                    roundedRect: frame.insetBy(dx: 0.5, dy: 0.5),
                    cornerWidth: 2.5, cornerHeight: 2.5, transform: nil))
            context.strokePath()
            context.restoreGState()
            let plot = frame.insetBy(dx: 3, dy: 3)
            if style == .history {
                drawHistory(in: context, plot: plot)
            } else {
                coreBars?.draw(in: context, plot: plot)
            }
        }
    }

    // The newest sample stays at the right edge. Never join across a missing reading.
    private func drawHistory(in context: CGContext, plot: CGRect) {
        let bounds = plot.insetBy(dx: 0.5, dy: 0)
        let step = bounds.width / CGFloat(Self.historyCount - 1)
        context.setLineWidth(1.35)
        for run in history.indices.split(whereSeparator: { history[$0] == nil }) {
            let points = run.compactMap { index -> CGPoint? in
                guard let value = history[index] else { return nil }
                return CGPoint(
                    x: bounds.maxX - CGFloat(history.count - 1 - index) * step,
                    y: bounds.minY + CGFloat(value) / 100 * bounds.height)
            }
            if points.count > 1 {
                context.addLines(between: points)
                context.strokePath()
            }
            if let last = points.last, points.count == 1 || run.last == history.indices.last {
                context.fillEllipse(in: CGRect(x: last.x - 1.1, y: last.y - 1.1, width: 2.2, height: 2.2))
            }
        }
    }
}

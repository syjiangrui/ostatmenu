import AppKit
import MacSensors
import MonitorCore
import PanelBridge

@MainActor
final class Surface: NSView {
    enum Page: UInt32 { case overview, memory, cpu }
    static let size = NSSize(width: Int(OM_WIDTH), height: Int(OM_HEIGHT))

    var action: ((Int32) -> Void)?
    private var panel: OpaquePointer?
    private var screenScale = 0
    private var points = [OMPoint]()
    private var cores = [OMCore]()
    private var memory = OMMemory()
    private var processes = [OMProcess]()
    private(set) var processTotal: Int32 = -1
    private var readable: UInt32 = 0
    private(set) var page = Page.overview
    private var scope = ""
    private var duration = 60
    private var paused = false
    private var pointer = NSPoint(x: -1, y: -1)
    private var pressed: Int32 = 0
    private var tracking: NSTrackingArea?
    private(set) var active = false
    private(set) var frameCount = 0
    private(set) var image: CGImage?
    private var releaseWork: DispatchWorkItem?
    private let warning = NSTextField(labelWithString: "暂时无法绘图，请重新打开面板")

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.contents = image }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        wantsLayer = true
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        warning.frame = NSRect(x: 12, y: bounds.midY - 22, width: bounds.width - 24, height: 44)
        warning.alignment = .center
        warning.isHidden = true
        addSubview(warning)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }
    required init?(coder: NSCoder) { nil }
    deinit { if let panel { om_destroy(panel) } }

    func show(scale: CGFloat) {
        releaseWork?.cancel()
        releaseWork = nil
        active = true
        setScale(scale)
    }

    func hide() {
        guard active else { return }
        active = false
        setPage(.overview)
        pressed = 0
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.active else { return }
            self.releasePanel()
            self.layer?.contents = nil
            self.image = nil
        }
        releaseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: work)
    }

    private func releasePanel() {
        if let panel { om_destroy(panel) }
        panel = nil
    }

    private func setScale(_ value: CGFloat) {
        let scale = value >= 1.5 ? 2 : 1
        if scale == screenScale && panel != nil { return }
        releasePanel()
        screenScale = scale
        layer?.contentsScale = CGFloat(scale)
        panel = om_create(
            UInt32(OM_ABI), MemoryLayout<OMInput>.stride, MemoryLayout<OMPoint>.stride,
            MemoryLayout<OMFrame>.stride, UInt32(scale))
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        if active { drawFrame() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        guard active, let window else { return }
        setScale(window.backingScaleFactor)
        drawFrame()
    }

    func setPage(_ page: Page) {
        self.page = page
        pointer = NSPoint(x: -1, y: -1)
        processes.removeAll()
        processTotal = -1
        readable = 0
        if active { drawFrame() }
    }

    func setProcesses(_ result: ProcessRanking) {
        readable = UInt32(result.readable)
        processTotal = Int32(result.total)
        processes = result.rows.map { process in
            var row = OMProcess()
            row.value = process.value
            row.pid = process.pid
            withUnsafeMutableBytes(of: &row.name) { bytes in
                bytes.copyBytes(from: process.name.utf8.prefix(bytes.count - 1))
            }
            return row
        }
        drawFrame()
    }

    func present(_ data: Snapshot, seconds: Int, scope: String, paused: Bool, summary: String) {
        guard active else { return }
        self.scope = scope
        self.duration = seconds
        self.paused = paused
        setAccessibilityLabel(summary + "，\(scope)，最近 \(seconds/60) 分钟")
        let time = data.last?.time ?? 0
        points = data.history.map { s in
            OMPoint(
                age: max(0, time - s.time), user: s.cpu?.user ?? -1, system: s.cpu?.system ?? -1,
                down: s.network?.down ?? -1, up: s.network?.up ?? -1,
                memory: s.memory?.fraction ?? -1, starts_segment: s.startsSegment ? 1 : 0)
        }
        if let m = data.last?.memory {
            memory = OMMemory(
                total: m.total, app: m.app, wired: m.wired, compressed: m.compressed,
                swap_used: m.swap.map(Int64.init) ?? -1, pressure: m.pressure.rawValue)
        } else {
            memory = OMMemory()
        }
        let loads = data.last?.cpu?.cores
        let count = loads?.count ?? data.clocks.count
        cores = (0..<count).map { index in
            let clock = data.clocks.count == count ? data.clocks[index] : nil
            return OMCore(
                load: loads?[index] ?? -1, ghz: clock?.ghz ?? -1,
                active_ticks: clock?.activeTicks ?? 0, kind: clock?.kind.rawValue ?? 0)
        }
        drawFrame()
    }

    private func drawFrame() {
        guard active else { return }
        guard let panel else {
            warning.isHidden = false
            return
        }
        var frame = OMFrame()
        let status = points.withUnsafeBufferPointer { history in
            cores.withUnsafeBufferPointer { values in
                processes.withUnsafeBufferPointer { rows in
                    scope.withCString { name in
                        var input = OMInput(
                            points: history.baseAddress, cores: values.baseAddress, interface_name: name,
                            processes: rows.baseAddress, memory: memory, process_count: UInt32(rows.count),
                            readable: readable, process_total: processTotal,
                            count: UInt32(history.count), core_count: UInt32(values.count),
                            interface_bytes: UInt32(scope.utf8.count),
                            window_seconds: UInt32(duration), paused: paused ? 1 : 0,
                            page: page.rawValue,
                            light: effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua ? 1 : 0,
                            hover_x: Float(pointer.x), hover_y: Float(pointer.y))
                        return om_render(panel, &input, &frame)
                    }
                }
            }
        }
        frameCount += 1
        guard status == 0, let pixels = frame.pixels, Int(frame.width) == Int(OM_WIDTH) * screenScale,
            Int(frame.height) == Int(OM_HEIGHT) * screenScale
        else {
            releasePanel()
            warning.isHidden = false
            image = nil
            layer?.contents = nil
            return
        }
        guard frame.changed != 0 || image == nil else { return }
        let w = Int(frame.width)
        let h = Int(frame.height)
        let data = Data(bytes: pixels, count: w * h * 4)
        let format = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let provider = CGDataProvider(data: data as CFData),
            let cg = CGImage(
                width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: space,
                bitmapInfo: CGBitmapInfo(rawValue: format), provider: provider, decode: nil,
                shouldInterpolate: false, intent: .defaultIntent)
        else { return }
        warning.isHidden = true
        image = cg
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contents = cg
        CATransaction.commit()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds, options: [.activeAlways, .mouseEnteredAndExited, .mouseMoved, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }
    private func point(_ e: NSEvent) -> NSPoint { convert(e.locationInWindow, from: nil) }
    private func hit(_ point: NSPoint) -> Int32 {
        om_action(Float(point.x), Float(point.y), page.rawValue)
    }
    override func mouseMoved(with event: NSEvent) {
        let p = point(event)
        let current = hit(p)
        let previous = hit(pointer)
        let inspect = current == OM_INSPECT
        (inspect || current == OM_NONE ? NSCursor.arrow : NSCursor.pointingHand).set()
        let update = current != previous || inspect || current == OM_CPU
        pointer = p
        if update { drawFrame() }
    }
    override func mouseExited(with event: NSEvent) {
        pointer = NSPoint(x: -1, y: -1)
        NSCursor.arrow.set()
        drawFrame()
    }
    override func mouseDown(with event: NSEvent) {
        let p = point(event)
        pressed = hit(p)
    }
    override func mouseUp(with event: NSEvent) {
        let p = point(event)
        let a = hit(p)
        if a != OM_INSPECT && a != OM_NONE && pressed == a { action?(a) }
        pressed = 0
    }
    override func rightMouseDown(with event: NSEvent) { action?(Int32(OM_MENU)) }
    override func keyDown(with event: NSEvent) {
        switch event.charactersIgnoringModifiers {
        case "1": action?(Int32(OM_MINUTE))
        case "5": action?(Int32(OM_FIVE))
        case "m", "M": if !event.isARepeat { action?(Int32(OM_MEMORY)) }
        case "c", "C": if !event.isARepeat { action?(Int32(OM_CPU)) }
        case " ": if !event.isARepeat { action?(Int32(OM_PAUSE)) }
        case "\u{1b}": cancelOperation(nil)
        default: super.keyDown(with: event)
        }
    }
    override func cancelOperation(_ sender: Any?) { action?(page == .overview ? -1 : Int32(OM_BACK)) }
}

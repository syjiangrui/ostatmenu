import AppKit
import MacSensors
import MonitorCore
import PanelBridge

@MainActor
final class Surface: NSView {
    enum Page: UInt32 { case overview, memory, cpu, network }
    static let size = NSSize(width: Int(OM_WIDTH), height: Int(OM_HEIGHT))

    var action: ((Int32) -> Void)?
    private var panel: OpaquePointer?
    private var screenScale = 0
    private var frameTimeout: DispatchWorkItem?
    private var content = PanelContent()
    var processTotal: Int32 { content.processTotal }
    private(set) var page = Page.overview
    private var pointer = NSPoint(x: -1, y: -1)
    private var pressed: Int32 = 0
    private var tracking: NSTrackingArea?
    private(set) var active = false
    private(set) var frameCount = 0
    var frameTimes: [Double]?  // Enabled only by --verify --profile.
    private(set) var image: CGImage?
    private var releaseWork: DispatchWorkItem?
    private let warning = NSTextField(labelWithString: "暂时无法绘图，请重新打开面板")

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.contents = image }

    // A network sample and its ranking arrive separately. Draw when the
    // second update arrives, or after one frame if only one arrives.
    private func requestFrame() {
        guard page == .network, window != nil, frameTimeout == nil else {
            drawFrame()
            return
        }
        let timeout = DispatchWorkItem { [weak self] in self?.drawFrame() }
        frameTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(16), execute: timeout)
    }

    private func cancelPendingFrame() {
        frameTimeout?.cancel()
        frameTimeout = nil
    }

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
        cancelPendingFrame()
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
        content.setProcesses(nil)
        if active { drawFrame() }
    }

    func setProcesses(_ result: ProcessRanking) {
        content.setProcesses(result)
        requestFrame()
    }

    func present(_ data: Snapshot, seconds: Int, scope: String, paused: Bool, summary: String) {
        guard active else { return }
        if page == .network, (paused && scope != content.scope) || (content.paused && !paused) {
            content.setProcesses(nil)
        }
        content.update(data, seconds: seconds, scope: scope, paused: paused)
        setAccessibilityLabel(summary + "，\(scope)，最近 \(seconds/60) 分钟")
        requestFrame()
    }

    private func drawFrame() {
        cancelPendingFrame()
        guard active else { return }
        guard let panel else {
            warning.isHidden = false
            return
        }
        let start = frameTimes == nil ? 0 : SystemSensors.time
        defer { frameTimes?.append((SystemSensors.time - start) * 1000) }
        frameCount += 1
        let light = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua
        guard
            let cg = content.render(
                on: panel, scale: screenScale, page: page.rawValue, pointer: pointer,
                light: light, previous: image)
        else {
            releasePanel()
            warning.isHidden = false
            image = nil
            layer?.contents = nil
            return
        }
        guard cg !== image else { return }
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
    private func movePointer(to point: NSPoint) {
        let action = hit(point)
        (action == OM_INSPECT || action == OM_NONE ? NSCursor.arrow : NSCursor.pointingHand).set()
        pointer = point
        if om_hover_changed(panel, Float(point.x), Float(point.y)) != 0 { drawFrame() }
    }

    override func mouseMoved(with event: NSEvent) { movePointer(to: point(event)) }
    override func mouseExited(with event: NSEvent) { movePointer(to: NSPoint(x: -1, y: -1)) }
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
        case "n", "N": if !event.isARepeat { action?(Int32(OM_NETWORK)) }
        case "m", "M": if !event.isARepeat { action?(Int32(OM_MEMORY)) }
        case "c", "C": if !event.isARepeat { action?(Int32(OM_CPU)) }
        case " ": if !event.isARepeat { action?(Int32(OM_PAUSE)) }
        case "\u{1b}": cancelOperation(nil)
        default: super.keyDown(with: event)
        }
    }
    override func cancelOperation(_ sender: Any?) { action?(page == .overview ? -1 : Int32(OM_BACK)) }
}

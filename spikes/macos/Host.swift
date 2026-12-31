import AppKit

private let size = NSSize(width: 360, height: 354)

@MainActor
final class Surface: NSView {
    private let panel: OpaquePointer
    private let scale: Int
    var samples: [Reading]
    private(set) var mode: Int32 = 0
    private(set) var image: CGImage?
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.contents = image }

    init(samples: [Reading], scale: Int) {
        self.samples = samples
        self.scale = scale
        self.panel = panel_create(Float(scale))!
        super.init(frame: NSRect(origin: .zero, size: size))
        wantsLayer = true
        layer?.contentsScale = CGFloat(scale)
        render()
    }

    required init?(coder: NSCoder) { fatalError("No storyboard") }
    deinit { panel_destroy(panel) }

    func render(event: Int32 = 0, at p: NSPoint = .zero) {
        let width = Int(size.width) * scale
        let height = Int(size.height) * scale
        let pixels = samples.withUnsafeBufferPointer {
            panel_frame(panel, $0.baseAddress, $0.count, event, Float(p.x), Float(p.y), &mode)
        }
        guard let pixels else { fatalError("CPUI frame unavailable") }
        // Copy before the next frame. Core Animation may retain the image asynchronously.
        let data = Data(bytes: pixels, count: width * height * 4)
        let format = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        image = CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: format), provider: CGDataProvider(data: data as CFData)!,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        layer?.contents = image
    }

    override func mouseDown(with event: NSEvent) {
        render(event: 1, at: convert(event.locationInWindow, from: nil))
    }
    override func mouseUp(with event: NSEvent) {
        render(event: 2, at: convert(event.locationInWindow, from: nil))
    }

    func check() throws {
        let click = NSPoint(x: 120, y: 75)
        precondition(mode == 0)
        render(event: 1, at: click)
        render(event: 2, at: click)
        precondition(mode == 1, "press and release did not change the CPUI view")
        render(event: 1, at: click)
        render(event: 2, at: click)
        precondition(mode == 0)
        render()
        let png = NSBitmapImageRep(cgImage: image!).representation(using: .png, properties: [:])!
        try png.write(to: URL(fileURLWithPath: "panel@\(scale)x.png"))
        // Rotate the 32 real samples to force changed chart contents on every frame.
        let original = samples
        var elapsed = [Double]()
        let startCPU = ProcessClock()
        for _ in 0..<200 {
            autoreleasepool {
                let first = samples.removeFirst()
                var incoming = original.last!
                incoming.user = first.user
                incoming.system = first.system
                samples.append(incoming)
                let start = DispatchTime.now().uptimeNanoseconds
                render()
                elapsed.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            }
        }
        ProcessClock().compare(since: startCPU)
        samples = original
        render()
        elapsed.sort()
        print(
            String(
                format: "%dx  %dx%d  input=ok  render+copy p50=%.3fms p95=%.3fms",
                scale, image!.width, image!.height, elapsed[99], elapsed[189]))
    }
}

@MainActor
final class PopoverCheck: NSObject, NSApplicationDelegate {
    private let data: [Reading]
    private var item: NSStatusItem?
    private let popover = NSPopover()
    init(_ data: [Reading]) { self.data = data }

    func applicationDidFinishLaunching(_ note: Notification) {
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item = status
        let button = status.button!
        button.title = String(format: "CPU %.0f%%", data.last!.user + data.last!.system)
        button.target = self
        button.action = #selector(toggle(_:))
        let controller = NSViewController()
        controller.view = Surface(samples: data, scale: Int(button.window?.backingScaleFactor ?? 2))
        popover.contentViewController = controller
        popover.contentSize = size
        popover.behavior = .transient
        popover.animates = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            button.performClick(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                let shown = self.popover.isShown && controller.view.window != nil
                button.performClick(nil)
                let closed = !self.popover.isShown
                NSStatusBar.system.removeStatusItem(status)
                print("status item: shown=\(shown) closed=\(closed)")
                precondition(shown && closed, "Expected a visible status button in a GUI session")
                NSApp.terminate(nil)
            }
        }
    }

    @objc func toggle(_ sender: NSStatusBarButton) {
        if popover.isShown {
            popover.close()
        } else {
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        }
    }
}

@main
struct Check {
    @MainActor static func main() throws {
        let samples = try collect()
        for scale in [1, 2] { try Surface(samples: samples, scale: scale).check() }
        if CommandLine.arguments.contains("--popover") {
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            let delegate = PopoverCheck(samples)
            app.delegate = delegate
            withExtendedLifetime(delegate) { app.run() }
        }
    }
}

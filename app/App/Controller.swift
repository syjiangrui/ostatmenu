import AppKit
import MacSensors
import MonitorCore
import PanelBridge

@MainActor
final class Controller: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let popover = NSPopover()
    let surface = Surface()
    let sampler = Sampler()
    var item: NSStatusItem?
    var lastDisplay: StatusDisplay?
    var latest = Snapshot()
    var wifi = Set<String>()
    var generation = 0
    var seconds = 60
    var mode = DisplayMode.all
    var memoryStyle = MemoryStyle.percent
    var cpuStyle = CPUStyle.percent
    var policy = SamplingPolicy()
    private var processTask: Task<Void, Never>?
    private var streamTask: Task<Void, Never>?
    private let preferences = UserDefaults.standard
    private var launched = false
    private var closedByClickAt: TimeInterval?
    private let isChecking = CommandLine.arguments.contains("--verify")

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !isChecking {
            mode = DisplayMode.restored(preferences.integer(forKey: "mode"))
            memoryStyle = MemoryStyle(rawValue: preferences.integer(forKey: "memoryStyle")) ?? .percent
            cpuStyle = CPUStyle(rawValue: preferences.integer(forKey: "cpuStyle")) ?? .percent
            let period = preferences.integer(forKey: "interval")
            if [1, 2, 5].contains(period) { policy.seconds = period }
            seconds = preferences.integer(forKey: "window") == 300 ? 300 : 60
            if let name = preferences.string(forKey: "interface"), name.utf8.count <= Int(IF_NAMESIZE) {
                policy.scope = .named(name)
            }
        }
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item = status
        guard let button = status.button else {
            NSApp.terminate(nil)
            return
        }
        button.target = self
        button.action = #selector(statusClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.imagePosition = .imageOnly
        button.setAccessibilityLabel("oStatMenu")
        let controller = NSViewController()
        controller.view = surface
        popover.contentViewController = controller
        popover.contentSize = Surface.size
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        surface.action = { [weak self] in self?.performPanelAction($0) }
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(
            self, selector: #selector(sleeping), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(
            self, selector: #selector(waking), name: NSWorkspace.didWakeNotification, object: nil)
        let nc = NotificationCenter.default
        nc.addObserver(
            self, selector: #selector(energyChanged), name: .NSProcessInfoPowerStateDidChange, object: nil)
        nc.addObserver(
            self, selector: #selector(energyChanged), name: ProcessInfo.thermalStateDidChangeNotification,
            object: nil)
        policy.conserve = shouldConserve
        loadInterfaceNames()
        let stream = sampler.snapshots
        streamTask = Task { [weak self] in
            for await snapshot in stream {
                guard let self, snapshot.generation == self.generation else { continue }
                self.latest = snapshot
                self.update()
            }
        }
        applyPolicy()
        launched = true
        if isChecking {
            Task { await self.verify() }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard launched else { return true }
        DispatchQueue.main.async { self.menu().popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil) }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        processTask?.cancel()
        streamTask?.cancel()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        if let item { NSStatusBar.system.removeStatusItem(item) }
    }

    func applyPolicy() {
        generation += 1
        let detail: Sampler.Detail
        switch surface.page {
        case .overview, .memory: detail = .none
        case .cpu: detail = .cpu
        case .network:
            detail = .network { [weak self, generation] list in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == generation else { return }
                    self.surface.setProcesses(list)
                }
            }
        }
        sampler.configure(policy, generation: generation, detail: detail)
        updateLocalProcessScan()
    }

    private func updateLocalProcessScan() {
        guard surface.page == .cpu || surface.page == .memory, policy.interval != nil else {
            processTask?.cancel()
            processTask = nil
            return
        }
        guard processTask == nil else { return }
        let scanner = ProcessScanner(cpu: surface.page == .cpu)
        processTask = Task(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                let list = await scanner.read()
                guard !Task.isCancelled else { return }
                if let list { self?.surface.setProcesses(list) }
                try? await Task.sleep(for: list == nil ? .milliseconds(500) : .seconds(5))
            }
        }
    }

    func save() {
        guard !isChecking else { return }
        preferences.set(mode.rawValue, forKey: "mode")
        preferences.set(memoryStyle.rawValue, forKey: "memoryStyle")
        preferences.set(cpuStyle.rawValue, forKey: "cpuStyle")
        preferences.set(policy.seconds, forKey: "interval")
        preferences.set(seconds, forKey: "window")
        switch policy.scope {
        case .automatic: preferences.removeObject(forKey: "interface")
        case .named(let name): preferences.set(name, forKey: "interface")
        }
    }

    private var shouldConserve: Bool {
        let info = ProcessInfo.processInfo
        return info.isLowPowerModeEnabled || info.thermalState == .serious || info.thermalState == .critical
    }
    @objc private func energyChanged() {
        let value = shouldConserve
        guard value != policy.conserve else { return }
        policy.conserve = value
        applyPolicy()
    }
    @objc func sleeping() {
        popover.close()
        policy.asleep = true
        applyPolicy()
    }
    @objc func waking() {
        policy.asleep = false
        policy.conserve = shouldConserve
        loadInterfaceNames()
        applyPolicy()
    }

    private func loadInterfaceNames() {
        Task { [weak self] in
            let names = await Task.detached(priority: .utility) { SystemSensors.wifiInterfaces() }.value
            self?.wifi = names
            self?.update()
        }
    }

    func update() {
        let display = StatusDisplay(
            mode: mode, style: cpuStyle, snapshot: latest, paused: policy.paused,
            memoryStyle: memoryStyle, fallbackCoreCount: lastDisplay?.coreBars?.loads.count)
        let summary = display.summary
        if let button = item?.button {
            if lastDisplay?.itemLength != display.itemLength { item?.length = display.itemLength }
            if lastDisplay?.drawsSameImage(as: display) != true { button.image = display.image() }
            if lastDisplay?.summary != summary {
                button.toolTip = summary + "\n单击查看历史，右键打开设置"
                button.setAccessibilityValue(summary)
                button.image?.accessibilityDescription = summary
            }
            lastDisplay = display
        }
        if surface.active {
            surface.present(
                latest, seconds: seconds, scope: interfaceLabel, paused: policy.paused, summary: summary
            )
        }
    }

    var interfaceLabel: String {
        switch policy.scope {
        case .automatic: return "自动汇总"
        case .named(let name):
            if !latest.interfaces.contains(name) { return "\(name) · 未连接" }
            return wifi.contains(name) ? "Wi-Fi · \(name)" : name
        }
    }

    @objc func statusClick(_ sender: NSStatusBarButton) {
        if let event = NSApp.currentEvent, event.type == .rightMouseUp || event.modifierFlags.contains(.control)
        {
            popover.close()
            menu().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY), in: sender)
            return
        }
        if popover.isShown {
            popover.close()
            return
        }
        // A transient popover can dismiss on mouse-down before the button receives mouse-up.
        if let at = closedByClickAt, ProcessInfo.processInfo.systemUptime - at < 0.35 {
            closedByClickAt = nil
            return
        }
        showPopover(sender)
    }

    func showPopover(_ button: NSStatusBarButton) {
        policy.expanded = true
        applyPolicy()
        surface.show(scale: button.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
        update()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        if popover.isShown { surface.window?.makeFirstResponder(surface) } else { stopPresentation() }
    }

    func popoverWillClose(_ notification: Notification) {
        if let button = item?.button, let window = button.window,
            NSApp.currentEvent?.type == .leftMouseDown,
            window.convertToScreen(button.convert(button.bounds, to: nil)).contains(NSEvent.mouseLocation)
        {
            closedByClickAt = ProcessInfo.processInfo.systemUptime
        }
        stopPresentation()
    }
    private func stopPresentation() {
        surface.hide()
        policy.expanded = false
        applyPolicy()
    }

    private func navigate(to target: Surface.Page) {
        processTask?.cancel()
        processTask = nil
        surface.setPage(target == surface.page ? .overview : target)
        applyPolicy()
    }

    func performPanelAction(_ value: Int32) {
        switch Int(value) {
        case OM_MINUTE, OM_FIVE:
            seconds = Int(value) == OM_MINUTE ? 60 : 300
            save()
            update()
        case OM_NETWORK: navigate(to: .network)
        case OM_MEMORY: navigate(to: .memory)
        case OM_CPU: navigate(to: .cpu)
        case OM_BACK: navigate(to: .overview)
        case OM_PAUSE: togglePause()
        case OM_MENU: menu().popUp(positioning: nil, at: NSPoint(x: 211, y: 42), in: surface)
        case OM_INTERFACES: interfaces().popUp(positioning: nil, at: NSPoint(x: 171, y: 79), in: surface)
        case -1: popover.close()
        default: break
        }
    }
}

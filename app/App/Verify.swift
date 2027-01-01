import AppKit
import MacSensors
import MonitorCore
import PanelBridge

extension Controller {
    // Only invoked from the command line with --verify. Does not alter saved settings.
    func verify() async {
        func check(_ condition: Bool, _ message: String) {
            if !condition {
                FileHandle.standardError.write(Data("FAIL \(message)\n".utf8))
                exit(1)
            }
        }
        func sleep(_ seconds: Double) async {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
        }
        func emit(_ text: String) {
            print(text)
            fflush(stdout)
        }
        func firstRead(_ label: String, since start: Double, ready: () -> Bool) async {
            while !ready(), SystemSensors.time - start < 1.5 { await sleep(0.01) }
            check(ready(), "\(label) did not arrive before the regular sample")
            emit(String(format: "%@ first read: %.0f ms", label, (SystemSensors.time - start) * 1000))
        }
        func write(_ image: CGImage?, _ name: String) {
            guard let image,
                let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else {
                check(false, "missing image \(name)")
                return
            }
            let dest = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(
                name)
            do { try data.write(to: dest) } catch { check(false, "\(error)") }
        }
        guard let button = item?.button else {
            check(false, "status button absent")
            return
        }
        if CommandLine.arguments.contains("--profile") {
            await profile(button, check: check)
            return
        }
        // Keep the verification-only status item visible, but don't mix user
        // clicks with a closed-panel measurement. Restore its action before testing it.
        let action = button.action
        button.action = nil
        let wait = CommandLine.arguments.contains("--history") ? 62.0 : 4.4
        await sleep(1.5)
        let t0 = SystemSensors.time
        let start = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        await sleep(wait)
        let cpu =
            Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - start) / 1e9 / (SystemSensors.time - t0)
            * 100
        button.action = action
        check(
            surface.frameCount == 0,
            "initial measurement interrupted by popover activity (frames=\(surface.frameCount))")
        check(latest.last?.cpu != nil, "CPU baseline")
        check(latest.last?.memory?.total == ProcessInfo.processInfo.physicalMemory, "physical memory")
        check(
            lastDisplay?.memoryLevel == latest.last?.memory.map { Int(($0.fraction * 100).rounded()) },
            "memory percentage")
        check(
            latest.last?.network != nil || latest.interfaces.filter(InterfaceScope.automatic.includes).isEmpty,
            "network baseline")
        emit(
            "hidden samples=\(latest.history.count) renders=\(surface.frameCount) cpu%=\(String(format:"%.3f",cpu))"
        )
        emit("native summary: \(lastDisplay?.summary ?? "")")
        check(button.image?.isTemplate == true, "status tint")
        let imageWidth = button.image?.size.width ?? 0
        let nativeWidth = button.bounds.width
        emit("menu bar: length=\(item?.length ?? 0) button=\(nativeWidth) image=\(imageWidth)")
        check(imageWidth == 116 && nativeWidth >= imageWidth && item?.length == 124, "native status width")
        if let data = button.image?.tiffRepresentation, let rep = NSBitmapImageRep(data: data) {
            write(rep.cgImage, "status.png")
        }
        // An external click can legitimately dismiss a transient popover while
        // waiting for two live samples. Isolate that wait from unrelated desktop events.
        popover.behavior = .applicationDefined
        button.performClick(nil)
        check(popover.isShown && surface.active && surface.window != nil, "native popover")
        let opened = surface.frameCount
        await sleep(2.3)
        check(surface.frameCount > opened, "live refresh")
        write(surface.image, "live.png")
        let panel = Surface()
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.show(scale: 1)
        panel.present(latest, seconds: 60, scope: interfaceLabel, paused: false, summary: "")
        check(panel.image?.width == Int(OM_WIDTH), "1x")
        write(panel.image, "live-1x.png")
        panel.show(scale: 2)
        panel.present(latest, seconds: 60, scope: interfaceLabel, paused: false, summary: "")
        check(panel.image?.width == Int(OM_WIDTH) * 2, "2x")
        write(panel.image, "live-2x.png")
        let dark = panel.image
        panel.appearance = NSAppearance(named: .aqua)
        panel.present(latest, seconds: 60, scope: interfaceLabel, paused: false, summary: "")
        write(panel.image, "light-2x.png")
        check(panel.image !== dark, "appearance switch")
        panel.hide()
        func click(_ x: CGFloat, _ y: CGFloat) {
            let location = surface.convert(NSPoint(x: x, y: y), to: nil)
            for kind: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(
                    with: kind, location: location, modifierFlags: [], timestamp: 0,
                    windowNumber: surface.window?.windowNumber ?? 0, context: nil, eventNumber: 1,
                    clickCount: 1, pressure: 1)
                {
                    if kind == .leftMouseDown {
                        surface.mouseDown(with: event)
                    } else {
                        surface.mouseUp(with: event)
                    }
                }
            }
        }
        // A five-second policy makes it clear whether the first results
        // depend on a periodic sample. Detail reads must not advance history.
        let oldInterval = policy.seconds
        policy.seconds = 5
        applyPolicy()
        let totals = latest.totals
        let networkHistory = latest.last?.time
        let networkStart = SystemSensors.time
        click(70, 65)
        check(surface.page == .network, "network details")
        await firstRead("Network ranking", since: networkStart) { surface.processTotal != -1 }
        check(latest.last?.time == networkHistory, "network detail advanced history")
        check(surface.processTotal != -1 && surface.image != nil, "network ranking delivered")
        if CommandLine.arguments.contains("--require-network") {
            check(surface.processTotal >= 0 && latest.totals != nil, "network statistics")
        }
        emit(
            "Network details: ranking available=\(surface.processTotal >= 0), totals available=\(latest.totals != nil)"
        )
        click(289, 24)
        check(seconds == 300 && surface.page == .network, "five minute network history")
        if let totals {
            check(
                (latest.totals?.down ?? 0) >= totals.down && (latest.totals?.up ?? 0) >= totals.up,
                "session totals")
        }
        policy.seconds = 2
        applyPolicy()
        await sleep(0.12)
        check(surface.processTotal != -1, "interval change preserved the network baseline")
        policy.seconds = oldInterval
        applyPolicy()
        await sleep(0.12)
        check(surface.processTotal != -1, "automatic interval preserved the network baseline")
        let expectedRanking = surface.processTotal
        click(144, 24)
        await sleep(0.15)
        let frozenTotals = latest.totals
        let frozenRanking = surface.processTotal
        await sleep(1.1)
        check(policy.paused && latest.totals == frozenTotals, "frozen session totals")
        check(
            frozenRanking == expectedRanking && frozenRanking == surface.processTotal
                && surface.page == .network,
            "frozen network ranking (before=\(expectedRanking), at pause=\(frozenRanking), after=\(surface.processTotal), page=\(surface.page), shown=\(popover.isShown))"
        )
        click(144, 24)
        await sleep(0.12)
        check(latest.totals == frozenTotals && latest.last?.network == nil, "rebaseline without reset")
        check(surface.processTotal == -1 || surface.processTotal == -2, "old network ranking cleared")
        if let name = latest.interfaces.first {
            let options = interfaces()
            options.performActionForItem(at: 2)
            await sleep(0.15)
            check(
                policy.scope == .named(name) && latest.generation == generation,
                "network detail interface selection")
            options.performActionForItem(at: 0)
            await sleep(0.15)
            check(
                policy.scope == .automatic && (latest.totals?.down ?? 0) >= (frozenTotals?.down ?? 0)
                    && (latest.totals?.up ?? 0) >= (frozenTotals?.up ?? 0),
                "network detail session preserved")
        }
        surface.cancelOperation(nil)
        check(surface.page == .overview && surface.processTotal == -1, "network cleanup")
        click(227, 24)
        click(90, 145)
        click(55, 24)
        await sleep(0.65)
        check(surface.page == .overview && surface.processTotal == -1, "ignore late network results")
        click(85, 300)
        check(surface.page == .memory, "memory details")
        await sleep(0.55)
        check(surface.processTotal >= 0 && surface.image != nil, "process ranking delivered")
        click(289, 24)
        check(seconds == 300, "five minute memory history")
        surface.cancelOperation(nil)
        check(
            surface.page == .overview && popover.isShown && surface.processTotal == -1,
            "memory back and cleanup")
        click(85, 300)
        click(55, 24)
        await sleep(0.1)
        check(surface.page == .overview && surface.processTotal == -1, "ignore late process results")
        click(227, 24)
        click(289, 24)
        check(seconds == 300, "five minute click")
        write(surface.image, "five.png")
        click(227, 24)
        check(seconds == 60, "one minute click")
        check(latest.clocks.isEmpty, "no clock sampling in overview")
        policy.seconds = 5
        applyPolicy()
        let cpuHistory = latest.last?.time
        let cpuStart = SystemSensors.time
        click(90, 450)
        check(surface.page == .cpu, "CPU details from history")
        if CommandLine.arguments.contains("--require-frequency") {
            await firstRead("CPU frequency", since: cpuStart) { latest.clocks.contains { $0.ghz != nil } }
        }
        await firstRead("CPU ranking", since: cpuStart) { surface.processTotal >= 0 }
        check(latest.last?.time == cpuHistory, "CPU detail advanced history")
        check(surface.image != nil, "CPU process ranking delivered")
        policy.seconds = oldInterval
        applyPolicy()
        let clocks = latest.clocks
        let valid = clocks.compactMap(\.ghz)
        emit(
            "CPU details: \(valid.count) clock readings, \(clocks.filter { $0.kind != .unknown }.count) typed cores"
        )
        if CommandLine.arguments.contains("--require-frequency") {
            check(
                valid.count == latest.last?.cpu?.cores.count && valid.contains { $0 > 0 }, "CPU clock readings")
            check(clocks.allSatisfy { $0.kind != .unknown }, "CPU core types")
        }
        let beforeHover = surface.image
        if let event = NSEvent.mouseEvent(
            with: .mouseMoved,
            location: surface.convert(NSPoint(x: 102, y: 242), to: nil), modifierFlags: [], timestamp: 0,
            windowNumber: surface.window?.windowNumber ?? 0, context: nil, eventNumber: 2, clickCount: 0,
            pressure: 0)
        {
            surface.mouseMoved(with: event)
            check(surface.image !== beforeHover, "CPU core hover")
        }
        click(289, 24)
        check(seconds == 300 && surface.page == .cpu, "CPU five minute history")
        click(144, 24)
        await sleep(0.15)
        let pausedClocks = latest.clocks
        await sleep(1.1)
        check(policy.paused && latest.clocks == pausedClocks, "frozen CPU frequencies")
        click(144, 24)
        await sleep(0.18)
        check(latest.clocks.allSatisfy { $0.ghz == nil }, "frequency re-baseline")
        surface.cancelOperation(nil)
        await sleep(0.16)
        check(
            surface.page == .overview && surface.processTotal == -1 && latest.clocks.isEmpty,
            "CPU detail cleanup")
        click(227, 24)
        click(144, 24)
        check(policy.paused, "pause")
        let frozen = latest.last
        await sleep(1.2)
        check(latest.last == frozen, "pause suppressed delivery")
        if let name = latest.interfaces.first {
            let history = latest.history
            let options = interfaces()
            options.performActionForItem(at: 2)
            await sleep(0.2)
            check(latest.generation == generation && policy.scope == .named(name), "paused interface change")
            check(latest.history.map(\.cpu) == history.map(\.cpu), "frozen CPU history")
            check(latest.history.map(\.memory) == history.map(\.memory), "frozen memory history")
            check(latest.last?.time == frozen?.time, "no sample while paused")
            check(latest.history.allSatisfy { $0.network == nil }, "old network history removed")
            options.performActionForItem(at: 0)
            emit("paused interface change: preserved \(history.count) CPU samples")
        }
        sleeping()
        waking()
        popover.behavior = .transient
        check(policy.paused && !surface.active, "pause survived wake")
        togglePause()
        await sleep(0.22)
        check(latest.last?.cpu == nil && latest.last?.network == nil, "resume must re-baseline")
        let frames = surface.frameCount
        await sleep(3.25)
        check(latest.last?.cpu != nil && surface.frameCount == frames, "hidden resume")
        let before = SystemSensors.time
        for _ in 0..<100 {
            showPopover(button)
            check(popover.isShown && surface.active, "opening")
            popover.close()
            check(!popover.isShown && !surface.active, "closing")
        }
        let dt = SystemSensors.time - before
        if let modes = menu().item(at: 1)?.submenu {
            modes.performActionForItem(at: 0)
            modes.performActionForItem(at: 2)
            check(mode == .memory && item?.length == 34, "memory-only status")
            check(menu().item(at: 1)?.submenu?.item(at: 1)?.isEnabled == false, "last visible metric")
            for style in [MemoryStyle.meter, .ring, .percent] {
                let index = modes.indexOfItem(withTitle: style.label)
                check(index >= 0, "memory menu item")
                modes.performActionForItem(at: index)
                check(memoryStyle == style && item?.length == style.width + 8, "memory style")
            }
            modes.performActionForItem(at: 0)
            modes.performActionForItem(at: 1)
            check(mode == .network, "network-only status")
            modes.performActionForItem(at: 2)
            modes.performActionForItem(at: 0)
            check(mode == .cpu, "CPU-only status")
            modes.performActionForItem(at: 0)
            modes.performActionForItem(at: 1)
            check(mode == .all, "combined status")
            for style in [CPUStyle.meter, .history, .cores, .percent] {
                let index = modes.indexOfItem(withTitle: style.label)
                check(index >= 0, "CPU menu item")
                modes.performActionForItem(at: index)
                check(cpuStyle == style && item?.length == lastDisplay?.itemLength, "CPU menu style")
                if style == .meter || style == .percent {
                    check(item?.length == 124 && button.image?.size.width == 116, "unframed CPU width")
                }
                if style == .history {
                    check(item?.length == 139 && lastDisplay?.history.isEmpty == false, "history line")
                    write(
                        (button.image?.representations.first as? NSBitmapImageRep)?.cgImage,
                        "status-history.png")
                }
                if style == .cores {
                    let count = SystemSensors.cpu()?.count ?? 0
                    let loads = lastDisplay?.coreBars?.loads ?? []
                    check(count > 0 && loads.count == count, "Mach processor count")
                    check(
                        loads == latest.last?.cpu?.cores.map { $0.map { Int(($0 * 100).rounded()) } },
                        "per-core readings")
                    emit(
                        "core bars: \(loads.count) / \(count) logical processors, status width=\(item?.length ?? 0)"
                    )
                    write(
                        (button.image?.representations.first as? NSBitmapImageRep)?.cgImage, "status-cores.png")
                }
            }
        } else {
            check(false, "missing display menu")
        }
        if let name = latest.interfaces.first {
            let options = interfaces()
            options.performActionForItem(at: 2)
            check(policy.scope == .named(name), "manual network interface")
            options.performActionForItem(at: 0)
            check(policy.scope == .automatic, "automatic network interface")
        }
        if let rates = menu().item(at: 3)?.submenu {
            rates.performActionForItem(at: 2)
            check(policy.seconds == 1, "one-second refresh")
            rates.performActionForItem(at: 0)
            check(policy.seconds == 0, "automatic refresh")
        } else {
            check(false, "missing interval menu")
        }
        emit(
            "PASS 100 popover cycles in \(String(format:"%.2f",dt))s, live refresh, network, CPU and memory details, 3 memory styles, 4 CPU styles, light/dark, 1x/2x, 1min/5min, pause, simulated sleep/wake, hidden rendering"
        )
        NSApp.terminate(nil)
    }
}

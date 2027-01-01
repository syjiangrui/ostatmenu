import AppKit
import MacSensors
import PanelBridge

// Release-only measurements are comparable when run on the same desktop.
// Never print a process name, PID, ranking or network endpoint.
extension Controller {
    func profile(_ button: NSStatusBarButton, check: (Bool, String) -> Void) async {
        func measure(_ label: String, seconds: Int) async {
            try? await Task.sleep(for: .seconds(2))
            surface.frameTimes = []
            let start = SystemSensors.time
            let cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
            try? await Task.sleep(for: .seconds(seconds))
            let spent = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - cpu
            let elapsed = SystemSensors.time - start
            let frames = surface.frameTimes?.sorted() ?? []
            surface.frameTimes = nil
            let p95 = frames.isEmpty ? 0 : frames[Int(ceil(Double(frames.count) * 0.95)) - 1]
            print(
                String(
                    format: "%@ %.2f s  cpu=%.3f%%  frames=%d  drawP95=%.3f ms",
                    label, elapsed, Double(spent) / 1e7 / elapsed, frames.count, p95))
            fflush(stdout)
        }

        button.action = nil
        await measure("hidden", seconds: 30)
        check(surface.frameCount == 0, "profile interrupted while hidden")
        popover.behavior = .applicationDefined
        showPopover(button)
        await measure("overview", seconds: 20)
        check(popover.isShown && surface.page == .overview, "overview profile interrupted")
        performPanelAction(Int32(OM_NETWORK))
        await measure("network", seconds: 20)
        check(
            popover.isShown && surface.page == .network && surface.processTotal >= 0,
            "network profile interrupted or ranking unavailable")
        performPanelAction(Int32(OM_BACK))
        // Send one event per point across the 60-column overview history.
        let before = surface.frameCount
        let start = SystemSensors.time
        for x in 24..<344 {
            let point = surface.convert(NSPoint(x: x, y: 145), to: nil)
            if let event = NSEvent.mouseEvent(
                with: .mouseMoved, location: point, modifierFlags: [],
                timestamp: 0, windowNumber: surface.window?.windowNumber ?? 0, context: nil,
                eventNumber: x, clickCount: 0, pressure: 0)
            {
                surface.mouseMoved(with: event)
            }
        }
        check(surface.frameCount - before == 60, "hover should render once per column")
        print(
            String(
                format: "hover  frames=%d  elapsed=%.2f ms",
                surface.frameCount - before, (SystemSensors.time - start) * 1000))
        fflush(stdout)
        popover.close()
        NSApp.terminate(nil)
    }
}

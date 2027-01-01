import AppKit
import MonitorCore
import XCTest

@testable import MacSensors
@testable import oStatMenu

final class NetworkDetailTests: XCTestCase {
    private func fixture() -> Snapshot {
        let levels: [UInt64] = [
            1, 2, 4, 15, 24, 31, 20, 16, 29, 56, 62, 51, 57, 39, 20, 16, 17, 12, 6, 4,
            18, 24, 38, 35, 46, 65, 51, 34, 18, 16, 12, 22, 16, 14, 6, 8, 12, 28, 25, 38,
            36, 59, 64, 62, 54, 43, 34, 15, 12, 17, 11, 9, 21, 34, 41, 64, 52, 55, 44, 48,
        ]
        var monitor = Monitor()
        var down: UInt64 = 0
        var up: UInt64 = 0
        for i in 0...levels.count {
            if i > 0 {
                down += levels[i - 1] * 250_000
                up += levels[(i + 13) % levels.count] * 150_000
            }
            monitor.record(
                time: Double(i), cpu: nil, network: ["en0": Traffic(index: 4, received: down, sent: up)],
                interval: 1)
        }
        return Snapshot(history: monitor.history, totals: Transfer(down: 8_642_000_000, up: 2_163_000_000))
    }

    @MainActor func testNetworkUpdatesShareOneFrameAndStopOnHide() async throws {
        _ = NSApplication.shared
        let panel = Surface()
        let window = NSWindow(
            contentRect: panel.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = panel
        defer { window.contentView = nil }
        panel.show(scale: window.backingScaleFactor)
        panel.setPage(.network)

        let before = panel.frameCount
        panel.present(fixture(), seconds: 60, scope: "自动汇总", paused: false, summary: "")
        XCTAssertEqual(panel.frameCount, before)
        panel.setProcesses(ProcessRanking(rows: [], readable: 0, total: 0))
        XCTAssertEqual(panel.frameCount, before + 1)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(panel.frameCount, before + 1)

        panel.setProcesses(.unavailable)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(panel.frameCount, before + 2)

        panel.setProcesses(ProcessRanking(rows: [], readable: 0, total: 0))
        panel.hide()
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(panel.frameCount, before + 2)
    }

    @MainActor func testNetworkDetailPreview() async throws {
        let panel = Surface()
        panel.show(scale: 2)
        panel.setPage(.network)
        let snapshot = fixture()
        panel.present(snapshot, seconds: 60, scope: "自动汇总", paused: false, summary: "")
        let loading = try XCTUnwrap(panel.image)
        panel.setProcesses(.unavailable)
        XCTAssertEqual(panel.processTotal, -2)
        XCTAssertFalse(panel.image === loading)
        panel.setProcesses(ProcessRanking(rows: [], readable: 0, total: 0))
        XCTAssertEqual(panel.processTotal, 0)
        // Synthetic rows only, even when live network monitoring is available.
        panel.setProcesses(
            ProcessRanking(
                rows: [
                    .init(pid: 319, name: "Safari", value: 7_100_000, upload: 168_000),
                    .init(pid: 5287, name: "云盘同步", value: 1_250_000, upload: 3_900_000),
                    .init(pid: 613, name: "Xcode", value: 2_400_000, upload: 92_000),
                    .init(pid: 703, name: "Music", value: 820_000, upload: 4600),
                    .init(pid: 32417, name: "Example Helper (Renderer)", value: 243_000, upload: 0),
                ], readable: 7, total: 7, appTraffic: true))
        for dark in [true, false] {
            panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            panel.present(snapshot, seconds: 60, scope: "自动汇总", paused: false, summary: "")
            let image = try XCTUnwrap(panel.image)
            XCTAssertEqual(image.width, 736)
            XCTAssertEqual(image.height, 1160)
            if let path = ProcessInfo.processInfo.environment["OSTATMENU_PREVIEW_DIR"] {
                let png = try XCTUnwrap(
                    NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                try png.write(
                    to: URL(fileURLWithPath: path).appendingPathComponent(
                        dark ? "network-detail.png" : "network-detail-light.png"))
            }
        }
        panel.present(snapshot, seconds: 300, scope: "自动汇总", paused: true, summary: "")
        XCTAssertEqual(panel.processTotal, 7)
        panel.show(scale: 1)
        panel.present(Snapshot(), seconds: 300, scope: "en0 · 未连接", paused: true, summary: "")
        XCTAssertEqual(panel.processTotal, -1)
        XCTAssertEqual(panel.image?.width, 368)
        panel.hide()
        XCTAssertEqual(panel.page, .overview)
        XCTAssertEqual(panel.processTotal, -1)
    }
}

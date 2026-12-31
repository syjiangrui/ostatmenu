import AppKit
import MonitorCore
import XCTest

@testable import MacSensors
@testable import oStatMenu

final class CPUDetailTests: XCTestCase {
    private func fixture() -> Snapshot {
        let kinds: [CoreKind] =
            Array(repeating: .efficiency, count: 6)
            + Array(repeating: .superCore, count: 2) + Array(repeating: .performance, count: 4)
        let loads: [UInt32] = [62, 47, 54, 40, 35, 32, 85, 74, 20, 51, 27, 19]
        let levels: [UInt32] = [
            14, 24, 18, 27, 20, 18, 17, 17, 26, 42, 49, 63, 72, 76, 65, 55, 47, 34, 20, 15,
            11, 14, 18, 13, 10, 14, 12, 14, 23, 42, 61, 74, 72, 89, 85, 90, 85, 75, 52, 40,
            52, 30, 28, 31, 24, 20, 13, 17, 24, 20, 19, 23, 31, 28, 19, 22, 34, 38, 43,
        ]
        var monitor = Monitor()
        var user: UInt32 = 0
        var system: UInt32 = 0
        for second in 0...levels.count {
            if second > 0 {
                let level = levels[second - 1]
                user += level - level / 4
                system += level / 4
            }
            let ticks = Ticks(user: user, system: system, idle: UInt32(second) * 100 - user - system)
            monitor.record(
                time: Double(second), cpu: Array(repeating: ticks, count: kinds.count), network: nil,
                interval: 1)
        }
        let current = loads.map { value in
            Ticks(
                user: user + value - value / 4, system: system + value / 4, idle: 6000 - user - system - value)
        }
        monitor.record(time: 60, cpu: current, network: nil, interval: 1)
        let clocks = zip(kinds, loads).map { kind, load in
            CoreClock(
                kind: kind, ghz: kind == .efficiency ? 1.58 : (kind == .performance ? 3.24 : 4.18),
                activeTicks: UInt64(load))
        }
        return Snapshot(history: monitor.history, clocks: clocks)
    }

    @MainActor func testCPUDetailPreview() async throws {
        let panel = Surface()
        panel.show(scale: 2)
        panel.setPage(.cpu)
        panel.present(fixture(), seconds: 60, scope: "", paused: false, summary: "")
        let loading = try XCTUnwrap(panel.image)
        // Fixed examples only. Never export the logged-in user's process names.
        panel.setProcesses(
            ProcessRanking(
                rows: [
                    .init(pid: 613, name: "Xcode", value: 126.2),
                    .init(pid: 9712, name: "Safari", value: 83.7),
                    .init(pid: 317, name: "WindowServer", value: 32.4),
                    .init(pid: 1543, name: "预览", value: 18.9),
                    .init(pid: 932, name: "Terminal", value: 6.2),
                ], readable: 428, total: 706))
        for dark in [true, false] {
            panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            panel.present(fixture(), seconds: 60, scope: "", paused: false, summary: "")
            let image = try XCTUnwrap(panel.image)
            XCTAssertFalse(image === loading)
            XCTAssertEqual(image.width, 736)
            XCTAssertEqual(image.height, 1160)
            if let path = ProcessInfo.processInfo.environment["OSTATMENU_PREVIEW_DIR"] {
                let png = try XCTUnwrap(
                    NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                try png.write(
                    to: URL(fileURLWithPath: path).appendingPathComponent(
                        dark ? "cpu-detail.png" : "cpu-detail-light.png"))
            }
        }
        panel.hide()
        XCTAssertEqual(panel.page, .overview)
        XCTAssertEqual(panel.processTotal, -1)
    }
}

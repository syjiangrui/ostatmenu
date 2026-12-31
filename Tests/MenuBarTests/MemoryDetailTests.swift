import AppKit
import MonitorCore
import XCTest

@testable import MacSensors
@testable import oStatMenu

final class MemoryDetailTests: XCTestCase {
    // Exercise the Swift → CPUI bridge without putting the user's processes in the preview.
    @MainActor func testMemoryDetailPreview() async throws {
        let panel = Surface()
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.show(scale: 2)
        panel.setPage(.memory)
        let levels: [UInt32] = [
            76, 79, 77, 78, 75, 84, 86, 91, 92, 93, 92, 99, 100, 99, 101,
            100, 93, 91, 83, 85, 83, 85, 91, 91, 90, 94, 96, 89, 90, 91, 92,
        ]
        let history = levels.enumerated().map { index, level in
            Sample(
                time: Double(index * 2), cpu: nil, network: nil,
                memory: MemoryUsage(
                    total: 32 << 30, pageSize: 16384, anonymous: level << 13,
                    purgeable: 0, wired: 4 << 16, compressed: 3 << 16, swap: 768 << 20, pressure: .normal))
        }
        panel.present(Snapshot(history: history), seconds: 60, scope: "", paused: false, summary: "")
        let loading = try XCTUnwrap(panel.image)
        panel.setProcesses(
            ProcessRanking(
                rows: [
                    .init(pid: 613, name: "Xcode", value: Double(3200 << 20)),
                    .init(pid: 9712, name: "Safari", value: Double(2320 << 20)),
                    .init(pid: 317, name: "WindowServer", value: Double(1480 << 20)),
                    .init(pid: 1543, name: "预览", value: Double(823 << 20)),
                    .init(pid: 932, name: "Terminal", value: Double(486 << 20)),
                ], readable: 428, total: 706))
        let image = try XCTUnwrap(panel.image)
        XCTAssertFalse(loading === image)
        XCTAssertEqual(image.width, 736)
        XCTAssertEqual(image.height, 1160)
        if let path = ProcessInfo.processInfo.environment["OSTATMENU_PREVIEW_DIR"] {
            let png = try XCTUnwrap(
                NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: path).appendingPathComponent("memory-detail.png"))
        }
        panel.hide()
        XCTAssertEqual(panel.page, .overview)
        XCTAssertEqual(panel.processTotal, -1)
    }
}

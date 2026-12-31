import AppKit
import MonitorCore
import XCTest

@testable import oStatMenu

final class StatusTests: XCTestCase {
    func testCompactRate() {
        XCTAssertEqual(StatusDisplay.rate(nil), "—")
        XCTAssertEqual(StatusDisplay.rate(-1), "—")
        XCTAssertEqual(StatusDisplay.rate(0), "0.0 KB/s")
        XCTAssertEqual(StatusDisplay.rate(999), "999 B/s")
        XCTAssertEqual(StatusDisplay.rate(999.5), "1.0 KB/s")
        XCTAssertEqual(StatusDisplay.rate(13_000), "13 KB/s")
        XCTAssertEqual(StatusDisplay.rate(1_600_000), "1.6 MB/s")
        XCTAssertEqual(StatusDisplay.rate(999_999_999), "1.0 GB/s")
    }

    private func memory(_ gb: UInt32 = 13) -> MemoryUsage? {
        MemoryUsage(
            total: 32 << 30, pageSize: 16384, anonymous: gb << 16, purgeable: 0,
            wired: 0, compressed: 0, swap: nil, pressure: .normal)
    }

    private func fixture(
        up: UInt64 = 13_000, down: UInt64 = 1_600_000,
        memory: MemoryUsage? = nil, cores: [UInt32?] = [82, 62, 47, 51, 13, 8, 29, 93, 28, 17, 5, 9]
    ) -> Snapshot {
        let levels: [UInt32] = [0, 14, 47, 31, 20, 28, 68, 89, 42, 18, 9, 24]
        var busy: UInt32 = 0
        var monitor = Monitor()
        for i in 0...levels.count {
            let cpu: [Ticks]
            if i < levels.count {
                busy += levels[i]
                let cpuTick = Ticks(user: busy, system: 0, idle: UInt32(i + 1) * 100 - busy)
                cpu = Array(repeating: cpuTick, count: cores.count)
            } else {
                let idle = UInt32(i) * 100 - busy
                cpu = cores.map { v in
                    Ticks(user: busy + (v ?? 0), system: 0, idle: idle + (v.map { 100 - $0 } ?? 0))
                }
            }
            let net = Traffic(index: 1, received: UInt64(i) * down, sent: UInt64(i) * up)
            monitor.record(time: Double(i), cpu: cpu, network: ["en0": net], memory: memory, interval: 1)
        }
        return Snapshot(history: monitor.history)
    }

    func testOnlyVisibleReadingsInvalidateTheStatusImage() {
        let sample = fixture(cores: [25, 75])
        let fast = fixture(up: 99_000, cores: [25, 75])
        let busy = fixture(cores: [100, 100])
        for style in CPUStyle.allCases {
            func display(_ mode: DisplayMode, _ data: Snapshot, paused: Bool = false) -> StatusDisplay {
                StatusDisplay(mode: mode, style: style, snapshot: data, paused: paused)
            }
            for (mode, hidden, visible) in [(DisplayMode.cpu, fast, busy), (.network, busy, fast)] {
                let original = display(mode, sample)
                let changed = display(mode, hidden)
                XCTAssertTrue(original.drawsSameImage(as: changed), style.label)
                XCTAssertNotEqual(original.summary, changed.summary)
                XCTAssertFalse(original.drawsSameImage(as: display(mode, visible)))
                XCTAssertFalse(original.drawsSameImage(as: display(mode, sample, paused: true)))
            }
            let both = display([.network, .cpu], sample)
            XCTAssertFalse(both.drawsSameImage(as: display([.network, .cpu], busy)))
            XCTAssertFalse(both.drawsSameImage(as: display([.network, .cpu], fast)))
            XCTAssertTrue(
                display([.network, .cpu], sample, paused: true).drawsSameImage(
                    as: display([.network, .cpu], busy, paused: true)))
        }
    }

    @MainActor func testMemoryModesAndLegacyPreferences() async throws {
        XCTAssertEqual(DisplayMode.restored(0), .all)
        XCTAssertEqual(DisplayMode.restored(1), .network)
        XCTAssertEqual(DisplayMode.restored(2), .cpu)
        XCTAssertEqual(DisplayMode.restored(5), [.memory, .network])
        for style in MemoryStyle.allCases {
            func display(_ memory: MemoryUsage?, _ mode: DisplayMode = .memory) -> StatusDisplay {
                StatusDisplay(
                    mode: mode, style: .percent, snapshot: fixture(memory: memory),
                    paused: false, memoryStyle: style)
            }
            let half = display(memory(16))
            XCTAssertEqual(half.memoryLevel, 50)
            XCTAssertEqual(half.itemLength, style == .ring ? 28 : 34)
            XCTAssertFalse(half.drawsSameImage(as: display(memory(0))))
            XCTAssertTrue(display(memory(), .cpu).drawsSameImage(as: display(nil, .cpu)))
            for (reading, level) in [(memory(0), 0), (nil, -1), (memory(32), 100)] {
                let value = display(reading)
                XCTAssertEqual(value.memoryLevel, level)
                XCTAssertEqual(value.itemLength, half.itemLength)
                let rep = try XCTUnwrap(value.image().representations.first as? NSBitmapImageRep)
                if style == .ring {
                    XCTAssertEqual(rep.colorAt(x: 20, y: 22)?.alphaComponent, level == -1 ? 1 : 0)
                    XCTAssertEqual(
                        try XCTUnwrap(rep.colorAt(x: 20, y: 38)?.alphaComponent),
                        level == 100 ? 1 : 0.25, accuracy: 0.01)
                } else {
                    for (x, y) in [(0, 22), (51, 22), (26, 2), (26, 41)] {
                        XCTAssertEqual(rep.colorAt(x: x, y: y)?.alphaComponent, 0)
                    }
                }
            }
        }
    }

    @MainActor func testOnlyChartsUseFrames() async throws {
        XCTAssertEqual(CPUStyle(rawValue: 2), .history)
        XCTAssertEqual(CPUStyle(rawValue: 3), .cores)
        let sample = fixture()
        for style in CPUStyle.allCases {
            let display = StatusDisplay(mode: .cpu, style: style, snapshot: sample, paused: false)
            let rep = try XCTUnwrap(display.image().representations.first as? NSBitmapImageRep)
            let framed = style == .history || style == .cores
            let middle = rep.pixelsWide / 2
            for (x, y) in [(0, 22), (rep.pixelsWide - 1, 22), (middle, 2), (middle, 41)] {
                let opacity = try XCTUnwrap(rep.colorAt(x: x, y: y)?.alphaComponent)
                XCTAssertEqual(opacity, framed ? 0.58 : 0, accuracy: 0.01, style.label)
            }
            XCTAssertEqual(display.width, framed ? 41 : 26)
        }
    }

    @MainActor func testHistoryLineUsesNewestTwelveAndBreaksAtMissingSamples() async throws {
        let half = try XCTUnwrap(fixture(cores: [50]).last?.cpu)
        let samples = (0..<14).map { i in
            Sample(time: Double(i), cpu: (7...8).contains(i) ? nil : half, network: nil)
        }
        let display = StatusDisplay(
            mode: .cpu, style: .history, snapshot: Snapshot(history: samples),
            paused: false)
        XCTAssertEqual(display.history.count, 12)
        let rep = try XCTUnwrap(display.image().representations.first as? NSBitmapImageRep)
        // A flat 50% trace crosses the center, with transparent space above and below it.
        for x in [15, 64] {
            XCTAssertGreaterThan(try XCTUnwrap(rep.colorAt(x: x, y: 22)?.alphaComponent), 0.95)
            XCTAssertEqual(rep.colorAt(x: x, y: 12)?.alphaComponent, 0)
            XCTAssertEqual(rep.colorAt(x: x, y: 32)?.alphaComponent, 0)
        }
        XCTAssertEqual(rep.colorAt(x: 41, y: 22)?.alphaComponent, 0)
        let single = StatusDisplay(
            mode: .cpu, style: .history,
            snapshot: Snapshot(history: Array(samples.suffix(1))), paused: false)
        let dot = try XCTUnwrap(single.image().representations.first as? NSBitmapImageRep)
        XCTAssertGreaterThan(try XCTUnwrap(dot.colorAt(x: 75, y: 22)?.alphaComponent), 0.95)
        XCTAssertEqual(dot.colorAt(x: 7, y: 22)?.alphaComponent, 0)
    }

    @MainActor func testEveryCoreHasOneBarInSystemOrder() async throws {
        let levels: [UInt32?] = [100, 0, 50, nil, 25, 75]
        for count in [1, 2, 3, 4, 5, 6, 8, 10, 12, 14, 16, 20, 24, 32, 48, 64, 128] {
            let loads = (0..<count).map { levels[$0 % levels.count] }
            let display = StatusDisplay(
                mode: .cpu, style: .cores, snapshot: fixture(cores: loads), paused: false)
            XCTAssertEqual(display.coreBars?.loads, loads.map { $0.map(Int.init) })
            let rep = try XCTUnwrap(display.image().representations.first as? NSBitmapImageRep)
            // At 2x, leave four clear pixels between the stroke and each outer bar edge.
            let w = rep.pixelsWide
            let h = rep.pixelsHigh
            for i in 0...4 {
                let expected = i == 4
                for (x, y) in [(2 + i, 22), (w - 3 - i, 22), (6, 4 + i), (6, h - 5 - i)] {
                    XCTAssertEqual((rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0, expected)
                }
            }
            // Skip the frame and count runs of ink inside it, measuring each fill in pixels.
            var heights = [Int]()
            var inBar = false
            for x in 4..<(rep.pixelsWide - 4) {
                let ink = (rep.colorAt(x: x, y: 22)?.alphaComponent ?? 0) > 0
                if ink && !inBar {
                    let h = (0..<rep.pixelsHigh).filter { y in
                        (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.95
                    }.count
                    heights.append(h)
                }
                inBar = ink
            }
            XCTAssertEqual(heights, loads.map { Int($0 ?? 0) * 28 / 100 }, "logical cores = \(count)")
        }
    }

    func testCoreChangesInvalidateTemplateAndMissingSamplesKeepSlots() throws {
        func display(_ cores: [UInt32?]) -> StatusDisplay {
            StatusDisplay(
                mode: [.network, .cpu], style: .cores, snapshot: fixture(cores: cores), paused: false)
        }
        let a = display([0, 100, 25, 75])
        let b = display([100, 0, 75, 25])
        XCTAssertEqual(a.level, b.level)
        XCTAssertFalse(a.drawsSameImage(as: b))
        let current = display(Array(repeating: 50, count: 24))
        let pending = StatusDisplay(
            mode: [.network, .cpu], style: .cores, snapshot: Snapshot(), paused: false,
            fallbackCoreCount: current.coreBars?.loads.count)
        XCTAssertEqual(pending.itemLength, current.itemLength)
        XCTAssertEqual(pending.coreBars?.loads, Array(repeating: nil, count: 24))
        XCTAssertNil(StatusDisplay(mode: .network, style: .cores, snapshot: fixture(), paused: false).coreBars)
    }

    @MainActor func testStatusSizesAndBaselines() async throws {
        let cases = [
            Snapshot(), fixture(), fixture(up: 0, down: 0, cores: Array(repeating: 0, count: 12)),
            fixture(up: 999_000_000, down: 999_000_000, cores: Array(repeating: 100, count: 12)),
        ]
        for mode in (1...7).map(DisplayMode.init(rawValue:)) {
            for style in CPUStyle.allCases {
                var widths = Set<CGFloat>()
                for data in cases {
                    for paused in [true, false] {
                        let display = StatusDisplay(
                            mode: mode, style: style, snapshot: data, paused: paused, fallbackCoreCount: 12)
                        let image = display.image()
                        widths.insert(display.itemLength)
                        XCTAssertTrue(image.isTemplate)
                        XCTAssertEqual(image.size.width + 8, display.itemLength)
                        let rep = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
                        XCTAssertEqual(rep.pixelsHigh, 44)
                        XCTAssertEqual(rep.pixelsWide, Int(display.width) * 2)
                        if !paused && mode != .cpu {
                            // Top and bottom envelope must stay transparent at the 22pt menu bar edge.
                            for x in 0..<rep.pixelsWide {
                                XCTAssertEqual(rep.colorAt(x: x, y: 0)?.alphaComponent, 0)
                                XCTAssertEqual(rep.colorAt(x: x, y: 43)?.alphaComponent, 0)
                            }
                        }
                    }
                }
                XCTAssertEqual(widths.count, 1)
                if mode == [.network, .cpu] && (style == .percent || style == .meter) {
                    XCTAssertEqual(widths, [93])
                }
            }
        }
    }

    // Paint exactly the template masks used by AppKit onto two representative menu backgrounds.
    @MainActor func testMenuBarPreview() async throws {
        let sample = fixture(memory: memory())
        let rep = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 1176, pixelsHigh: 152,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
        let g = context.cgContext
        g.scaleBy(x: 2, y: 2)
        for (style, mem, left, cellWidth) in [
            (CPUStyle.percent, MemoryStyle.percent, CGFloat(0), CGFloat(138)),
            (.meter, .meter, 142, 138), (.history, .ring, 284, 147), (.cores, .percent, 435, 153),
        ] {
            let display = StatusDisplay(
                mode: .all, style: style, snapshot: sample, paused: false, memoryStyle: mem)
            XCTAssertEqual(display.width, cellWidth - 22)
            XCTAssertEqual(
                display.summary,
                "上传 13 KB/s　下载 1.6 MB/s　CPU 37%" + (style == .cores ? " · 12 核" : "") + "　内存 41%")
            let raster = try XCTUnwrap(display.image().representations.first as? NSBitmapImageRep)
            let mask = try XCTUnwrap(raster.cgImage)
            for dark in [false, true] {
                let cell = CGRect(x: left, y: dark ? 40 : 0, width: cellWidth, height: 36)
                g.setFillColor(gray: dark ? 0.13 : 0.86, alpha: 1)
                g.addPath(CGPath(roundedRect: cell, cornerWidth: 6, cornerHeight: 6, transform: nil))
                g.fillPath()
                let target = CGRect(
                    x: cell.midX - display.width / 2, y: cell.minY + 7, width: display.width, height: 22)
                g.saveGState()
                g.clip(to: target, mask: mask)
                g.setFillColor(gray: dark ? 1 : 0, alpha: 1)
                g.fill(target)
                g.restoreGState()
            }
        }
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        if let path = ProcessInfo.processInfo.environment["OSTATMENU_PREVIEW_DIR"] {
            try png.write(to: URL(fileURLWithPath: path).appendingPathComponent("menu-styles.png"))
        }
    }
}

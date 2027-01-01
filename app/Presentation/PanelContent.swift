import CoreGraphics
import Foundation
import MacSensors
import MonitorCore
import PanelBridge

// The arrays belong to Swift. Pointers to them exist only inside om_render.
// Copy the borrowed pixels once, before another frame can mutate the target.
struct PanelContent {
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
    private var points = [OMPoint]()
    private var cores = [OMCore]()
    private var memory = OMMemory()
    private var totals: Transfer?
    private var processes = [OMProcess]()
    private(set) var processTotal: Int32 = -1
    private var readable: UInt32 = 0
    private var appTraffic = false
    private(set) var scope = ""
    private var duration = 60
    private(set) var paused = false

    mutating func setProcesses(_ result: ProcessRanking?) {
        guard let result else {
            processes.removeAll(keepingCapacity: true)
            processTotal = -1
            readable = 0
            appTraffic = false
            return
        }
        readable = UInt32(result.readable)
        appTraffic = result.appTraffic
        processTotal = Int32(result.total)
        processes = result.rows.map { process in
            var row = OMProcess()
            row.value = process.value
            row.upload = process.upload
            row.pid = process.pid
            withUnsafeMutableBytes(of: &row.name) { bytes in
                bytes.copyBytes(from: process.name.utf8.prefix(bytes.count - 1))
            }
            return row
        }
    }

    mutating func update(_ data: Snapshot, seconds: Int, scope: String, paused: Bool) {
        self.totals = data.totals
        self.scope = scope
        self.duration = seconds
        self.paused = paused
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
    }

    func render(
        on panel: OpaquePointer, scale: Int, page: UInt32, pointer: CGPoint,
        light: Bool, previous: CGImage?
    ) -> CGImage? {
        var frame = OMFrame()
        let status = points.withUnsafeBufferPointer { history in
            cores.withUnsafeBufferPointer { values in
                processes.withUnsafeBufferPointer { rows in
                    scope.withCString { name in
                        var input = OMInput(
                            points: history.baseAddress, cores: values.baseAddress, interface_name: name,
                            processes: rows.baseAddress, memory: memory,
                            total_down: totals?.down ?? 0, total_up: totals?.up ?? 0,
                            has_totals: totals == nil ? 0 : 1, process_count: UInt32(rows.count),
                            readable: readable, process_total: processTotal, app_traffic: appTraffic ? 1 : 0,
                            count: UInt32(history.count), core_count: UInt32(values.count),
                            interface_bytes: UInt32(scope.utf8.count),
                            window_seconds: UInt32(duration), paused: paused ? 1 : 0,
                            page: page,
                            light: light ? 1 : 0,
                            hover_x: Float(pointer.x), hover_y: Float(pointer.y))
                        return om_render(panel, &input, &frame)
                    }
                }
            }
        }
        guard status == 0, let pixels = frame.pixels, Int(frame.width) == Int(OM_WIDTH) * scale,
            Int(frame.height) == Int(OM_HEIGHT) * scale
        else { return nil }
        if frame.changed == 0, let previous { return previous }
        let w = Int(frame.width)
        let h = Int(frame.height)
        let bytes = UnsafeRawPointer(pixels).assumingMemoryBound(to: UInt8.self)
        let format = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let space = Self.colorSpace,
            let data = CFDataCreate(nil, bytes, w * h * 4),
            let provider = CGDataProvider(data: data)
        else { return nil }
        return CGImage(
            width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: format), provider: provider, decode: nil,
            shouldInterpolate: false, intent: .defaultIntent)
    }
}

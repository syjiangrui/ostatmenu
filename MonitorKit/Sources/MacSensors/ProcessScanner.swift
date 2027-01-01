import Darwin
import Foundation

public struct ProcessRanking: Sendable {
    public struct Row: Sendable {
        public let pid: pid_t
        public let name: String
        public let value: Double  // Memory bytes, % of one logical CPU, or download B/s.
        public var upload: Double = 0  // B/s on the network page.
    }
    public let rows: [Row]
    public let readable, total: Int
    public var appTraffic = false

    static let unavailable = ProcessRanking(rows: [], readable: 0, total: -2)
}

// Only alive while a detail page is visible. The first CPU scan seeds the
// counters; no CPU from a different lifetime of the same PID is attributed.
public actor ProcessScanner {
    struct Counter {
        let start, cpu: UInt64

        func percentage(since old: Counter, elapsed: UInt64) -> Double? {
            guard old.start == start, cpu >= old.cpu, elapsed > 0 else { return nil }
            return 100 * Double(cpu - old.cpu) / Double(elapsed)
        }
    }

    private let cpu: Bool
    private var previous = [pid_t: Counter]()
    private var last: UInt64?

    public init(cpu: Bool) { self.cpu = cpu }

    public func read() -> ProcessRanking? {
        let capacity = max(0, Int(proc_listallpids(nil, 0))) + 128
        var pids = [pid_t](repeating: 0, count: capacity)
        let count = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        // ri_user_time, ri_system_time and mach_absolute_time share the same time base.
        let now = mach_absolute_time()
        let elapsed = now - (last ?? now)
        var current = [pid_t: Counter]()
        var values = [(pid: pid_t, value: Double)]()
        var readable = 0
        for pid in pids.prefix(max(0, Int(count))) {
            var info = rusage_info_v2()
            let status = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
                }
            }
            guard status == 0 else { continue }
            readable += 1
            if cpu {
                let counter = Counter(
                    start: info.ri_proc_start_abstime, cpu: info.ri_user_time + info.ri_system_time)
                current[pid] = counter
                if let old = previous[pid], let value = counter.percentage(since: old, elapsed: elapsed) {
                    values.append((pid, value))
                }
            } else {
                values.append((pid, Double(info.ri_phys_footprint)))
            }
        }
        if cpu {
            previous = current
            last = now
            if elapsed == 0 { return nil }
        }
        values.sort { $0.value > $1.value }
        let rows = values.prefix(5).map { process in
            var name = [CChar](repeating: 0, count: 128)
            let length = proc_name(process.pid, &name, UInt32(name.count))
            let title = length > 0 ? String(cString: name) : "PID \(process.pid)"
            return ProcessRanking.Row(pid: process.pid, name: title, value: process.value)
        }
        return ProcessRanking(rows: rows, readable: readable, total: max(Int(count), 0))
    }
}

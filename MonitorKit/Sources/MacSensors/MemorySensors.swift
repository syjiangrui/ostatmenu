import Darwin
import Foundation
import MonitorCore

public struct MemoryProcesses: Sendable {
    public struct Row: Sendable {
        public let pid: pid_t
        public let name: String
        public let bytes: UInt64
    }
    public let rows: [Row]
    public let readable, total: Int
}

extension SystemSensors {
    public static func memory() -> MemoryUsage? {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / MemoryLayout<integer_t>.stride)
        let status = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return nil }

        var level: UInt32 = 0
        var length = MemoryLayout.size(ofValue: level)
        let pressure = sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &length, nil, 0)
        var swap = xsw_usage()
        length = MemoryLayout.size(ofValue: swap)
        let swapStatus = sysctlbyname("vm.swapusage", &swap, &length, nil, 0)
        return MemoryUsage(
            total: ProcessInfo.processInfo.physicalMemory, pageSize: UInt64(getpagesize()),
            anonymous: vm.internal_page_count, purgeable: vm.purgeable_count, wired: vm.wire_count,
            compressed: vm.compressor_page_count, swap: swapStatus == 0 ? swap.xsu_used : nil,
            pressure: pressure == 0 ? MemoryPressure(rawValue: level) ?? .unknown : .unknown)
    }

    // Only called from the memory detail view's background task.
    public static func memoryProcesses() -> MemoryProcesses {
        let capacity = max(0, Int(proc_listallpids(nil, 0))) + 128
        var pids = [pid_t](repeating: 0, count: capacity)
        let count = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        var footprints = [(pid: pid_t, bytes: UInt64)]()
        for pid in pids.prefix(max(0, Int(count))) {
            var info = rusage_info_v2()
            let status = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
                }
            }
            if status == 0 { footprints.append((pid, info.ri_phys_footprint)) }
        }
        footprints.sort { $0.bytes > $1.bytes }
        let rows = footprints.prefix(5).map { process in
            var name = [CChar](repeating: 0, count: 128)
            let length = proc_name(process.pid, &name, UInt32(name.count))
            let title = length > 0 ? String(cString: name) : "PID \(process.pid)"
            return MemoryProcesses.Row(pid: process.pid, name: title, bytes: process.bytes)
        }
        return MemoryProcesses(rows: rows, readable: footprints.count, total: max(Int(count), 0))
    }
}

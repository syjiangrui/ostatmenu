import Darwin
import Foundation
import MonitorCore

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
}

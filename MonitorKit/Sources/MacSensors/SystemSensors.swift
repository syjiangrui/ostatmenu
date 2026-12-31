import Darwin
import Foundation
import MonitorCore
import SystemConfiguration

public enum SystemSensors {
    public static var time: Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 }

    public static func cpu() -> [Ticks]? {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var n: mach_msg_type_number_t = 0
        var processors: natural_t = 0
        var memory: processor_info_array_t?
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &processors, &memory, &n) == KERN_SUCCESS,
            let memory
        else { return nil }
        defer {
            vm_deallocate(
                mach_task_self_, vm_address_t(UInt(bitPattern: memory)),
                vm_size_t(n) * vm_size_t(MemoryLayout<integer_t>.stride))
        }
        let stride = Int(CPU_STATE_MAX)
        guard processors > 0, Int(n) == Int(processors) * stride else { return nil }
        return (0..<Int(processors)).map { i in
            let base = i * stride
            func ticks(_ state: Int32) -> UInt32 { UInt32(bitPattern: memory[base + Int(state)]) }
            return Ticks(
                user: ticks(CPU_STATE_USER), system: ticks(CPU_STATE_SYSTEM),
                idle: ticks(CPU_STATE_IDLE), nice: ticks(CPU_STATE_NICE))
        }
    }

    // One routing table snapshot includes both 64-bit counters and the matching link-layer names.
    public static func network() -> [String: Traffic]? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        for _ in 0..<2 {
            var size = 0
            guard sysctl(&mib, 6, nil, &size, nil, 0) == 0, size > 0, size < 16_777_216 else { return nil }
            size += 4096
            var bytes = [UInt8](repeating: 0, count: size)
            let result = bytes.withUnsafeMutableBytes { sysctl(&mib, 6, $0.baseAddress, &size, nil, 0) }
            if result != 0 && errno == ENOMEM { continue }
            guard result == 0, size <= bytes.count else { return nil }
            return bytes.withUnsafeBytes { parseInterfaces(UnsafeRawBufferPointer(rebasing: $0[..<size])) }
        }
        return nil
    }

    static func parseInterfaces(_ bytes: UnsafeRawBufferPointer) -> [String: Traffic]? {
        var values = [String: Traffic]()
        var offset = 0
        let header = MemoryLayout<if_msghdr2>.size
        while offset < bytes.count {
            guard bytes.count - offset >= 4 else { return nil }
            let length = Int(bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
            guard length >= 4, length <= bytes.count - offset else { return nil }
            defer { offset += length }
            guard bytes[offset + 3] == RTM_IFINFO2 else { continue }
            guard length >= header else { return nil }
            let row = bytes.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
            guard row.ifm_flags & (IFF_UP | IFF_RUNNING) == IFF_UP | IFF_RUNNING,
                row.ifm_flags & IFF_LOOPBACK == 0
            else { continue }
            let index = UInt32(row.ifm_index)
            let name: String
            let link = offset + header
            // sockaddr_dl begins with len, family, index (2), type, nlen, alen, slen.
            if length >= header + 8, bytes[link + 1] == AF_LINK, bytes[link + 5] > 0,
                Int(bytes[link + 5]) <= length - header - 8
            {
                name = String(decoding: bytes[(link + 8)..<(link + 8 + Int(bytes[link + 5]))], as: UTF8.self)
            } else {
                var chars = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                guard if_indextoname(index, &chars) != nil else { continue }
                name = String(cString: chars)
            }
            if InterfaceScope.automatic.includes(name) || name.hasPrefix("utun") || name.hasPrefix("ppp") {
                values[name] = Traffic(
                    index: index, received: row.ifm_data.ifi_ibytes, sent: row.ifm_data.ifi_obytes)
            }
        }
        return values
    }

    public static func wifiInterfaces() -> Set<String> {
        let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        return Set(
            interfaces.compactMap {
                guard SCNetworkInterfaceGetInterfaceType($0) == kSCNetworkInterfaceTypeIEEE80211 else {
                    return nil
                }
                return SCNetworkInterfaceGetBSDName($0) as String?
            })
    }
}

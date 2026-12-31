import Foundation
import IOKit
import MonitorCore

struct CPUTopology {
    struct Core {
        let kind: CoreKind
        let channel: String?
    }

    let cores: [Core]
    let tables: [Int: [Double]]
    static let host = CPUTopology(cores: readCores(), tables: frequencyTables())

    // Device-tree P means Super on chips with M cores. Confirm every group
    // against the performance levels before attaching a label to a Mach slot.
    static func kinds(_ codes: [String], levels: [String: Int]) -> [CoreKind] {
        let high = levels["Super"] != nil
        let names = ["E": "Efficiency", "M": "Performance", "P": high ? "Super" : "Performance"]
        let labels = codes.map { names[$0] ?? "" }
        guard Dictionary(grouping: labels, by: { $0 }).mapValues(\.count) == levels else {
            return Array(repeating: .unknown, count: codes.count)
        }
        return labels.map {
            switch $0 {
            case "Efficiency": return .efficiency
            case "Performance": return .performance
            case "Super": return .superCore
            default: return .unknown
            }
        }
    }

    private static func levels() -> [String: Int] {
        func number(_ key: String) -> Int {
            var n: Int32 = 0
            var length = MemoryLayout.size(ofValue: n)
            return sysctlbyname(key, &n, &length, nil, 0) == 0 ? Int(n) : 0
        }
        var levels = [String: Int]()
        for i in 0..<number("hw.nperflevels") {
            let key = "hw.perflevel\(i)"
            var name = [CChar](repeating: 0, count: 64)
            var length = name.count
            if sysctlbyname(key + ".name", &name, &length, nil, 0) == 0 {
                levels[String(cString: name)] = number(key + ".logicalcpu")
            }
        }
        return levels
    }

    private static func slots() -> [Int] {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var count: natural_t = 0
        var size: mach_msg_type_number_t = 0
        var buf: processor_info_array_t?
        guard host_processor_info(host, PROCESSOR_BASIC_INFO, &count, &buf, &size) == KERN_SUCCESS, let buf
        else { return [] }
        defer {
            vm_deallocate(
                mach_task_self_, vm_address_t(UInt(bitPattern: buf)),
                vm_size_t(size) * vm_size_t(MemoryLayout<integer_t>.stride))
        }
        return buf.withMemoryRebound(to: processor_basic_info_data_t.self, capacity: Int(count)) { records in
            (0..<Int(count)).map { Int(records[$0].slot_num) }
        }
    }

    private static func readCores() -> [Core] {
        let root = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        guard root != 0 else { return [] }
        defer { IOObjectRelease(root) }
        var iter: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(root, kIODeviceTreePlane, &iter) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iter) }
        var types = [Int: String]()
        var channels = [Int: String]()
        while true {
            let cpu = IOIteratorNext(iter)
            if cpu == 0 { break }
            defer { IOObjectRelease(cpu) }
            func property(_ key: String) -> AnyObject? {
                IORegistryEntryCreateCFProperty(cpu, key as CFString, nil, 0)?.takeRetainedValue()
            }
            guard let id = property("logical-cpu-id") as? Int,
                let type = property("cluster-type") as? Data, let code = type.first
            else { continue }
            let prefix = String(Unicode.Scalar(code))
            types[id] = prefix
            // The low byte of reg identifies a CPU within its hardware cluster.
            if let reg = property("reg") as? Data, let index = reg.first {
                channels[id] = "\(prefix)CPU\(index)"
            }
        }
        let order = slots()
        let labels = kinds(order.map { types[$0] ?? "" }, levels: levels())
        return zip(order, labels).map { Core(kind: $1, channel: channels[$0]) }
    }

    // Each DVFS point stores one frequency and one voltage. Accept a table
    // only if it is the unique match for the number of active states.
    static func decodeTables(_ data: [Data]) -> [Int: [Double]] {
        let decoded = data.compactMap { bytes -> [Double]? in
            guard !bytes.isEmpty, bytes.count.isMultiple(of: 8) else { return nil }
            let raw = bytes.withUnsafeBytes { buf in
                stride(from: 0, to: bytes.count, by: 8).map {
                    buf.loadUnaligned(fromByteOffset: $0, as: UInt32.self)
                }
            }
            let divisor = raw[0] >= 100_000_000 ? 1e9 : 1e6  // Hz or kHz
            let values = raw.map { Double($0) / divisor }
            guard values[0] > 0, values.allSatisfy({ $0 < 10 }), values == values.sorted() else { return nil }
            return values
        }
        return Dictionary(grouping: decoded, by: \.count).compactMapValues { $0.count == 1 ? $0.first : nil }
    }

    private static func frequencyTables() -> [Int: [Double]] {
        for name in ["pmgr-child", "pmgr"] {
            let entry = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceNameMatching(name))
            if entry == 0 { continue }
            defer { IOObjectRelease(entry) }
            var properties: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(entry, &properties, nil, 0) == KERN_SUCCESS,
                let dict = properties?.takeRetainedValue() as? [String: Any]
            else { continue }
            let tables = decodeTables(
                dict.compactMap { k, v in
                    k.hasPrefix("voltage-states") && k.hasSuffix("-sram") ? v as? Data : nil
                })
            if !tables.isEmpty { return tables }
        }
        return [:]
    }
}

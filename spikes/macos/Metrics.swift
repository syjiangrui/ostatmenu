import Darwin
import Foundation
import IOKit

// One-shot, non-sandboxed probe. No PID, process name or path is printed.
struct CPU {
    let cores: Int
    let ticks: [UInt32]

    init() {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var count: mach_msg_type_number_t = 0
        var processors: natural_t = 0
        var info: processor_info_array_t?
        let code = host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &processors, &info, &count)
        guard code == KERN_SUCCESS, let info else { fatalError("host_processor_info failed") }
        defer {
            vm_deallocate(
                mach_task_self_, vm_address_t(UInt(bitPattern: info)),
                vm_size_t(count) * vm_size_t(MemoryLayout<integer_t>.stride))
        }
        cores = Int(processors)
        precondition(cores > 0 && Int(count) == cores * Int(CPU_STATE_MAX))
        ticks = UnsafeBufferPointer(start: info, count: Int(count)).map { UInt32(bitPattern: $0) }
    }

    func load(since old: CPU) -> (Double, Double)? {
        guard cores == old.cores else { return nil }
        var sums = [UInt64](repeating: 0, count: Int(CPU_STATE_MAX))
        for i in ticks.indices {
            guard ticks[i] >= old.ticks[i] else { return nil }
            sums[i % sums.count] += UInt64(ticks[i] - old.ticks[i])
        }
        let total = sums.reduce(0, +)
        guard total > 0 else { return nil }
        let factor = 100.0 / Double(total)
        return (
            Double(sums[Int(CPU_STATE_USER)] + sums[Int(CPU_STATE_NICE)]) * factor,
            Double(sums[Int(CPU_STATE_SYSTEM)]) * factor
        )
    }
}

func memory() -> (wired: Double, compressed: Double) {
    let host = mach_host_self()
    defer { mach_port_deallocate(mach_task_self_, host) }
    var vm = vm_statistics64()
    var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / MemoryLayout<integer_t>.stride)
    let status = withUnsafeMutablePointer(to: &vm) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            host_statistics64(host, HOST_VM_INFO64, $0, &count)
        }
    }
    precondition(status == KERN_SUCCESS)
    let unit = Double(getpagesize()) / 1_073_741_824
    return (Double(vm.wire_count) * unit, Double(vm.compressor_page_count) * unit)
}

func readRegistry(_ service: String, _ property: String) -> [UInt64: [String: Any]] {
    var iterator: io_iterator_t = 0
    guard
        IOServiceGetMatchingServices(
            kIOMainPortDefault, IOServiceMatching(service),
            &iterator) == KERN_SUCCESS
    else { return [:] }
    defer { IOObjectRelease(iterator) }
    var result = [UInt64: [String: Any]]()
    while case let item = IOIteratorNext(iterator), item != IO_OBJECT_NULL {
        defer { IOObjectRelease(item) }
        var id: UInt64 = 0
        if IORegistryEntryGetRegistryEntryID(item, &id) == KERN_SUCCESS,
            let info = IORegistryEntryCreateCFProperty(item, property as CFString, nil, 0)?
                .takeRetainedValue() as? [String: Any]
        {
            result[id] = info
        }
    }
    return result
}

struct Disk {
    let counters = readRegistry("IOBlockStorageDriver", "Statistics")
    let time = DispatchTime.now().uptimeNanoseconds

    func rates(since old: Disk) -> (Double, Double) {
        let missing = (-1.0, -1.0)
        guard !counters.isEmpty, counters.keys == old.counters.keys, time > old.time else { return missing }
        func rate(_ name: String) -> Double {
            var delta = 0.0
            for (id, info) in counters {
                guard let a = old.counters[id]?[name] as? UInt64,
                    let b = info[name] as? UInt64, b >= a
                else { return -1 }
                delta += Double(b - a)
            }
            return delta * 1_000 / Double(time - old.time)  // bytes/ns to decimal MB/s
        }
        return (rate("Bytes (Read)"), rate("Bytes (Write)"))
    }
}

private func usageFor(_ pid: pid_t) -> rusage_info_v2? {
    var usage = rusage_info_v2()
    let status = withUnsafeMutablePointer(to: &usage) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
        }
    }
    return status == 0 ? usage : nil
}

struct ProcessClock {
    private let cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
    private let usage = usageFor(getpid())

    func compare(since old: Self) {
        guard let a = old.usage, let b = usage, cpu > old.cpu else { return }
        var base = mach_timebase_info_data_t()
        guard mach_timebase_info(&base) == KERN_SUCCESS, base.denom > 0 else { return }
        let ticks = (b.ri_user_time - a.ri_user_time) + (b.ri_system_time - a.ri_system_time)
        let ns = Double(ticks) * Double(base.numer) / Double(base.denom)
        print(
            "self CPU clock_ns=\(cpu - old.cpu) ticks=\(ticks) timebase=\(base.numer)/\(base.denom) converted_ns=\(Int(ns))"
        )
    }
}

private func processCoverage() {
    let capacity = proc_listallpids(nil, 0)
    guard capacity > 0 else {
        print("process enumeration unavailable")
        return
    }
    var ids = [pid_t](repeating: 0, count: Int(capacity) + 128)
    let count = ids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
    guard count > 0 else {
        print("process enumeration failed")
        return
    }
    var success = 0
    var denied = 0
    for pid in ids.prefix(Int(count)) {
        if usageFor(pid) != nil { success += 1 } else if errno == EPERM || errno == EACCES { denied += 1 }
    }
    print(
        "proc_pid_rusage v2 readable=\(success)/\(count) denied=\(denied) other=\(Int(count) - success - denied)"
    )
}

func collect() throws -> [Reading] {
    let root = try URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeAvailableCapacityKey])
    let available = root.volumeAvailableCapacity.map { Double($0) / 1e9 } ?? -1
    var cpu = CPU()
    let start = Disk()
    var history = [Reading]()
    for _ in 0..<32 {
        Thread.sleep(forTimeInterval: 0.25)
        let next = CPU()
        guard let (user, system) = next.load(since: cpu) else { fatalError("discontinuous CPU counters") }
        precondition((0...100.00001).contains(user + system))
        history.append(
            Reading(
                user: user, system: system, gpu: -1, wiredGiB: 0, compressedGiB: 0,
                availableGB: available, readMBs: -1, writeMBs: -1))
        cpu = next
    }
    let end = Disk()
    let (read, write) = end.rates(since: start)
    let gpu =
        readRegistry("IOAccelerator", "PerformanceStatistics").values
        .compactMap { $0["Device Utilization %"] as? Double }.first { (0...100).contains($0) } ?? -1
    let vm = memory()
    let last = history.count - 1
    history[last].gpu = gpu
    history[last].wiredGiB = vm.wired
    history[last].compressedGiB = vm.compressed
    history[last].readMBs = read
    history[last].writeMBs = write
    print(
        "cores=\(cpu.cores) pageSize=\(getpagesize()) blocks=\(end.counters.count) samples=\(history.count)")
    print(history[last])
    processCoverage()
    return history
}

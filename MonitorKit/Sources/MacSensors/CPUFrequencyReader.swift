import Foundation
import MonitorCore

// IOReport is private. Resolve the small subset we use only on demand, so
// an unavailable library never prevents the app or Mach load sampling from starting.
private struct IOReport {
    typealias CopyChannels =
        @convention(c) (CFString, CFString, UInt64, UInt64, UInt64) -> Unmanaged<CFDictionary>?
    typealias Subscribe =
        @convention(c) (
            CFAllocator?, CFDictionary, UnsafeMutablePointer<Unmanaged<CFDictionary>?>, UInt64, CFTypeRef?
        ) -> Unmanaged<CFTypeRef>?
    typealias Sample = @convention(c) (CFTypeRef, CFDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    typealias Name = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    typealias Count = @convention(c) (CFDictionary) -> Int32
    typealias State = @convention(c) (CFDictionary, Int32) -> Unmanaged<CFString>?
    typealias Ticks = @convention(c) (CFDictionary, Int32) -> Int64
    let channels: CopyChannels
    let subscribe: Subscribe
    let sample, delta: Sample
    let name: Name
    let count: Count
    let state: State
    let ticks: Ticks

    static let api: Self? = {
        guard let library = dlopen("/usr/lib/libIOReport.dylib", RTLD_LOCAL | RTLD_LAZY) else { return nil }
        func load<T>(_ symbol: String, _ type: T.Type) -> T? {
            dlsym(library, "IOReport" + symbol).map { unsafeBitCast($0, to: type) }
        }
        guard let channels = load("CopyChannelsInGroup", CopyChannels.self),
            let subscribe = load("CreateSubscription", Subscribe.self),
            let sample = load("CreateSamples", Sample.self),
            let delta = load("CreateSamplesDelta", Sample.self),
            let name = load("ChannelGetChannelName", Name.self),
            let count = load("StateGetCount", Count.self),
            let state = load("StateGetNameForIndex", State.self),
            let ticks = load("StateGetResidency", Ticks.self)
        else {
            dlclose(library)
            return nil
        }
        return Self(
            channels: channels, subscribe: subscribe, sample: sample, delta: delta,
            name: name, count: count, state: state, ticks: ticks)
    }()
}

// Confined to the sampler queue. The subscription and the last baseline are
// released together on pause, close or navigation away from CPU details.
final class CPUFrequencyReader {
    private let api: IOReport
    private let subscription: CFTypeRef
    private let channels: CFDictionary
    private var previous: CFDictionary?
    private var bindings = [String: (index: Int, table: [Double])]()

    static var baseline: [CoreClock] { CPUTopology.host.cores.map { CoreClock(kind: $0.kind) } }

    init?() {
        guard !CPUTopology.host.tables.isEmpty, let api = IOReport.api,
            let selection = api.channels(
                "CPU Stats" as CFString, "CPU Core Performance States" as CFString, 0, 0, 0)?
                .takeRetainedValue()
        else { return nil }
        var subscribed: Unmanaged<CFDictionary>?
        let token = api.subscribe(nil, selection, &subscribed, 0, nil)?.takeRetainedValue()
        let selected = subscribed?.takeRetainedValue()
        guard let token else { return nil }
        self.api = api
        subscription = token
        channels = selected ?? selection
        previous = api.sample(token, channels, nil)?.takeRetainedValue()
        guard let previous, let rows = (previous as NSDictionary)["IOReportChannels"] as? [NSDictionary] else {
            return nil
        }
        let topology = CPUTopology.host
        // Core numbering and state labels are invariant for this subscription.
        for row in rows {
            let record = row as CFDictionary
            guard let name = api.name(record)?.takeUnretainedValue() as String?,
                let suffix = name.split(separator: "_").last.map(String.init)
            else { continue }
            let matches = topology.cores.indices.filter { topology.cores[$0].channel == suffix }
            let count = api.count(record)
            guard matches.count == 1, let index = matches.first,
                let table = topology.tables[Int(count) - 1],
                api.state(record, 0)?.takeUnretainedValue() as String? == "IDLE"
            else { continue }
            // V indexes follow the ascending voltage table. P numbers run backwards.
            let ordered = (1..<count).allSatisfy { i in
                let label = api.state(record, i)?.takeUnretainedValue() as String?
                return label?.hasPrefix("V\(i - 1)P") == true
            }
            if ordered { bindings[name] = (index, table) }
        }
        if bindings.isEmpty { return nil }
    }

    func read() -> [CoreClock] {
        let next = api.sample(subscription, channels, nil)?.takeRetainedValue()
        defer { previous = next }
        guard let previous, let next,
            let changes = api.delta(previous, next, nil)?.takeRetainedValue(),
            let rows = (changes as NSDictionary)["IOReportChannels"] as? [NSDictionary]
        else { return Self.baseline }
        var readings = Self.baseline
        for row in rows {
            let record = row as CFDictionary
            guard let name = api.name(record)?.takeUnretainedValue() as String?,
                let (index, table) = bindings[name], Int(api.count(record)) == table.count + 1
            else { continue }
            let ticks = table.indices.map { api.ticks(record, Int32($0 + 1)) }
            readings[index] = .average(kind: readings[index].kind, table: table, ticks: ticks)
        }
        return readings
    }
}

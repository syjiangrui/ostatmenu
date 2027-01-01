import Foundation
import MonitorCore

// Resolve the optional private framework only when opening network details.
// All callbacks, including the query completion, run on the sampler queue.
private struct NetworkStatistics {
    typealias SourceBlock = @convention(block) (OpaquePointer) -> Void
    typealias CountsBlock = @convention(block) (CFDictionary) -> Void
    typealias Create = @convention(c) (CFAllocator?, DispatchQueue, @escaping SourceBlock) -> OpaquePointer?
    typealias Manage = @convention(c) (OpaquePointer) -> Void
    typealias Query = @convention(c) (OpaquePointer, @escaping @convention(block) () -> Void) -> Void
    typealias Counts = @convention(c) (OpaquePointer, @escaping CountsBlock) -> Void
    typealias Removed = @convention(c) (OpaquePointer, @escaping SourceBlock) -> Void

    let create: Create
    let destroy, tcp, udp: Manage
    let query: Query
    let counts: Counts
    let removed: Removed

    static let api: Self? = {
        let path = "/System/Library/PrivateFrameworks/NetworkStatistics.framework/NetworkStatistics"
        guard let library = dlopen(path, RTLD_LOCAL | RTLD_LAZY) else { return nil }
        func load<T>(_ symbol: String, _ type: T.Type) -> T? {
            dlsym(library, "NStat" + symbol).map { unsafeBitCast($0, to: type) }
        }
        guard let create = load("ManagerCreate", Create.self),
            let destroy = load("ManagerDestroy", Manage.self),
            let tcp = load("ManagerAddAllTCP", Manage.self),
            let udp = load("ManagerAddAllUDP", Manage.self),
            let query = load("ManagerQueryAllSourcesUpdate", Query.self),
            let counts = load("SourceSetCountsBlock", Counts.self),
            let removed = load("SourceSetRemovedBlock", Removed.self)
        else {
            dlclose(library)
            return nil
        }
        return Self(
            create: create, destroy: destroy, tcp: tcp, udp: udp, query: query, counts: counts, removed: removed
        )
    }()
}

final class NetworkProcessScanner {
    private let api: NetworkStatistics
    private let manager: OpaquePointer
    private let meter: NetworkProcessMeter
    let scope: InterfaceScope
    var publish: @Sendable (ProcessRanking) -> Void
    private var pending = false

    init?(queue: DispatchQueue, scope: InterfaceScope, publish: @escaping @Sendable (ProcessRanking) -> Void) {
        let meter = NetworkProcessMeter()
        guard let api = NetworkStatistics.api,
            let manager = api.create(
                nil, queue,
                { source in
                    let key = UInt(bitPattern: source)
                    api.counts(source) { counts in meter.update(key, counts as NSDictionary) }
                    api.removed(source) { _ in meter.remove(key) }
                })
        else { return nil }
        self.api = api
        self.manager = manager
        self.meter = meter
        self.scope = scope
        self.publish = publish
        api.tcp(manager)
        api.udp(manager)
    }

    func read(_ interfaces: [String: Traffic]?) {
        guard !pending else {
            publish(.unavailable)
            return
        }
        pending = true
        let route = NetworkProcessRoute.current(scope, interfaces: interfaces ?? [:])
        if meter.select(route) {
            publish(ProcessRanking(rows: [], readable: 0, total: -1, appTraffic: route.appTraffic))
        }
        api.query(manager) { [weak self, publish] in
            guard let self else { return }
            self.pending = false
            if let list = self.meter.finish(time: SystemSensors.time, ticks: mach_absolute_time()) {
                publish(list)
            }
        }
    }

    deinit { api.destroy(manager) }
}

// Difference individual connections before grouping. Closing one connection
// cannot subtract its lifetime bytes from another connection of the same PID.
final class NetworkProcessMeter {
    private struct Owner: Hashable {
        let pid: pid_t
        let unique: UInt64
    }
    private struct Flow {
        let owner: Owner
        let start: UInt64
        let traffic: Traffic
    }

    private var route: NetworkProcessRoute?
    private var relays = Set<Owner>()
    private var flows = [UInt: Flow]()
    private var active = [Owner: (name: String, bytes: Transfer)]()
    private var last: (time: Double, ticks: UInt64)?
    private var readable = false

    // Network settings can change while the panel stays open.
    func select(_ next: NetworkProcessRoute) -> Bool {
        guard route != next else { return false }
        route = next
        flows.removeAll(keepingCapacity: true)
        active.removeAll(keepingCapacity: true)
        relays.removeAll(keepingCapacity: true)
        last = nil
        readable = false
        return true
    }

    func remove(_ source: UInt) {
        flows[source] = nil
    }

    func update(_ source: UInt, _ row: NSDictionary) {
        guard let pid = row["processID"] as? NSNumber,
            let identity = row["uniqueProcessID"] as? NSNumber,
            let start = row["startAbsoluteTime"] as? NSNumber,
            let index = row["interface"] as? NSNumber,
            let rx = row["rxBytes"] as? NSNumber, let tx = row["txBytes"] as? NSNumber
        else { return }
        readable = true
        guard let route, pid.int32Value > 0 else { return }
        let owner = Owner(pid: pid.int32Value, unique: identity.uint64Value)
        if index.uint32Value == NetworkProcessRoute.loopback, !route.proxyPorts.isEmpty {
            // Keep the client half only. The matching server also owns the
            // upstream connection, which may arrive earlier in this batch.
            if route.matchesProxy(row["localAddress"]) {
                relays.insert(owner)
                return
            }
            guard route.matchesProxy(row["remoteAddress"]) else { return }
        } else if !route.indices.contains(index.uint32Value) {
            remove(source)
            return
        }
        let traffic = Traffic(index: index.uint32Value, received: rx.uint64Value, sent: tx.uint64Value)
        let flow = Flow(owner: owner, start: start.uint64Value, traffic: traffic)
        let old = flows.updateValue(flow, forKey: source)
        guard let last else { return }

        let bytes: Transfer
        if let old, old.owner == owner, old.start == flow.start {
            guard let delta = traffic.change(from: old.traffic) else { return }
            bytes = delta
        } else if flow.start >= last.ticks {
            // A connection born during this interval has no earlier bytes.
            bytes = Transfer(down: traffic.received, up: traffic.sent)
        } else {
            return
        }
        guard bytes.down > 0 || bytes.up > 0 else { return }
        let name = row["processName"] as? String ?? ""
        active[owner] = (name.isEmpty ? "PID \(owner.pid)" : name, (active[owner]?.bytes ?? Transfer()) + bytes)
    }

    func finish(time: Double, ticks: UInt64) -> ProcessRanking? {
        // The page can open just before a scheduled sample. Include that
        // partial interval in the following measurement instead of flashing a spike.
        if let last, time - last.time < 0.25 { return nil }
        defer {
            last = (time, ticks)
            active.removeAll(keepingCapacity: true)
            relays.removeAll(keepingCapacity: true)
        }
        guard let last, let route else { return nil }
        let elapsed = time - last.time
        guard readable else { return .unavailable }
        let rows = active.compactMap { owner, entry -> ProcessRanking.Row? in
            guard !relays.contains(owner) else { return nil }
            let rates = entry.bytes.rates(over: elapsed)
            return ProcessRanking.Row(pid: owner.pid, name: entry.name, value: rates.down, upload: rates.up)
        }.sorted {
            let a = $0.value + $0.upload
            let b = $1.value + $1.upload
            return a == b ? $0.pid < $1.pid : a > b
        }
        return ProcessRanking(
            rows: Array(rows.prefix(5)), readable: rows.count, total: rows.count, appTraffic: route.appTraffic)
    }
}

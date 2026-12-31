import Foundation

public struct Ticks: Sendable, Equatable {
    let user, system, idle, nice: UInt32
    public init(user: UInt32, system: UInt32, idle: UInt32, nice: UInt32 = 0) {
        self.user = user
        self.system = system
        self.idle = idle
        self.nice = nice
    }
}

public struct Load: Equatable, Sendable {
    public let user, system: Double
    public let cores: [Double?]
    public var total: Double { min(1, user + system) }

    static func difference(_ current: [Ticks], from old: [Ticks]) -> Load? {
        guard current.count == old.count, !current.isEmpty else { return nil }
        var users = 0.0
        var systems = 0.0
        var all = 0.0
        var cores = [Double?]()
        for (b, a) in zip(current, old) {
            guard b.user >= a.user, b.system >= a.system, b.idle >= a.idle, b.nice >= a.nice else { return nil }
            let u = Double(b.user - a.user) + Double(b.nice - a.nice)
            let s = Double(b.system - a.system)
            let t = u + s + Double(b.idle - a.idle)
            cores.append(t > 0 ? (u + s) / t : nil)
            users += u
            systems += s
            all += t
        }
        return all > 0 ? Load(user: users / all, system: systems / all, cores: cores) : nil
    }
}

public struct Traffic: Equatable, Sendable {
    public let index: UInt32
    public let received, sent: UInt64
    public init(index: UInt32, received: UInt64, sent: UInt64) {
        self.index = index
        self.received = received
        self.sent = sent
    }
}

public struct Rates: Equatable, Sendable {
    public let down, up: Double  // Decimal bytes per second.
}

public enum InterfaceScope: Equatable, Sendable {
    case automatic
    case named(String)

    public func includes(_ name: String) -> Bool {
        switch self {
        case .automatic:
            return name.hasPrefix("en") && name.count > 2 && name.dropFirst(2).allSatisfy(\.isNumber)
        case .named(let id): return id == name
        }
    }

    func difference(_ current: [String: Traffic], from old: [String: Traffic], seconds: Double) -> Rates? {
        var rx = 0.0
        var tx = 0.0
        var matched = false
        for (name, b) in current where includes(name) {
            guard let a = old[name], a.index == b.index,
                b.received >= a.received, b.sent >= a.sent
            else { continue }
            rx += Double(b.received - a.received)
            tx += Double(b.sent - a.sent)
            matched = true
        }
        return matched ? Rates(down: rx / seconds, up: tx / seconds) : nil
    }
}

public struct Sample: Equatable, Sendable {
    public let time: Double
    public let cpu: Load?
    public let network: Rates?
    public let memory: MemoryUsage?
    public let startsSegment: Bool
    public init(
        time: Double, cpu: Load?, network: Rates?, memory: MemoryUsage? = nil, startsSegment: Bool = false
    ) {
        self.time = time
        self.cpu = cpu
        self.network = network
        self.memory = memory
        self.startsSegment = startsSegment
    }
}

public struct Snapshot: Sendable {
    public let history: [Sample]
    public let interfaces: [String]
    public let clocks: [CoreClock]
    public let generation: Int
    public var last: Sample? { history.last }
    public init(
        history: [Sample] = [], interfaces: [String] = [], generation: Int = 0, clocks: [CoreClock] = []
    ) {
        self.history = history
        self.interfaces = interfaces
        self.clocks = clocks
        self.generation = generation
    }
}

// Only the sampling task mutates this store. Each sensor can independently lose its baseline.
public struct Monitor: Sendable {
    private var ticks: [Ticks]?
    private var counters: [String: Traffic]?
    private var previousInterval: Double = 0
    private var scope: InterfaceScope = .automatic
    public private(set) var history = [Sample]()
    public init() {}

    public mutating func reset() {
        counters = nil
        ticks = nil
        previousInterval = 0
    }

    public mutating func select(_ selection: InterfaceScope) {
        guard selection != scope else { return }
        scope = selection
        counters = nil
        history = history.map {
            Sample(time: $0.time, cpu: $0.cpu, network: nil, memory: $0.memory, startsSegment: $0.startsSegment)
        }
    }

    public mutating func record(
        time: Double, cpu: [Ticks]?, network: [String: Traffic]?, memory: MemoryUsage? = nil, interval: Double
    ) {
        let elapsed = time - (history.last?.time ?? time)
        // A shorter schedule may take effect near the end of a valid longer period.
        if elapsed <= 0 || elapsed > max(previousInterval, interval) * 3 {
            reset()
            if elapsed <= 0 { history.removeAll(keepingCapacity: true) }
        }
        let load = cpu.flatMap { now in ticks.flatMap { Load.difference(now, from: $0) } }
        let rates = network.flatMap { now in
            counters.flatMap { scope.difference(now, from: $0, seconds: elapsed) }
        }
        history.append(
            Sample(
                time: time, cpu: load, network: rates, memory: memory,
                startsSegment: previousInterval == 0))
        while history.count > 301 || (history.first?.time ?? time) < time - 300 { history.removeFirst() }
        previousInterval = interval
        ticks = cpu
        counters = network
    }
}

public struct SamplingPolicy: Equatable, Sendable {
    public var expanded = false
    public var paused: Bool
    public var asleep: Bool
    public var conserve: Bool
    public var seconds: Int
    public var scope: InterfaceScope
    public var interval: Double? {
        guard !paused && !asleep else { return nil }
        let requested = seconds == 0 ? (expanded ? 1 : 3) : seconds
        return Double(max(conserve ? 2 : 1, requested))
    }
    public init(
        paused: Bool = false, asleep: Bool = false, conserve: Bool = false, seconds: Int = 0,
        scope: InterfaceScope = .automatic
    ) {
        self.paused = paused
        self.asleep = asleep
        self.conserve = conserve
        self.seconds = seconds
        self.scope = scope
    }
}

public struct Traffic: Equatable, Sendable {
    public let index: UInt32
    public let received, sent: UInt64
    public init(index: UInt32, received: UInt64, sent: UInt64) {
        self.index = index
        self.received = received
        self.sent = sent
    }

    public func change(from old: Traffic) -> Transfer? {
        guard index == old.index, received >= old.received, sent >= old.sent else { return nil }
        return Transfer(down: received - old.received, up: sent - old.sent)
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
}

public struct Transfer: Equatable, Sendable {
    public let down, up: UInt64

    public init(down: UInt64 = 0, up: UInt64 = 0) {
        self.down = down
        self.up = up
    }

    public static func + (lhs: Self, rhs: Self) -> Self {
        Self(down: lhs.down + rhs.down, up: lhs.up + rhs.up)
    }

    public func rates(over seconds: Double) -> Rates {
        Rates(down: Double(down) / seconds, up: Double(up) / seconds)
    }
}

// Keep byte counts by BSD name for the whole launch. Changing the chart's
// scope must not discard bytes transferred while another interface was selected.
struct SessionTraffic: Sendable {
    private var previous: [String: Traffic]?
    private var accumulated = [String: Transfer]()
    private var needsBaseline = false
    var scope: InterfaceScope = .automatic {
        didSet { needsBaseline = true }
    }

    var totals: Transfer? {
        var sum: Transfer?
        for (name, bytes) in accumulated where scope.includes(name) {
            sum = (sum ?? Transfer()) + bytes
        }
        return sum
    }

    mutating func resetBaseline() { previous = nil }

    mutating func record(_ current: [String: Traffic]?, elapsed: Double) -> Rates? {
        defer {
            previous = current
            needsBaseline = false
        }
        guard let current, let previous else { return nil }
        var selected: Transfer?
        for (name, counter) in current {
            guard let old = previous[name], let bytes = counter.change(from: old) else { continue }
            accumulated[name] = (accumulated[name] ?? Transfer()) + bytes
            if scope.includes(name) { selected = (selected ?? Transfer()) + bytes }
        }
        return needsBaseline ? nil : selected?.rates(over: elapsed)
    }
}

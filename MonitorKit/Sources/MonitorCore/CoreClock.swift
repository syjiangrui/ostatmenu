public enum CoreKind: UInt32, Sendable {
    case unknown, efficiency, performance, superCore
}

/// Mean frequency during non-idle residency in the most recent CPU interval.
public struct CoreClock: Sendable, Equatable {
    public let kind: CoreKind
    public let ghz: Double?
    public let activeTicks: UInt64

    public init(kind: CoreKind, ghz: Double? = nil, activeTicks: UInt64 = 0) {
        self.kind = kind
        self.ghz = ghz
        self.activeTicks = activeTicks
    }

    public static func average(kind: CoreKind, table: [Double], ticks: [Int64]) -> Self {
        guard !ticks.isEmpty, ticks.count == table.count, !ticks.contains(where: { $0 < 0 }) else {
            return Self(kind: kind)
        }
        let active = ticks.reduce(0, +)
        let weighted = zip(table, ticks).reduce(0.0) { $0 + $1.0 * Double($1.1) }
        return Self(kind: kind, ghz: active > 0 ? weighted / Double(active) : 0, activeTicks: UInt64(active))
    }
}

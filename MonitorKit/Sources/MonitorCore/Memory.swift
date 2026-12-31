import Foundation

public enum MemoryPressure: UInt32, Sendable {
    case unknown = 0
    case normal = 1
    case warning = 2
    case critical = 4
}

/// Physical bytes. Reclaimable pages stay in the available segment.
public struct MemoryUsage: Equatable, Sendable {
    public let total, app, wired, compressed: UInt64
    public let swap: UInt64?
    public let pressure: MemoryPressure
    public var used: UInt64 { app + wired + compressed }
    public var fraction: Double { Double(used) / Double(total) }

    public init?(
        total: UInt64, pageSize: UInt64, anonymous: UInt32, purgeable: UInt32, wired: UInt32,
        compressed: UInt32, swap: UInt64?, pressure: MemoryPressure
    ) {
        self.total = total
        self.app = UInt64(anonymous - min(anonymous, purgeable)) * pageSize
        self.wired = UInt64(wired) * pageSize
        self.compressed = UInt64(compressed) * pageSize
        self.swap = swap
        self.pressure = pressure
        guard total > 0, pageSize > 0, used <= total else { return nil }
    }
}

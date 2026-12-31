import XCTest

@testable import MacSensors
@testable import MonitorCore

final class MonitorTests: XCTestCase {
    private let zero = Ticks(user: 0, system: 0, idle: 0)
    private func link(_ down: UInt64, _ up: UInt64, _ index: UInt32 = 1) -> Traffic {
        Traffic(index: index, received: down, sent: up)
    }

    func testCPUUsesTotalTicksAndIncludesNice() throws {
        let sample = try XCTUnwrap(
            Load.difference(
                [
                    Ticks(user: 15, system: 10, idle: 70, nice: 5),
                    Ticks(user: 0, system: 15, idle: 35), zero,
                ], from: [zero, zero, zero]))
        XCTAssertEqual(sample.total, 0.3, accuracy: 1e-10)
        XCTAssertEqual(sample.user, 20.0 / 150.0, accuracy: 1e-10)
        XCTAssertEqual(sample.system, 25.0 / 150.0, accuracy: 1e-10)
        XCTAssertNil(sample.cores[2])
        XCTAssertNil(Load.difference([zero], from: [zero, zero]))
        XCTAssertNil(Load.difference([zero], from: [zero]))
        XCTAssertNil(Load.difference([zero], from: [Ticks(user: 1, system: 2, idle: 3)]))
    }
    func testNetwork64BitCountersRealTimeAndTunnelIsolation() throws {
        let a: UInt64 = 4_294_967_000
        let old = [
            "en1": link(a, 7), "en4": link(3, 4), "lo0": link(1, 1), "utun5": link(0, 0), "awdl0": link(0, 0),
        ]
        let now = [
            "en1": link(a + 5_000_000, 507), "en4": link(253, 504), "lo0": link(999, 333),
            "utun5": link(5_000_000, 100), "awdl0": link(500, 700),
        ]
        let both = try XCTUnwrap(InterfaceScope.automatic.difference(now, from: old, seconds: 2.5))
        XCTAssertEqual(both.down, 2_000_100)
        XCTAssertEqual(both.up, 400)
        let tunnel = try XCTUnwrap(InterfaceScope.named("utun5").difference(now, from: old, seconds: 2.5))
        XCTAssertEqual(tunnel.up, 40)
        XCTAssertEqual(tunnel.down, 2_000_000)
        XCTAssertNil(InterfaceScope.named("en0").difference(now, from: old, seconds: 2.5))
    }
    func testReconnectResetAndIdle() {
        var m = Monitor()
        for (t, c) in [link(500, 20), link(700, 80), link(3, 5), link(4, 8, 2), link(4, 8, 2)].enumerated() {
            m.record(time: Double(t), cpu: nil, network: ["en1": c], scope: .automatic, interval: 1)
        }
        XCTAssertNil(m.history.first?.network)
        XCTAssertEqual(m.history[1].network?.down, 200)
        XCTAssertNil(m.history[2].network)
        XCTAssertNil(m.history[3].network)
        XCTAssertEqual(m.history[4].network?.down, 0)
    }
    func testChangingSelectionDoesNotMixHistories() {
        var m = Monitor()
        for i in 0...3 {
            m.record(
                time: Double(i), cpu: [Ticks(user: UInt32(i), system: 0, idle: 0)],
                network: ["en1": link(UInt64(i), 0)], scope: i < 2 ? .automatic : .named("en1"), interval: 1)
        }
        XCTAssertEqual(m.history[1].cpu?.total, 1)
        XCTAssertNil(m.history[1].network)
        XCTAssertNil(m.history[2].network)
        XCTAssertEqual(m.history[3].network?.down, 1)
    }
    func testHistoryBoundAndWakeBaselines() {
        var m = Monitor()
        for i in 0...700 {
            m.record(
                time: Double(i), cpu: [Ticks(user: UInt32(i), system: 0, idle: 0)],
                network: ["en0": link(UInt64(i), 10)], scope: .automatic, interval: 1)
        }
        XCTAssertEqual(m.history.count, 301)
        m.record(
            time: 731, cpu: [zero], network: ["en0": link(987_654_321, 100)], scope: .automatic, interval: 1)
        XCTAssertNil(m.history.last?.network)
        XCTAssertNil(m.history.last?.cpu)
        m.reset()
        m.record(
            time: 732, cpu: [zero], network: ["en0": link(999_999_999, 100)], scope: .automatic, interval: 1)
        XCTAssertNil(m.history.last?.network)
        XCTAssertEqual(m.history.first?.time, 432)
    }
    func testPolicyPriority() {
        var p = SamplingPolicy()
        XCTAssertEqual(p.interval, 3)
        p.expanded = true
        XCTAssertEqual(p.interval, 1)
        p.conserve = true
        XCTAssertEqual(p.interval, 2)
        p.seconds = 5
        XCTAssertEqual(p.interval, 5)
        p.asleep = true
        XCTAssertNil(p.interval)
        p.paused = true
        p.asleep = false
        XCTAssertNil(p.interval)
    }
    func testMalformedRoutingDataIsRejected() {
        for bytes: [UInt8] in [[0, 0, 0, 18], [50, 0, 0, 18], [4, 0, 0, 18], [1]] {
            XCTAssertNil(bytes.withUnsafeBytes(SystemSensors.parseInterfaces))
        }
    }
    func testSystemRead() throws {
        XCTAssertGreaterThan(try XCTUnwrap(SystemSensors.cpu()).count, 0)
        let network = try XCTUnwrap(SystemSensors.network())
        XCTAssertNil(network["lo0"])
        for (name, value) in network {
            XCTAssertEqual(name.withCString { if_nametoindex($0) }, value.index)
        }
    }
}

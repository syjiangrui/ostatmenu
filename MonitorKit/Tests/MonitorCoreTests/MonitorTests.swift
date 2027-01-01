import XCTest

@testable import MacSensors
@testable import MonitorCore

final class MonitorTests: XCTestCase {
    private let zero = Ticks(user: 0, system: 0, idle: 0)
    private func link(_ down: UInt64, _ up: UInt64, _ index: UInt32 = 1) -> Traffic {
        Traffic(index: index, received: down, sent: up)
    }

    func testMemoryExcludesReclaimablePagesAndSwap() throws {
        for pageSize: UInt64 in [4096, 16384] {
            let data = try XCTUnwrap(
                MemoryUsage(
                    total: pageSize * 100, pageSize: pageSize, anonymous: 50, purgeable: 12, wired: 15,
                    compressed: 7, swap: 10 * pageSize, pressure: .warning))
            XCTAssertEqual(data.app, 38 * pageSize)
            XCTAssertEqual(data.wired, 15 * pageSize)
            XCTAssertEqual(data.compressed, 7 * pageSize)
            XCTAssertEqual(data.used, 60 * pageSize)
            XCTAssertEqual(data.fraction, 0.6)
            XCTAssertEqual(data.pressure, .warning)
        }
        XCTAssertNil(
            MemoryUsage(
                total: 4096, pageSize: 4096, anonymous: 1, purgeable: 0,
                wired: 1, compressed: 0, swap: nil, pressure: .unknown))
    }

    func testMemoryIsInstantAndIndependentOfOtherSensors() throws {
        let reading = try XCTUnwrap(
            MemoryUsage(
                total: 8192, pageSize: 4096, anonymous: 1, purgeable: 2, wired: 1,
                compressed: 0, swap: nil, pressure: .unknown))
        XCTAssertNil(reading.swap)
        XCTAssertEqual(reading.app, 0)
        var monitor = Monitor()
        for time in [0, 1, 2, 3, 10] {
            if time == 2 { monitor.select(.named("en1")) }
            if time == 3 { monitor.reset() }
            monitor.record(time: Double(time), cpu: nil, network: nil, memory: reading, interval: 1)
        }
        XCTAssertEqual(monitor.history.map(\.startsSegment), [true, false, false, true, true])
        XCTAssertTrue(monitor.history.allSatisfy { $0.memory == reading })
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
        func rates(_ scope: InterfaceScope) -> Rates? {
            var session = SessionTraffic()
            session.scope = scope
            XCTAssertNil(session.record(old, elapsed: 0))
            return session.record(now, elapsed: 2.5)
        }
        let both = try XCTUnwrap(rates(.automatic))
        XCTAssertEqual(both.down, 2_000_100)
        XCTAssertEqual(both.up, 400)
        let tunnel = try XCTUnwrap(rates(.named("utun5")))
        XCTAssertEqual(tunnel.up, 40)
        XCTAssertEqual(tunnel.down, 2_000_000)
        XCTAssertNil(rates(.named("en0")))
    }
    func testReconnectResetAndIdle() {
        var m = Monitor()
        for (t, c) in [link(500, 20), link(700, 80), link(3, 5), link(4, 8, 2), link(4, 8, 2)].enumerated() {
            m.record(time: Double(t), cpu: nil, network: ["en1": c], interval: 1)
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
            if i == 2 { m.select(.named("en1")) }
            m.record(
                time: Double(i), cpu: [Ticks(user: UInt32(i), system: 0, idle: 0)],
                network: ["en1": link(UInt64(i), 0)], interval: 1)
        }
        XCTAssertEqual(m.history[1].cpu?.total, 1)
        XCTAssertEqual(m.history[2].cpu?.total, 1)
        XCTAssertNil(m.history[1].network)
        XCTAssertNil(m.history[2].network)
        XCTAssertEqual(m.history[3].network?.down, 1)
    }
    func testShorteningPeriodAcceptsTheLastLongIntervalOnlyOnce() {
        var m = Monitor()
        for (time, interval) in [(0, 5), (5, 1), (10, 1)] {
            m.record(
                time: Double(time), cpu: [Ticks(user: UInt32(time), system: 0, idle: 0)],
                network: ["en1": link(UInt64(time) * 100, 0)], interval: Double(interval))
        }
        XCTAssertEqual(m.history[1].cpu?.total, 1)
        XCTAssertEqual(m.history[1].network?.down, 100)
        XCTAssertNil(m.history[2].cpu)
        XCTAssertNil(m.history[2].network)
    }

    func testFirstDeltaPrecedesFiveSecondPeriodAndPauseCancelsIt() async throws {
        let sampler = Sampler()
        var frames = sampler.snapshots.makeAsyncIterator()
        var policy = SamplingPolicy(seconds: 5)
        sampler.configure(policy, generation: 1)
        let initial = await frames.next()
        let baseline = try XCTUnwrap(initial?.last)
        XCTAssertNil(baseline.cpu)
        XCTAssertNil(baseline.network)
        XCTAssertNotNil(baseline.memory)

        let next = await frames.next()
        let live = try XCTUnwrap(next?.last)
        XCTAssertNotNil(live.cpu)
        XCTAssertGreaterThan(live.time - baseline.time, 0.2)
        XCTAssertLessThan(live.time - baseline.time, 1.2)
        if next?.interfaces.contains(where: policy.scope.includes) == true {
            XCTAssertNotNil(live.network)
        }

        // The next update must use the regular interval. A new pause
        // during the resume window must disarm the one-shot as well.
        try await Task.sleep(for: .milliseconds(750))
        policy.paused = true
        sampler.configure(policy, generation: 2)
        let paused = await frames.next()
        XCTAssertEqual(paused?.generation, 2)
        XCTAssertEqual(paused?.history, next?.history)
        policy.paused = false
        sampler.configure(policy, generation: 3)
        let resumed = await frames.next()
        XCTAssertEqual(resumed?.last?.startsSegment, true)
        policy.paused = true
        sampler.configure(policy, generation: 4)
        _ = await frames.next()
        try await Task.sleep(for: .milliseconds(600))
        sampler.configure(policy, generation: 5)
        let frozen = await frames.next()
        XCTAssertEqual(frozen?.generation, 5)
        XCTAssertEqual(frozen?.history, resumed?.history)
    }

    func testSamplerReconfiguresWithoutInsertingEmptyReadings() async throws {
        let sampler = Sampler()
        let finished = expectation(description: "Snapshots from the live sampling queue")
        let consumer = Task {
            defer { finished.fulfill() }
            var frames = sampler.snapshots.makeAsyncIterator()
            func next(_ generation: Int) async throws -> Snapshot {
                let value = await frames.next()
                let frame = try XCTUnwrap(value)
                XCTAssertEqual(frame.generation, generation)
                return frame
            }

            var policy = SamplingPolicy(seconds: 1)
            sampler.configure(policy, generation: 1)
            let baseline = try await next(1)
            XCTAssertNotNil(baseline.last?.memory)
            let live = try await next(1)
            XCTAssertNotNil(live.last?.cpu)

            sampler.configure(policy, generation: 2)
            let same = try await next(2)
            XCTAssertEqual(same.history, live.history)
            policy.seconds = 2
            sampler.configure(policy, generation: 3)
            let rescheduled = try await next(3)
            XCTAssertEqual(rescheduled.history, live.history)
            let tick = try await next(3)
            XCTAssertNotNil(tick.last?.cpu)
            XCTAssertGreaterThan(try XCTUnwrap(tick.last).time - XCTUnwrap(live.last).time, 1.5)

            policy.scope = .named(tick.interfaces.first ?? "en0")
            sampler.configure(policy, generation: 4)
            let switched = try await next(4)
            XCTAssertEqual(switched.last?.cpu, tick.last?.cpu)
            XCTAssertTrue(switched.history.allSatisfy { $0.network == nil })
            let fresh = try await next(4)
            XCTAssertNotNil(fresh.last?.cpu)
            XCTAssertNil(fresh.last?.network)

            policy.paused = true
            sampler.configure(policy, generation: 5)
            let paused = try await next(5)
            policy.scope = .automatic
            sampler.configure(policy, generation: 6)
            let frozen = try await next(6)
            XCTAssertEqual(frozen.history, paused.history)
            XCTAssertEqual(frozen.last, fresh.last)

            policy.paused = false
            sampler.configure(policy, generation: 7)
            let resumed = try await next(7)
            XCTAssertNil(resumed.last?.cpu)
            XCTAssertNil(resumed.last?.network)
            XCTAssertNotNil(resumed.last?.memory)
            XCTAssertEqual(resumed.last?.startsSegment, true)
            let restarted = try await next(7)
            XCTAssertNotNil(restarted.last?.cpu)
            XCTAssertLessThan(try XCTUnwrap(restarted.last).time - XCTUnwrap(resumed.last).time, 1.2)
        }
        await fulfillment(of: [finished], timeout: 12)
        consumer.cancel()
        try await consumer.value
    }

    func testHistoryBoundAndWakeBaselines() {
        var m = Monitor()
        for i in 0...700 {
            m.record(
                time: Double(i), cpu: [Ticks(user: UInt32(i), system: 0, idle: 0)],
                network: ["en0": link(UInt64(i), 10)], interval: 1)
        }
        XCTAssertEqual(m.history.count, 301)
        m.record(
            time: 731, cpu: [zero], network: ["en0": link(987_654_321, 100)], interval: 1)
        XCTAssertNil(m.history.last?.network)
        XCTAssertNil(m.history.last?.cpu)
        m.reset()
        m.record(
            time: 732, cpu: [zero], network: ["en0": link(999_999_999, 100)], interval: 1)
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
    func testSystemRead() async throws {
        let vm = try XCTUnwrap(SystemSensors.memory())
        XCTAssertEqual(vm.total, ProcessInfo.processInfo.physicalMemory)
        XCTAssertTrue((0...1).contains(vm.fraction))
        let result = await ProcessScanner(cpu: false).read()
        let processes = try XCTUnwrap(result)
        XCTAssertGreaterThan(processes.readable, 0)
        XCTAssertGreaterThanOrEqual(processes.total, processes.readable)
        XCTAssertEqual(processes.rows.count, min(5, processes.readable))
        let footprints = processes.rows.map(\.value)
        XCTAssertEqual(footprints, footprints.sorted(by: >))
        XCTAssertGreaterThan(try XCTUnwrap(SystemSensors.cpu()).count, 0)
        let network = try XCTUnwrap(SystemSensors.network())
        XCTAssertNil(network["lo0"])
        for (name, value) in network {
            XCTAssertEqual(name.withCString { if_nametoindex($0) }, value.index)
        }
    }
}

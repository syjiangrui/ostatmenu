import XCTest

@testable import MacSensors
@testable import MonitorCore

final class NetworkDetailTests: XCTestCase {
    private func link(_ value: UInt64, _ index: UInt32 = 1) -> Traffic {
        Traffic(index: index, received: value, sent: 2 * value)
    }

    func testSessionSurvivesHistoryEvictionAndScopeChanges() {
        var monitor = Monitor()
        for t in 0...350 {
            let bytes = UInt64(t)
            if t == 10 { monitor.select(.named("en2")) }
            monitor.record(
                time: Double(t), cpu: nil,
                network: [
                    "en0": link(100_000 + bytes), "en2": link(4000 + 2 * bytes, 2),
                    "utun3": link(3000 + 4 * bytes, 3),
                ], interval: 1)
        }
        XCTAssertEqual(monitor.history.count, 301)
        XCTAssertEqual(monitor.totals, Transfer(down: 700, up: 1400))
        monitor.select(.automatic)
        XCTAssertEqual(monitor.totals, Transfer(down: 1050, up: 2100))
        monitor.select(.named("utun3"))
        XCTAssertEqual(monitor.totals, Transfer(down: 1400, up: 2800))
        monitor.select(.named("en5"))
        XCTAssertNil(monitor.totals)
        XCTAssertNil(Monitor().totals)
    }

    func testPauseDisconnectAndCounterResetsDoNotAddSpikes() {
        var monitor = Monitor()
        func sample(_ time: Double, _ counter: Traffic?) {
            monitor.record(time: time, cpu: nil, network: counter.map { ["en0": $0] }, interval: 1)
        }
        sample(0, link(100))
        XCTAssertNil(monitor.totals)
        sample(1, link(100))
        XCTAssertEqual(monitor.totals, Transfer())
        sample(2, link(130))
        monitor.reset()
        sample(3, link(300))
        sample(4, nil)
        sample(5, link(400))
        sample(6, link(12))
        sample(7, link(4000, 2))
        sample(12, link(8000, 2))
        XCTAssertEqual(monitor.totals, Transfer(down: 30, up: 60))
        sample(13.5, link(8009, 2))
        XCTAssertEqual(monitor.totals, Transfer(down: 39, up: 78))
        XCTAssertEqual(monitor.history.last?.network?.down, 6)
    }

    private func row(_ pid: Int, down: Int = 0, up: Int = 0, index: Int = 4, start: Int = 1, unique: Int = 1)
        -> NSDictionary
    {
        [
            "processID": pid, "processName": "测试 \(pid)", "uniqueProcessID": unique,
            "startAbsoluteTime": start, "interface": index, "rxBytes": down, "txBytes": up,
        ]
    }

    func testFirstHalfSecondUsesElapsedTimeAndMergesAdjacentUpdate() throws {
        let meter = NetworkProcessMeter()
        XCTAssertTrue(meter.select(.init(scope: .automatic, interfaces: ["en0": link(0, 4)])))
        meter.update(1, row(1, down: 1000))
        XCTAssertNil(meter.finish(time: 1, ticks: 100))
        meter.update(1, row(1, down: 1250))
        let first = try XCTUnwrap(meter.finish(time: 1.5, ticks: 150))
        XCTAssertEqual(first.rows.first?.value, 500)
        meter.update(1, row(1, down: 1300))
        XCTAssertNil(meter.finish(time: 1.6, ticks: 160))
        meter.update(1, row(1, down: 1450))
        XCTAssertEqual(meter.finish(time: 2.5, ticks: 250)?.rows.first?.value, 200)
    }

    func testNetworkTopFiveGroupsFlowsAndOrdersByBothDirections() throws {
        let meter = NetworkProcessMeter()
        XCTAssertTrue(
            meter.select(.init(scope: .automatic, interfaces: ["en0": link(0, 4), "en1": link(0, 5)])))
        for id in 1...7 {
            meter.update(UInt(id), row(id, down: 1000))
        }
        meter.update(8, row(1, up: 100, index: 5))
        XCTAssertNil(meter.finish(time: 0, ticks: 100))
        for id in 1...7 {
            meter.update(UInt(id), row(id, down: 1000 + 10 * id))
        }
        meter.update(8, row(1, up: 165, index: 5))
        meter.update(9, row(8, down: 9999, index: 6, start: 105))
        let result = try XCTUnwrap(meter.finish(time: 2.5, ticks: 200))
        XCTAssertEqual(result.total, 7)
        XCTAssertEqual(result.rows.map(\.pid), [1, 7, 6, 5, 4])
        XCTAssertEqual(result.rows.first?.value, 4)
        XCTAssertEqual(result.rows.first?.upload, 26)
        XCTAssertEqual(meter.finish(time: 4, ticks: 300)?.total, 0)
    }

    func testConnectionChurnAndPIDReuse() throws {
        let meter = NetworkProcessMeter()
        XCTAssertTrue(meter.select(.init(scope: .automatic, interfaces: ["en0": link(0, 4)])))
        meter.update(1, row(8, down: 1_000_000))
        meter.update(2, row(8, down: 100))
        meter.update(3, row(5, up: 100))
        meter.update(4, row(6, up: 100))
        XCTAssertNil(meter.finish(time: 1, ticks: 100))
        meter.remove(1)
        meter.update(2, row(8, down: 300))
        meter.update(3, row(5, up: 6000, unique: 2))
        meter.update(4, row(6, up: 50))
        meter.update(5, row(8, up: 60, start: 120))
        meter.remove(5)
        meter.update(1, row(9, down: 100, start: 140))
        let result = try XCTUnwrap(meter.finish(time: 2, ticks: 200))
        XCTAssertEqual(result.rows.map(\.pid), [8, 9])
        XCTAssertEqual(result.rows.first?.value, 200)
        XCTAssertEqual(result.rows.first?.upload, 60)
    }

    func testPrimaryTunnelAndManualInterfaces() {
        let links = ["en0": link(0, 4), "utun0": link(0, 7), "utun5": link(0, 12), "ppp0": link(0, 13)]
        let primary = ["utun5", "utun5"]
        let vpn = NetworkProcessRoute(scope: .automatic, interfaces: links, primary: primary)
        XCTAssertEqual(vpn.indices, [12])
        XCTAssertTrue(vpn.appTraffic)
        let normal = NetworkProcessRoute(scope: .automatic, interfaces: links, primary: ["en0"])
        XCTAssertEqual(normal.indices, [4])
        XCTAssertFalse(normal.appTraffic)
        XCTAssertEqual(
            NetworkProcessRoute(scope: .automatic, interfaces: links, primary: ["utun5", "ppp0"]).indices,
            [12, 13])
        let manual = NetworkProcessRoute(
            scope: .named("en0"), interfaces: links, primary: primary,
            proxies: ["HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": 8080])
        XCTAssertEqual(manual, normal)
        XCTAssertEqual(
            NetworkProcessRoute(scope: .named("utun0"), interfaces: links, primary: primary).indices, [7])
    }

    func testSwitchingVPNRebuildsProcessBaselineAndIgnoresOuterFlow() throws {
        let links = ["en0": link(0, 4), "utun5": link(0, 12)]
        let direct = NetworkProcessRoute(scope: .automatic, interfaces: links)
        let vpn = NetworkProcessRoute(scope: .automatic, interfaces: links, primary: ["utun5"])
        let meter = NetworkProcessMeter()
        XCTAssertTrue(meter.select(direct))
        meter.update(1, row(8, down: 10_000))
        XCTAssertNil(meter.finish(time: 0, ticks: 100))
        meter.update(1, row(8, down: 11_000))
        XCTAssertTrue(meter.select(vpn))
        meter.update(2, row(3, down: 500, index: 12))
        XCTAssertNil(meter.finish(time: 1, ticks: 200))
        XCTAssertFalse(meter.select(vpn))
        meter.update(1, row(8, down: 12_000))
        meter.update(2, row(3, down: 900, index: 12))
        meter.update(3, row(5, up: 600, index: 12, start: 250))
        let ranking = try XCTUnwrap(meter.finish(time: 2, ticks: 300))
        XCTAssertTrue(ranking.appTraffic)
        XCTAssertEqual(ranking.rows.map(\.pid), [5, 3])
        XCTAssertEqual(ranking.rows.last?.value, 400)
        XCTAssertTrue(meter.select(direct))
        meter.update(1, row(8, down: 30_000))
        XCTAssertNil(meter.finish(time: 3, ticks: 400))
        meter.update(1, row(8, down: 30_123))
        XCTAssertEqual(meter.finish(time: 4, ticks: 500)?.rows.first?.value, 123)
    }

    func testLocalProxyCountsClientOnceWithoutUnrelatedLoopback() throws {
        let route = NetworkProcessRoute(
            scope: .automatic, interfaces: ["en0": link(0, 4)],
            proxies: [
                "HTTPEnable": 1, "HTTPProxy": "localhost", "HTTPPort": 8080,
                "HTTPSEnable": 1, "HTTPSProxy": "example.org", "HTTPSPort": 9443,
                "SOCKSEnable": 1, "SOCKSProxy": "::1", "SOCKSPort": 1080,
            ])
        XCTAssertEqual(route.proxyPorts, [8080, 1080])
        XCTAssertFalse(route.matchesProxy(Data([16, 2, 3])))
        let meter = NetworkProcessMeter()
        XCTAssertTrue(meter.select(route))
        func read(_ increment: Int) {
            let lo = Int(NetworkProcessRoute.loopback)
            let client = NSMutableDictionary(dictionary: row(3, down: increment, up: 2 * increment, index: lo))
            client["remoteAddress"] = Data([16, UInt8(AF_INET), 31, 144])
            let server = NSMutableDictionary(dictionary: row(9, down: 2 * increment, up: increment, index: lo))
            server["localAddress"] = Data([28, UInt8(AF_INET6), 4, 56])
            meter.update(1, row(9, down: increment, up: 2 * increment))
            meter.update(2, client)
            meter.update(3, server)
            meter.update(4, row(13, down: 8 * increment, index: lo))
            meter.update(5, row(16, up: 10 * increment))
        }
        read(100)
        XCTAssertNil(meter.finish(time: 1, ticks: 100))
        read(300)
        let ranking = try XCTUnwrap(meter.finish(time: 3, ticks: 200))
        XCTAssertEqual(ranking.rows.map(\.pid), [16, 3])
        XCTAssertEqual(ranking.rows.last?.value, 100)
        XCTAssertEqual(ranking.rows.last?.upload, 200)
    }

    func testUnreadableCountsAreDistinctFromIdle() {
        let meter = NetworkProcessMeter()
        XCTAssertTrue(meter.select(.init(scope: .automatic, interfaces: ["en0": link(0, 4)])))
        meter.update(1, [:])
        XCTAssertNil(meter.finish(time: 0, ticks: 100))
        XCTAssertEqual(meter.finish(time: 1, ticks: 200)?.total, -2)
        meter.update(1, row(3))
        XCTAssertEqual(meter.finish(time: 2, ticks: 300)?.total, 0)
    }
}

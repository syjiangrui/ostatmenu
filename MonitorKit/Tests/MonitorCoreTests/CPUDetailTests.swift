import XCTest

@testable import MacSensors
@testable import MonitorCore

final class CPUDetailTests: XCTestCase {
    func testThreeTiersRetainMachOrder() {
        let codes = ["E", "E", "E", "E", "E", "E", "P", "P", "M", "M", "M", "M"]
        let kinds = CPUTopology.kinds(codes, levels: ["Super": 2, "Performance": 4, "Efficiency": 6])
        XCTAssertEqual(Array(kinds[0...5]), Array(repeating: .efficiency, count: 6))
        XCTAssertEqual(Array(kinds[6...7]), [.superCore, .superCore])
        XCTAssertEqual(Array(kinds[8...11]), Array(repeating: .performance, count: 4))
        XCTAssertEqual(
            CPUTopology.kinds(["P", "E"], levels: ["Performance": 1, "Efficiency": 1]),
            [.performance, .efficiency])
        XCTAssertEqual(
            CPUTopology.kinds(["E", "P"], levels: ["Super": 1, "Efficiency": 1]), [.efficiency, .superCore])
        XCTAssertEqual(
            CPUTopology.kinds(["M", "P"], levels: ["Super": 1, "Performance": 1]), [.performance, .superCore])
        XCTAssertEqual(CPUTopology.kinds(["P", "E"], levels: ["Performance": 2]), [.unknown, .unknown])
    }

    func testDVFSFrequenciesAndAmbiguousTables() {
        func table(_ samples: [UInt32]) -> Data {
            let pairs: [UInt32] = samples.flatMap { [$0, 900] }
            return pairs.withUnsafeBytes { Data($0) }
        }
        let khz = table([1_500_000, 2_000_000, 3_000_000])
        let hz = table([700_000_000, 1_800_000_000])
        let data = CPUTopology.decodeTables([khz, hz])
        XCTAssertEqual(data[3], [1.5, 2, 3])
        XCTAssertEqual(data[2], [0.7, 1.8])
        XCTAssertTrue(CPUTopology.decodeTables([khz, khz, Data([1]), table([0, 1])]).isEmpty)
    }

    func testIdleIsDistinctFromAnUnavailableFrequency() {
        func sample(_ ticks: [Int64]) -> CoreClock {
            .average(kind: .efficiency, table: [1.0, 2.5, 3.0], ticks: ticks)
        }
        XCTAssertEqual(sample([25, 0, 75]), CoreClock(kind: .efficiency, ghz: 2.5, activeTicks: 100))
        XCTAssertEqual(sample([0, 0, 0]).ghz, 0)
        XCTAssertNil(sample([0, 0]).ghz)
        XCTAssertNil(sample([2, -1, 2]).ghz)
    }

    func testProcessCPUUsesElapsedTimeAndRejectsReusedPIDs() {
        typealias Counter = ProcessScanner.Counter
        let current = Counter(start: 50, cpu: 400)
        XCTAssertEqual(current.percentage(since: Counter(start: 50, cpu: 100), elapsed: 200), 150)
        XCTAssertNil(current.percentage(since: Counter(start: 51, cpu: 100), elapsed: 200))
        XCTAssertNil(current.percentage(since: Counter(start: 50, cpu: 401), elapsed: 200))
    }

    func testLiveCPUScannerRequiresTwoSnapshots() async throws {
        let scanner = ProcessScanner(cpu: true)
        let baseline = await scanner.read()
        XCTAssertNil(baseline)
        try await Task.sleep(for: .milliseconds(150))
        let next = await scanner.read()
        let ranking = try XCTUnwrap(next)
        XCTAssertEqual(ranking.rows.count, 5)
        let percentages = ranking.rows.map(\.value)
        XCTAssertEqual(percentages, percentages.sorted(by: >))
        XCTAssertGreaterThan(percentages.first ?? 0, 0)
    }
}

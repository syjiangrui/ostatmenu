import Foundation
import MonitorCore

/// The timer, baselines and history are confined to one serial queue.
public final class Sampler: @unchecked Sendable {
    public let snapshots: AsyncStream<Snapshot>
    private let sink: AsyncStream<Snapshot>.Continuation
    private let queue = DispatchQueue(label: "local.ostatmenu.samples", qos: .utility)
    private let timer: DispatchSourceTimer
    private var period: Double?
    private var generation = 0
    private var interfaces = [String]()
    private var monitor = Monitor()
    private var networkScanner: NetworkProcessScanner?
    private var latestNetwork: [String: Traffic]?
    private var firstDetailRead: DispatchWorkItem?
    private var nextDetailTime = 0.0
    private var frequencyReader: CPUFrequencyReader?
    private var clocks: [CoreClock]?

    public init() {
        (snapshots, sink) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in self?.sample() }
        timer.activate()
    }

    public enum Detail: Sendable {
        case none
        case cpu
        case network(@Sendable (ProcessRanking) -> Void)
    }

    public func configure(_ policy: SamplingPolicy, generation: Int, detail: Detail = .none) {
        queue.async { [self] in
            self.generation = generation
            monitor.select(policy.scope)
            let previous = period
            period = policy.interval
            if previous == nil, let period {
                monitor.reset()
                sampleSystem(interval: period)
            }
            configureDetails(detail, scope: policy.scope, resuming: previous == nil && period != nil)
            publish()
            if previous != period { schedule() }
        }
    }

    private func configureDetails(_ detail: Detail, scope: InterfaceScope, resuming: Bool) {
        let opened = DispatchTime.now()
        if case .cpu = detail {
            if clocks == nil || resuming { clocks = CPUFrequencyReader.baseline }
        } else {
            clocks = nil
        }

        // Policy changes keep both the subscription and its pending first read.
        let active: Detail = period == nil ? .none : detail
        if case .cpu = active, frequencyReader != nil { return }
        if case .network(let publish) = active, let networkScanner, networkScanner.scope == scope {
            networkScanner.publish = publish
            return
        }

        firstDetailRead?.cancel()
        firstDetailRead = nil
        nextDetailTime = 0
        frequencyReader = nil
        networkScanner = nil
        switch active {
        case .none: return
        case .cpu:
            guard let reader = CPUFrequencyReader() else { return }
            frequencyReader = reader
            scheduleFirstDetailRead(at: opened + .milliseconds(300))
        case .network(let publish):
            guard let scanner = NetworkProcessScanner(queue: queue, scope: scope, publish: publish) else {
                publish(.unavailable)
                return
            }
            networkScanner = scanner
            scanner.read(latestNetwork)
            scheduleFirstDetailRead(at: .now() + .milliseconds(500))
        }
    }

    // Only the newly opened detail needs another reading. Do not append
    // extra system history or advance the interface byte counters here.
    private func scheduleFirstDetailRead(at deadline: DispatchTime) {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.firstDetailRead = nil
            self.readDetail()
            self.nextDetailTime = SystemSensors.time + 0.25
            if self.frequencyReader != nil { self.publish() }
        }
        firstDetailRead = work
        queue.asyncAfter(deadline: deadline, execute: work)
    }

    private func schedule() {
        guard let period, let last = monitor.history.last else {
            timer.schedule(deadline: .distantFuture)
            return
        }
        let elapsed = SystemSensors.time - last.time
        // Only the first delta after launch or resume needs a short interval.
        if last.startsSegment {
            timer.schedule(deadline: .now() + max(0, 0.3 - elapsed), leeway: .milliseconds(5))
        } else {
            timer.schedule(
                deadline: .now() + max(0.05, period - elapsed), repeating: period, leeway: .milliseconds(75))
        }
    }

    private func sample() {
        guard let period else { return }
        let first = monitor.history.last?.startsSegment == true
        sampleSystem(interval: period)
        if first { schedule() }
        // An adjacent tick must not consume the baseline or immediately
        // replace the first result with a near-zero measurement interval.
        if firstDetailRead == nil, let time = monitor.history.last?.time, time >= nextDetailTime {
            readDetail()
            if frequencyReader != nil, monitor.history.last?.startsSegment == true {
                clocks = CPUFrequencyReader.baseline
            }
        }
        publish()
    }

    private func readDetail() {
        if let frequencyReader {
            clocks = frequencyReader.read()
        }
        networkScanner?.read(latestNetwork)
    }

    private func sampleSystem(interval: Double) {
        let cpu = SystemSensors.cpu()
        let network = SystemSensors.network()
        monitor.record(
            time: SystemSensors.time, cpu: cpu, network: network, memory: SystemSensors.memory(),
            interval: interval)
        if network?.keys != latestNetwork?.keys {
            interfaces = network?.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending } ?? []
        }
        latestNetwork = network
    }

    private func publish() {
        sink.yield(
            Snapshot(
                history: monitor.history, interfaces: interfaces, generation: generation, clocks: clocks ?? [],
                totals: monitor.totals))
    }

    deinit {
        timer.cancel()
        sink.finish()
    }
}

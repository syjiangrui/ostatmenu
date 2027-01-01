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
            configureDetails(detail, scope: policy.scope, resuming: previous == nil)
            if previous == nil, period != nil {
                monitor.reset()
                sample()
            } else {
                // Reissue the latest history under the new generation, including when paused.
                publish()
            }
            if previous != period { schedule() }
        }
    }

    private func configureDetails(_ detail: Detail, scope: InterfaceScope, resuming: Bool) {
        if case .cpu = detail {
            if clocks == nil || resuming { clocks = CPUFrequencyReader.baseline }
            if period == nil {
                frequencyReader = nil
            } else if frequencyReader == nil {
                frequencyReader = CPUFrequencyReader()
            }
        } else {
            frequencyReader = nil
            clocks = nil
        }

        guard case .network(let publish) = detail, period != nil else {
            networkScanner = nil
            return
        }
        // A new interval changes the recipient generation, not the identity of the flows.
        if let networkScanner, networkScanner.scope == scope {
            networkScanner.publish = publish
            return
        }
        networkScanner = NetworkProcessScanner(queue: queue, scope: scope, publish: publish)
        guard let networkScanner else {
            publish(.unavailable)
            return
        }
        if !resuming { networkScanner.read(latestNetwork) }
    }

    private func schedule() {
        guard let period, let last = monitor.history.last else {
            timer.schedule(deadline: .distantFuture)
            return
        }
        let elapsed = SystemSensors.time - last.time
        timer.schedule(
            deadline: .now() + max(0.05, period - elapsed), repeating: period, leeway: .milliseconds(75))
    }

    private func sample() {
        guard let period else { return }
        let cpu = SystemSensors.cpu()
        let network = SystemSensors.network()
        monitor.record(
            time: SystemSensors.time, cpu: cpu, network: network, memory: SystemSensors.memory(),
            interval: period)
        if let frequencyReader {
            let readings = frequencyReader.read()
            clocks = monitor.history.last?.startsSegment == true ? CPUFrequencyReader.baseline : readings
        }
        if network?.keys != latestNetwork?.keys {
            interfaces = network?.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending } ?? []
        }
        latestNetwork = network
        networkScanner?.read(network)
        publish()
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

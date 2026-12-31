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

    public init() {
        (snapshots, sink) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in self?.sample() }
        timer.activate()
    }

    public func configure(_ policy: SamplingPolicy, generation: Int) {
        queue.async { [self] in
            self.generation = generation
            monitor.select(policy.scope)
            let previous = period
            period = policy.interval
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
        interfaces = network?.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending } ?? []
        publish()
    }

    private func publish() {
        sink.yield(Snapshot(history: monitor.history, interfaces: interfaces, generation: generation))
    }

    deinit {
        timer.cancel()
        sink.finish()
    }
}

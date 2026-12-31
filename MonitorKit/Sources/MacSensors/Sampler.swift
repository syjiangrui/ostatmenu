import Foundation
import MonitorCore

/// The timer, baselines and history are confined to one serial queue.
public final class Sampler: @unchecked Sendable {
    public let snapshots: AsyncStream<Snapshot>
    private let sink: AsyncStream<Snapshot>.Continuation
    private let queue = DispatchQueue(label: "local.ostata.samples", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var period: Double = 2
    private var monitor = Monitor()

    public init() {
        (snapshots, sink) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    public func configure(_ policy: SamplingPolicy, generation: Int) {
        queue.async { [self] in
            timer?.cancel()
            timer = nil
            monitor.reset()
            guard let interval = policy.interval else { return }
            period = interval
            let source = DispatchSource.makeTimerSource(queue: queue)
            source.setEventHandler { [weak self] in
                guard let self else { return }
                let cpu = SystemSensors.cpu()
                let network = SystemSensors.network()
                self.monitor.record(
                    time: SystemSensors.time, cpu: cpu, network: network,
                    scope: policy.scope, interval: self.period)
                let names = network?.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending } ?? []
                self.sink.yield(
                    Snapshot(history: self.monitor.history, interfaces: names, generation: generation))
            }
            source.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(75))
            timer = source
            source.resume()
        }
    }

    // Changing visibility must preserve baselines, especially when opening and closing rapidly.
    public func reschedule(seconds: Double) {
        queue.async { [self] in
            guard let timer, seconds != period else { return }
            let elapsed = SystemSensors.time - (monitor.history.last?.time ?? SystemSensors.time)
            period = seconds
            timer.schedule(
                deadline: .now() + max(0.05, seconds - elapsed), repeating: seconds,
                leeway: .milliseconds(75))
        }
    }

    deinit {
        timer?.cancel()
        sink.finish()
    }
}

import Foundation

/// Runs work away from the main thread and only ever for the newest input. Older results that are no longer wanted are
/// skipped, so a slow step can never build up a queue behind the pointer.
nonisolated final class LatestWorker<Input: Sendable, Output: Sendable>: @unchecked Sendable {
    private let queue: DispatchQueue
    private let work: @Sendable (Input) -> Output
    private let lock = NSLock()
    private var pending: (input: Input, deliver: @MainActor @Sendable (Output) -> Void)?
    private var isRunning = false
    private var generation = 0

    init(_ label: String, qos: DispatchQoS = .userInteractive, work: @escaping @Sendable (Input) -> Output) {
        queue = DispatchQueue(label: label, qos: qos)
        self.work = work
    }

    func submit(_ input: Input, deliver: @escaping @MainActor @Sendable (Output) -> Void) {
        let start = lock.withLock {
            pending = (input, deliver)
            defer { isRunning = true }
            return !isRunning
        }
        if start { queue.async { self.drain() } }
    }

    /// Results of everything submitted so far are thrown away.
    func cancel() {
        lock.withLock {
            pending = nil
            generation += 1
        }
    }

    private func next() -> (input: Input, deliver: @MainActor @Sendable (Output) -> Void, generation: Int)? {
        lock.withLock {
            guard let job = pending else {
                isRunning = false
                return nil
            }
            pending = nil
            return (job.input, job.deliver, generation)
        }
    }

    private func drain() {
        while let (input, deliver, expected) = next() {
            let output = work(input)
            DispatchQueue.main.async {
                if self.lock.withLock({ self.generation == expected }) { deliver(output) }
            }
        }
    }
}

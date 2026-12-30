// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import Synchronization

// An AX call can block forever, so the calls run on a bounded number of GCD threads, outside the cooperative pool.
// A process has at most one running job, so a stuck app holds one thread, also after many batches.
final class HintScanPool: Sendable {
    private struct Job {
        let batch: UUID
        let pid: pid_t
        let run: @Sendable () -> Void
    }

    private struct State {
        var running: Set<pid_t> = []
        var waiting: [Job] = []
    }

    struct Batch<Value: Sendable> {
        fileprivate let id: UUID
        fileprivate let count: Int
        fileprivate let stream: AsyncStream<Value>
        fileprivate let timer: Task<Void, Never>
    }

    private let limit: Int
    private let state = Mutex(State())
    private let queue = DispatchQueue(
        label: "OmniWM.HintScanPool", qos: .userInitiated, attributes: .concurrent, autoreleaseFrequency: .workItem
    )

    init(limit: Int) {
        self.limit = limit
    }

    func start<Value: Sendable>(
        _ jobs: [(pid: pid_t, work: @Sendable () -> Value)], expire: @escaping @Sendable () async -> Void
    ) -> Batch<Value> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<Value>.makeStream()
        state.withLock { state in
            state.waiting += jobs.map { job in
                Job(batch: id, pid: job.pid) { continuation.yield(job.work()) }
            }
        }
        if jobs.isEmpty { continuation.finish() }
        startJobs()
        let timer = Task {
            await expire()
            continuation.finish()
        }
        return Batch(id: id, count: jobs.count, stream: stream, timer: timer)
    }

    // Returns when all jobs are done or when `expire` returns. The results that arrive later are lost.
    func results<Value: Sendable>(of batch: Batch<Value>) async -> [Value] {
        defer {
            batch.timer.cancel()
            state.withLock { $0.waiting.removeAll { $0.batch == batch.id } }
        }
        var results: [Value] = []
        for await result in batch.stream {
            results.append(result)
            if results.count == batch.count { break }
        }
        return results
    }

    private func startJobs() {
        let ready = state.withLock { state -> [Job] in
            var ready: [Job] = []
            while state.running.count < limit,
                  let index = state.waiting.firstIndex(where: { !state.running.contains($0.pid) })
            {
                let job = state.waiting.remove(at: index)
                state.running.insert(job.pid)
                ready.append(job)
            }
            return ready
        }
        for job in ready {
            queue.async {
                job.run()
                self.state.withLock { _ = $0.running.remove(job.pid) }
                self.startJobs()
            }
        }
    }
}

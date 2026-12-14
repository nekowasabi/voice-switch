import Foundation
import os

/// Runs one recognition job beside the frame loop. Submitting returns at once, and a newer job supersedes the
/// pending one, so only the newest segment's result can be taken. A superseded result is dropped, not acted on.
public final class LatestRecognition<Value: Sendable>: @unchecked Sendable {
    private struct State {
        var seq = 0
        var task: Task<Void, Never>?
        var finished: Value?

        mutating func retire() -> Task<Void, Never>? {
            seq += 1
            finished = nil
            defer { task = nil }
            return task
        }
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    /// Called off the lock once the newest job's result can be taken, so a loop that takes it need not wait for its next tick.
    private let onSequence: @Sendable (Int) -> Void

    public init(onResult: (@Sendable () -> Void)? = nil) { onSequence = { _ in onResult?() } }
    public init(onSequence: @escaping @Sendable (Int) -> Void) { self.onSequence = onSequence }

    /// True while the newest job runs or its result has not been taken yet.
    public var pending: Bool { state.withLock { $0.task != nil || $0.finished != nil } }

    public func submit(_ job: @escaping @Sendable () async -> Value) {
        let previous = state.withLock { st in
            let previous = st.retire()
            let seq = st.seq
            st.task = Task {
                let value = await job()
                self.complete(seq: seq, value: value)
            }
            return previous
        }
        // Why: cancellation handlers can run synchronously and re-enter the slot.
        previous?.cancel()
    }

    public func cancel() {
        state.withLock { $0.retire() }?.cancel()
    }

    /// The newest job's result, handed over once. Nil while it runs, or after a newer job replaced it.
    public func take(sequence: Int? = nil) -> Value? {
        state.withLock { st in
            // Why: a queued notification can outlive its result. Leave the replacement for its own turn.
            if let sequence, sequence != st.seq { return nil }
            defer { st.finished = nil }
            return st.finished
        }
    }

    private func complete(seq: Int, value: Value) {
        let newest = state.withLock { st in
            guard st.seq == seq else { return false }
            st.task = nil
            st.finished = value
            return true
        }
        if newest { onSequence(seq) }
    }
}

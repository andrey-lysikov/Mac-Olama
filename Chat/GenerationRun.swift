//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import Foundation

// One owner of a single answer's lifecycle per chat.
// Replaces the four independent task maps (coordinator, service, manager, engine)
// with a single task and a single, guaranteed terminal event.
actor GenerationRun {
    enum State: Equatable {
        case running
        case finished
        case cancelled
        case failed(String)
    }

    let chatID: UUID
    private(set) var state: State = .running
    private var task: Task<Void, Never>?
    // The terminal event is emitted exactly once, whoever finishes the run.
    private var terminalEmitted = false

    init(chatID: UUID) {
        self.chatID = chatID
    }

    func install(_ task: Task<Void, Never>) {
        self.task = task
    }

    // Idempotent: a second Stop (list, swipe, panel) is a no-op.
    func cancel() {
        guard state == .running else { return }
        task?.cancel()
    }

    func markFinished() {
        state = .finished
    }

    func markCancelled() {
        if state == .running { state = .cancelled }
    }

    func markFailed(_ message: String) {
        if state == .running { state = .failed(message) }
    }

    // Emits the terminal event if the run's own body did not already do so.
    // Called from a defer, so it fires on normal exit, on error and on cancellation.
    func emitTerminalIfNeeded(continuation: AsyncStream<ConversationEvent>.Continuation) {
        guard !terminalEmitted else { return }
        terminalEmitted = true
        switch state {
        case .running, .finished:
            break  // .finished was already yielded by runGeneration
        case .cancelled:
            continuation.yield(.cancelled)
        case .failed(let message):
            continuation.yield(.failed(message))
        }
    }

    // Called by runGeneration right before it yields its own terminal event.
    func claimTerminal() -> Bool {
        guard !terminalEmitted else { return false }
        terminalEmitted = true
        return true
    }

    func wait() async {
        await task?.value
    }
}

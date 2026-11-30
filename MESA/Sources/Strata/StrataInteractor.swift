/*
 * Copyright 2026 Jason Jamieson
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

import Foundation
import os

/// Default timeout duration for `StrataInteractor.execute` (5 minutes).
public let strataInteractorDefaultTimeout: TimeInterval = 300

/// Optional protocol implemented by interactor parameter types that distinguish
/// user-initiated calls from background/ambient refreshes.
///
/// When ``isUserInitiated`` is `false`, ``StrataInteractor`` holds back ``StrataInteractor/inProgress``
/// for ``StrataInteractor/ambientLoadingDelay`` so brief background refreshes do not flash
/// a loading spinner.
public protocol StrataUserInitiatedParams: Sendable {
    var isUserInitiated: Bool { get }
}

/// Action decided under `StrataInteractor`'s lock when ambient work starts.
private enum AmbientAction: Sendable {
    case none
    case yieldImmediate(AsyncStream<Bool>.Continuation?)
    case startTimer(Duration, UUID)
}

// MARK: - StrataInteractor

/// Base class for one-shot business operations with built-in loading state.
/// Subclasses override `doWork(params:)` to implement business logic.
/// The `inProgress` state is automatically managed during execution.
open class StrataInteractor<P: Sendable, T: Sendable>: @unchecked Sendable {

    // MARK: - inProgress State

    /// Loading state, ambient delay timer, and stream continuation, kept under one lock.
    ///
    /// All fields must be updated together: publishing a transition means reading the
    /// continuation and timer state atomically so concurrent executions and timer firings
    /// cannot race each other or `onTermination`.
    private struct ProgressState: Sendable {
        /// Number of user-initiated `execute` calls currently running.
        var userCount: Int = 0
        /// Number of ambient/background `execute` calls currently running.
        var ambientCount: Int = 0
        /// The last loading state surfaced to ``inProgress`` / ``inProgressStream``.
        var reportedInProgress: Bool = false
        /// Pending ambient delay timer task, if any.
        var ambientTimer: Task<Void, Never>?
        /// Token identifying the active ambient timer so a cancelled timer can never
        /// clear a newer timer or flip ``reportedInProgress``.
        var ambientTimerToken: UUID?
        var continuation: AsyncStream<Bool>.Continuation?
    }

    private let progress = OSAllocatedUnfairLock<ProgressState>(initialState: ProgressState())

    /// How long to wait before reporting *ambient* work as in progress.
    ///
    /// Background refreshes that finish quickly should not flash a spinner. Work the user
    /// explicitly asked for is never delayed. Override to tune per interactor, or return
    /// `.zero` to report every load immediately.
    open var ambientLoadingDelay: Duration { .seconds(5) }

    /// The timeout applied by ``execute(params:timeout:userInitiated:)`` when the caller
    /// does not pass an explicit `timeout`. Override per interactor to customize.
    open var defaultTimeout: TimeInterval { Self.defaultTimeout }

    /// Current loading state (thread-safe).
    ///
    /// `true` immediately when user-initiated work is running, or after ``ambientLoadingDelay``
    /// has elapsed while ambient work remains in flight. Stays `true` until the last in-flight
    /// call completes.
    public var inProgress: Bool {
        progress.withLock { $0.reportedInProgress }
    }

    /// Stream for observing loading state changes.
    ///
    /// Emits the current value immediately upon subscription, then emits when reported loading
    /// state transitions between `false` and `true`. Created once, in `init`.
    ///
    /// - Important: `AsyncStream` is single-consumer. Only one `for await` loop should iterate
    ///   this stream. A second consumer on the same stream will receive no values. If you need
    ///   multiple observers, collect this stream once and fan out from the reducer.
    /// - Note: Buffering is `.bufferingNewest(1)` — a slow consumer sees the current state
    ///   rather than every transition, and an unconsumed stream cannot grow without bound.
    public let inProgressStream: AsyncStream<Bool>

    // MARK: - Initialization

    public init() {
        var builder: AsyncStream<Bool>.Continuation!
        // The build closure is non-escaping and runs synchronously, so `builder` is set
        // before the initializer returns.
        inProgressStream = AsyncStream<Bool>(bufferingPolicy: .bufferingNewest(1)) { continuation in
            builder = continuation
        }
        // Bind to a `let` before touching the lock: `withLock` takes a `@Sendable` closure, and
        // Swift 6 rejects capturing a mutable local in one.
        let continuation = builder!
        progress.withLock { $0.continuation = continuation }
        continuation.yield(false)
    }

    deinit {
        // Cancel any pending ambient delay timer and finish the stream so consumers terminate
        // instead of parking forever.
        let (timer, continuation) = progress.withLock { state -> (Task<Void, Never>?, AsyncStream<Bool>.Continuation?) in
            let timer = state.ambientTimer
            state.ambientTimer = nil
            state.ambientTimerToken = nil
            let cont = state.continuation
            state.continuation = nil
            return (timer, cont)
        }
        timer?.cancel()
        continuation?.finish()
    }

    /// Increments the active count for either user-initiated or ambient work.
    ///
    /// - User-initiated work cancels any pending ambient timer and reports `true` immediately.
    /// - Ambient work anchors a single timer on the transition from idle; overlapping ambient
    ///   calls do not restart the timer, so a steady trickle of refreshes still surfaces once
    ///   ``ambientLoadingDelay`` elapses.
    private func beginWork(userInitiated: Bool) {
        if userInitiated {
            let (timerToCancel, continuationToYield) = progress.withLock { state -> (Task<Void, Never>?, AsyncStream<Bool>.Continuation?) in
                state.userCount += 1
                let timer = state.ambientTimer
                state.ambientTimer = nil
                state.ambientTimerToken = nil
                if !state.reportedInProgress {
                    state.reportedInProgress = true
                    return (timer, state.continuation)
                }
                return (timer, nil)
            }
            timerToCancel?.cancel()
            // Yield outside the lock: a consumer reacting synchronously must not re-enter it.
            continuationToYield?.yield(true)
            return
        }

        let delay = ambientLoadingDelay
        let token = UUID()

        let action = progress.withLock { state -> AmbientAction in
            state.ambientCount += 1
            if state.reportedInProgress || state.ambientTimerToken != nil {
                // Either already showing loading, or an ambient timer is already anchored.
                return .none
            }
            if delay <= .zero {
                state.reportedInProgress = true
                return .yieldImmediate(state.continuation)
            }
            state.ambientTimerToken = token
            return .startTimer(delay, token)
        }

        switch action {
        case .none:
            break
        case .yieldImmediate(let continuation):
            continuation?.yield(true)
        case .startTimer(let delay, let token):
            let timerTask = Task { [weak self] in
                do {
                    try await Task.sleep(for: delay)
                } catch {
                    return
                }
                guard let self else { return }
                let continuation = self.progress.withLock { state -> AsyncStream<Bool>.Continuation? in
                    guard state.ambientTimerToken == token,
                          state.ambientCount > 0,
                          !state.reportedInProgress else {
                        return nil
                    }
                    state.ambientTimer = nil
                    state.ambientTimerToken = nil
                    state.reportedInProgress = true
                    return state.continuation
                }
                continuation?.yield(true)
            }
            // Store the task handle if the token is still current; otherwise cancel it
            // immediately (work already ended or user-initiated work superseded it).
            let shouldCancel = progress.withLock { state -> Bool in
                guard state.ambientTimerToken == token else { return true }
                state.ambientTimer = timerTask
                return false
            }
            if shouldCancel {
                timerTask.cancel()
            }
        }
    }

    /// Decrements the active count, publishing `false` once all in-flight calls finish.
    private func endWork(userInitiated: Bool) {
        let (timerToCancel, continuationToYield) = progress.withLock { state -> (Task<Void, Never>?, AsyncStream<Bool>.Continuation?) in
            if userInitiated {
                state.userCount = max(0, state.userCount - 1)
            } else {
                state.ambientCount = max(0, state.ambientCount - 1)
            }
            if state.userCount == 0 && state.ambientCount == 0 {
                let timer = state.ambientTimer
                state.ambientTimer = nil
                state.ambientTimerToken = nil
                if state.reportedInProgress {
                    state.reportedInProgress = false
                    return (timer, state.continuation)
                }
                return (timer, nil)
            }
            return (nil, nil)
        }
        timerToCancel?.cancel()
        continuationToYield?.yield(false)
    }

    // MARK: - Execution

    /// Override this method to implement business logic.
    /// Do NOT call this directly — use `execute(params:)`.
    open func doWork(params: P) async -> StrataResult<T> {
        fatalError("doWork(params:) must be overridden")
    }

    /// Default timeout for interactor execution (5 minutes).
    public static var defaultTimeout: TimeInterval { strataInteractorDefaultTimeout }

    /// Executes the interactor, automatically managing `inProgress` state.
    ///
    /// - Parameters:
    ///   - params: The input parameters.
    ///   - timeout: Maximum execution time. Defaults to this instance's ``defaultTimeout``.
    ///   - userInitiated: Whether this execution was initiated by the user. When `nil`,
    ///     reads ``StrataUserInitiatedParams/isUserInitiated`` if `params` conforms, otherwise `true`.
    /// - Returns: A `StrataResult` containing the result or a timeout/execution failure.
    ///
    /// - Important: The timeout is a **cancellation signal, not a hard deadline**. When it
    ///   fires, the `doWork` task is cancelled — but `execute` cannot return until that task
    ///   actually finishes, because it is a child task of the same group. `doWork`
    ///   implementations that ignore cooperative cancellation (a tight synchronous loop, a
    ///   blocking C call, a network request with no cancellation wiring) will therefore run past
    ///   the timeout and hold the caller. Check `Task.isCancelled` in long-running work.
    public final func execute(
        params: P,
        timeout: TimeInterval? = nil,
        userInitiated: Bool? = nil
    ) async -> StrataResult<T> {
        let effectiveTimeout = timeout ?? defaultTimeout
        let isUserInitiated = userInitiated ?? (params as? any StrataUserInitiatedParams)?.isUserInitiated ?? true

        beginWork(userInitiated: isUserInitiated)
        defer { endWork(userInitiated: isUserInitiated) }

        do {
            return try await withThrowingTaskGroup(of: StrataResult<T>?.self) { group in
                group.addTask {
                    await self.doWork(params: params)
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(effectiveTimeout))
                    return nil
                }

                for try await result in group {
                    group.cancelAll()
                    if let result = result {
                        return result
                    } else {
                        return .failure(StrataTimeoutException(duration: effectiveTimeout))
                    }
                }
                // Unreachable with two tasks — the loop always executes and
                // returns above. Required by the compiler for exhaustive coverage.
                return .failure(StrataTimeoutException(duration: effectiveTimeout))
            }
        } catch is CancellationError {
            return .failure(StrataCancellationException())
        } catch {
            return .failure(StrataExecutionException(error: error))
        }
    }

    /// Helper to bridge throws to StrataResult in doWork implementations.
    ///
    /// Delegates to ``strataRunCatching(_:)``, so `CancellationError` becomes
    /// `.failure(StrataCancellationException)`, `StrataException` is preserved as-is, and every
    /// other error is wrapped in `StrataExecutionException`. Nothing is re-thrown.
    public func executeCatching(params: P, block: (P) async throws -> T) async -> StrataResult<T> {
        await strataRunCatching { try await block(params) }
    }
}

// MARK: - Helper Functions

/// Wraps an async block in a `StrataResult`, catching any errors.
///
/// This function does not throw. `CancellationError` is mapped to
/// `.failure(StrataCancellationException)` so that cancellation is represented uniformly inside
/// `StrataResult` alongside every other failure — callers pattern-match one type instead of
/// mixing `try` with result handling.
public func strataRunCatching<T>(_ block: () async throws -> T) async -> StrataResult<T> {
    do {
        let result = try await block()
        return .success(result)
    } catch is CancellationError {
        return .failure(StrataCancellationException())
    } catch let error as any StrataException {
        return .failure(error)
    } catch {
        return .failure(StrataExecutionException(error: error))
    }
}

/// Wraps an unexpected (non-`StrataException`) error caught during interactor execution.
///
/// Stores a `Sendable` snapshot of the original error (its `localizedDescription`, type name,
/// and debug description) rather than the error itself, so the failure can cross isolation
/// boundaries inside a `StrataResult`.
public struct StrataExecutionException: StrataException {
    public let message: String
    public let underlyingErrorType: String
    public let underlyingErrorDescription: String

    public init(error: Error) {
        self.message = error.localizedDescription
        self.underlyingErrorType = String(describing: type(of: error))
        self.underlyingErrorDescription = String(describing: error)
    }
}

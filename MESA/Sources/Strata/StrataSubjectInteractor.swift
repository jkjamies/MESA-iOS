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

/// Base class for interactors that produce a continuous stream of data.
///
/// Subclass this for observation-style use cases (e.g. watching a database query).
/// Override ``createObservable(params:)`` to define how input parameters map to an output stream.
///
/// ```swift
/// final class ObserveLastValueUseCase: StrataSubjectInteractor<Void, Int?> {
///     override func createObservable(params: Void) -> AsyncStream<Int?> {
///         repository.observeLastValue()
///     }
/// }
///
/// // In the store:
/// collect(observeLastValue.stream) { [weak self] value in
///     self?.update { $0.lastSaved = value }
/// }
/// observeLastValue(())   // trigger
/// ```
///
/// - Note: ``createObservable(params:)`` is the method you *override*, never the one you call.
///   Trigger with ``callAsFunction(_:)`` and consume ``stream``; calling `createObservable`
///   directly bypasses re-trigger cancellation and the ``value`` cache.
/// - Note: The ``value`` property provides thread-safe synchronous access to the latest emitted value.
open class StrataSubjectInteractor<P: Sendable, T: Sendable>: @unchecked Sendable {

    private enum Command: Sendable {
        case start(P)
        case stop
    }

    private struct DriverState: Sendable {
        var driverTask: Task<Void, Never>?
        var innerTask: Task<Void, Never>?
        var isActive: Bool = false
    }

    private struct ValueState: Sendable {
        var value: T? = nil
        var hasEmitted: Bool = false
    }

    private let commandContinuation: AsyncStream<Command>.Continuation

    /// Downstream consumers of ``stream``. Broadcast, so every consumer sees every emission.
    private let subscribers = ContinuationRegistry<T>()

    /// Long-lived driver task, active inner stream task, and active flag under one lock.
    private let driverState = OSAllocatedUnfairLock<DriverState>(initialState: DriverState())

    /// Latest emitted value and whether any emission has occurred (supports optional `T`).
    private let _value = OSAllocatedUnfairLock<ValueState>(initialState: ValueState())

    /// Whether consecutive equal values are filtered out of ``stream``.
    ///
    /// Defaults to `false`: a repeat emission often signals a real event (e.g. a completed
    /// refresh). Override to `true` when `T` conforms to `Equatable` and consumers only care
    /// about distinct values.
    open var distinctValues: Bool { false }

    /// The latest value emitted by the stream (thread-safe, read-only externally).
    public private(set) var value: T? {
        get { _value.withLock { $0.value } }
        set {
            _value.withLock {
                $0.value = newValue
                $0.hasEmitted = true
            }
        }
    }

    /// `true` after ``callAsFunction(_:)`` has been called and before ``stop()`` tears down
    /// the active subscription.
    public var isActive: Bool {
        driverState.withLock { $0.isActive }
    }

    public init() {
        var continuation: AsyncStream<Command>.Continuation!
        // Only the most recent command matters — a new start or stop cancels any previous
        // inner stream anyway — so buffering one keeps an idle interactor bounded.
        let commands = AsyncStream<Command>(bufferingPolicy: .bufferingNewest(1)) { cont in
            continuation = cont
        }
        self.commandContinuation = continuation

        // Every stored property is initialized, so `self` may now be captured. Weakly: the
        // driver must not keep the interactor alive.
        let task = Task { [weak self] in
            for await command in commands {
                guard let self else { break }
                let previousInner = self.driverState.withLock { state -> Task<Void, Never>? in
                    let prev = state.innerTask
                    state.innerTask = nil
                    return prev
                }
                previousInner?.cancel()

                switch command {
                case .stop:
                    break
                case .start(let param):
                    let inner = Task { [weak self] in
                        guard let self else { return }
                        for await output in self.createObservable(params: param) {
                            if Task.isCancelled { break }
                            let deduplicate = self.distinctValues
                            let shouldEmit = self._value.withLock { state -> Bool in
                                if deduplicate,
                                   state.hasEmitted,
                                   let previous = state.value,
                                   Self.areEqual(previous, output) {
                                    return false
                                }
                                state.value = output
                                state.hasEmitted = true
                                return true
                            }
                            if shouldEmit {
                                self.subscribers.yield(output)
                            }
                        }
                    }
                    let shouldCancel = self.driverState.withLock { state -> Bool in
                        guard state.isActive else { return true }
                        state.innerTask = inner
                        return false
                    }
                    if shouldCancel {
                        inner.cancel()
                    }
                }
            }
            if let self {
                let remaining = self.driverState.withLock { state -> Task<Void, Never>? in
                    let prev = state.innerTask
                    state.innerTask = nil
                    return prev
                }
                remaining?.cancel()
            }
        }
        driverState.withLock { $0.driverTask = task }
    }

    deinit {
        // Ends the driver loop and cancels both driver and inner tasks immediately.
        commandContinuation.finish()
        let (driver, inner) = driverState.withLock { state -> (Task<Void, Never>?, Task<Void, Never>?) in
            state.isActive = false
            let d = state.driverTask
            let i = state.innerTask
            state.driverTask = nil
            state.innerTask = nil
            return (d, i)
        }
        inner?.cancel()
        driver?.cancel()
        // `subscribers` finishes its continuations in its own deinit, so consumers terminate.
    }

    /// Triggers the stream with new parameters.
    ///
    /// Cancels any in-flight inner stream from a previous trigger before starting the new one.
    ///
    /// - Parameter params: The input to pass to ``createObservable(params:)``.
    public func callAsFunction(_ params: P) {
        driverState.withLock { $0.isActive = true }
        commandContinuation.yield(.start(params))
    }

    /// Cancels the active inner subscription and returns to idle.
    ///
    /// Existing ``stream`` subscriptions remain open and resume receiving values if
    /// ``callAsFunction(_:)`` is called again later.
    public func stop() {
        let inner = driverState.withLock { state -> Task<Void, Never>? in
            state.isActive = false
            let current = state.innerTask
            state.innerTask = nil
            return current
        }
        inner?.cancel()
        commandContinuation.yield(.stop)
    }

    /// The output stream that yields values from ``createObservable(params:)``.
    ///
    /// Each access opens an independent subscription; **all subscriptions receive every
    /// emission**. Subscriptions end when the consumer stops iterating, or when this
    /// interactor deallocates.
    ///
    /// - Note: Emissions are not replayed. A consumer that subscribes after a value has
    ///   already been produced sees the next one; read ``value`` for the current cache.
    /// - Note: Buffering is `.bufferingNewest(16)` per subscription, so one slow consumer
    ///   cannot grow memory without bound or stall the others.
    public var stream: AsyncStream<T> {
        let registry = subscribers
        return AsyncStream<T>(bufferingPolicy: .bufferingNewest(16)) { continuation in
            let id = registry.register(continuation)
            // Weak: the registry holds the continuation, and the continuation holds this
            // closure. A strong capture here would be a cycle, keeping the registry — and so
            // the stream — alive after the interactor is gone.
            continuation.onTermination = { [weak registry] _ in
                registry?.unregister(id)
            }
        }
    }

    /// Override to define how input parameters produce an output stream.
    ///
    /// - Parameter params: The input parameters provided via ``callAsFunction(_:)``.
    /// - Returns: An `AsyncStream` of output values to forward to subscribers.
    open func createObservable(params: P) -> AsyncStream<T> {
        fatalError("createObservable(params:) must be implemented")
    }

    /// Compares two `T` values using existential opening when `T` conforms to `Equatable`.
    private static func areEqual(_ lhs: T, _ rhs: T) -> Bool {
        func open<E: Equatable>(_ a: E, _ b: Any) -> Bool {
            guard let b = b as? E else { return false }
            return a == b
        }
        guard let eqLhs = lhs as? any Equatable else { return false }
        return open(eqLhs, rhs)
    }
}

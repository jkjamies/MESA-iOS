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
import Testing
@testable import Strata

// MARK: - Helpers

private struct RefreshParams: StrataUserInitiatedParams {
    let duration: Duration
    let isUserInitiated: Bool
}

private final class AmbientTestInteractor: StrataInteractor<RefreshParams, String>, @unchecked Sendable {
    private let _delay: Duration
    private let _timeout: TimeInterval

    init(
        ambientDelay: Duration = .milliseconds(150),
        timeout: TimeInterval = strataInteractorDefaultTimeout
    ) {
        self._delay = ambientDelay
        self._timeout = timeout
        super.init()
    }

    override var ambientLoadingDelay: Duration { _delay }
    override var defaultTimeout: TimeInterval { _timeout }

    override func doWork(params: RefreshParams) async -> StrataResult<String> {
        do {
            try await Task.sleep(for: params.duration)
            return .success("done")
        } catch {
            return .failure(StrataCancellationException())
        }
    }
}

private final class ControllableSubjectInteractor<T: Sendable>: StrataSubjectInteractor<Int, T>, @unchecked Sendable {
    private struct StreamState: Sendable {
        var continuations: [UUID: AsyncStream<T>.Continuation] = [:]
        var cancelledCount: Int = 0
    }

    private let _distinct: Bool
    private let state = OSAllocatedUnfairLock<StreamState>(initialState: StreamState())

    init(distinctValues: Bool = false) {
        self._distinct = distinctValues
        super.init()
    }

    override var distinctValues: Bool { _distinct }

    var cancelledCount: Int {
        state.withLock { $0.cancelledCount }
    }

    func emit(_ value: T) {
        let active = state.withLock { Array($0.continuations.values) }
        for cont in active {
            cont.yield(value)
        }
    }

    override func createObservable(params: Int) -> AsyncStream<T> {
        AsyncStream<T> { continuation in
            let id = UUID()
            state.withLock { $0.continuations[id] = continuation }
            continuation.onTermination = { [weak self] _ in
                self?.state.withLock { state in
                    state.continuations.removeValue(forKey: id)
                    state.cancelledCount += 1
                }
            }
        }
    }
}

// MARK: - StrataInteractor Ambient Loading & Default Timeout

@Suite("StrataInteractor ambient loading and default timeout")
struct StrataInteractorAmbientLoadingTests {

    @Test("fast ambient work finishes before ambientLoadingDelay without surfacing inProgress")
    func fastAmbientWorkDoesNotFlashSpinner() async {
        let interactor = AmbientTestInteractor(ambientDelay: .milliseconds(250))

        let result = await interactor.execute(
            params: RefreshParams(duration: .milliseconds(30), isUserInitiated: false)
        )

        #expect(result.getOrNull() == "done")
        #expect(!interactor.inProgress)
    }

    @Test("slow ambient work surfaces inProgress once ambientLoadingDelay elapses and clears on finish")
    func slowAmbientWorkSurfacesAfterDelay() async {
        let interactor = AmbientTestInteractor(ambientDelay: .milliseconds(60))

        let task = Task {
            await interactor.execute(
                params: RefreshParams(duration: .milliseconds(250), isUserInitiated: false)
            )
        }

        // Still before the 60ms ambient delay.
        try? await Task.sleep(for: .milliseconds(15))
        #expect(!interactor.inProgress)

        // Past the 60ms ambient delay while work is still running.
        try? await Task.sleep(for: .milliseconds(100))
        #expect(interactor.inProgress)

        let result = await task.value
        #expect(result.getOrNull() == "done")
        #expect(!interactor.inProgress)
    }

    @Test("overlapping ambient calls anchor the delay rather than restarting it")
    func overlappingAmbientCallsDoNotRestartTimer() async {
        let interactor = AmbientTestInteractor(ambientDelay: .milliseconds(100))

        let first = Task {
            await interactor.execute(
                params: RefreshParams(duration: .milliseconds(250), isUserInitiated: false)
            )
        }
        try? await Task.sleep(for: .milliseconds(50))
        // Start a second ambient call halfway through the delay.
        let second = Task {
            await interactor.execute(
                params: RefreshParams(duration: .milliseconds(250), isUserInitiated: false)
            )
        }

        // 80ms later (130ms total from `first`, only 80ms from `second`):
        // if the timer had restarted on `second`, `inProgress` would still be false.
        try? await Task.sleep(for: .milliseconds(80))
        #expect(interactor.inProgress)

        _ = await first.value
        _ = await second.value
        #expect(!interactor.inProgress)
    }

    @Test("user-initiated work during an ambient delay reports inProgress immediately")
    func userInitiatedPreemptsAmbientDelay() async {
        let interactor = AmbientTestInteractor(ambientDelay: .seconds(5))

        let ambient = Task {
            await interactor.execute(
                params: RefreshParams(duration: .milliseconds(180), isUserInitiated: false)
            )
        }
        try? await Task.sleep(for: .milliseconds(25))
        #expect(!interactor.inProgress)

        let user = Task {
            await interactor.execute(
                params: RefreshParams(duration: .milliseconds(120), isUserInitiated: true)
            )
        }
        try? await Task.sleep(for: .milliseconds(25))
        #expect(interactor.inProgress)

        _ = await user.value
        _ = await ambient.value
        #expect(!interactor.inProgress)
    }

    @Test("ambientLoadingDelay of zero reports ambient work immediately")
    func zeroAmbientDelayReportsImmediately() async {
        let interactor = AmbientTestInteractor(ambientDelay: .zero)

        let task = Task {
            await interactor.execute(
                params: RefreshParams(duration: .milliseconds(120), isUserInitiated: false)
            )
        }
        try? await Task.sleep(for: .milliseconds(20))
        #expect(interactor.inProgress)

        _ = await task.value
        #expect(!interactor.inProgress)
    }

    @Test("overridable defaultTimeout applies when caller omits timeout")
    func perInteractorDefaultTimeout() async {
        let interactor = AmbientTestInteractor(ambientDelay: .zero, timeout: 0.05)

        let result = await interactor.execute(
            params: RefreshParams(duration: .seconds(2), isUserInitiated: true)
        )

        if case .failure(let error) = result {
            #expect(error is StrataTimeoutException)
        } else {
            Issue.record("Expected timeout failure, got \(result)")
        }
    }
}

// MARK: - StrataSubjectInteractor stop, isActive, distinctValues

@Suite("StrataSubjectInteractor stop, isActive, and distinctValues")
struct StrataSubjectInteractorLifecycleTests {

    @Test("isActive tracks start and stop transitions")
    func isActiveTracksLifecycle() async {
        let subject = ControllableSubjectInteractor<Int>()

        #expect(!subject.isActive)

        subject(1)
        #expect(subject.isActive)

        subject.stop()
        #expect(!subject.isActive)
    }

    @Test("stop cancels active observable and callAsFunction resumes on existing stream")
    func stopCancelsAndCanRestart() async {
        let subject = ControllableSubjectInteractor<Int>()
        var iterator = subject.stream.makeAsyncIterator()

        subject(1)
        try? await Task.sleep(for: .milliseconds(30))
        subject.emit(10)
        let first = await iterator.next()
        #expect(first == 10)

        subject.stop()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(subject.cancelledCount >= 1)
        #expect(!subject.isActive)

        // Restarting delivers new values to the same downstream subscription.
        subject(2)
        try? await Task.sleep(for: .milliseconds(30))
        subject.emit(20)
        let second = await iterator.next()
        #expect(second == 20)
        #expect(subject.isActive)
    }

    @Test("distinctValues defaults to false and forwards repeat emissions")
    func distinctValuesDefaultForwardsRepeats() async {
        let subject = ControllableSubjectInteractor<Int>(distinctValues: false)
        var iterator = subject.stream.makeAsyncIterator()

        subject(1)
        try? await Task.sleep(for: .milliseconds(30))

        subject.emit(5)
        subject.emit(5)

        let a = await iterator.next()
        let b = await iterator.next()
        #expect(a == 5)
        #expect(b == 5)
    }

    @Test("distinctValues true suppresses consecutive equal emissions including optional nil")
    func distinctValuesSuppressesConsecutiveDuplicates() async {
        let subject = ControllableSubjectInteractor<Int?>(distinctValues: true)
        var iterator = subject.stream.makeAsyncIterator()

        subject(1)
        try? await Task.sleep(for: .milliseconds(30))

        subject.emit(nil)
        subject.emit(nil)
        subject.emit(1)
        subject.emit(1)
        subject.emit(2)

        let first = await iterator.next()
        let second = await iterator.next()
        let third = await iterator.next()

        #expect(first == .some(nil))
        #expect(second == .some(1))
        #expect(third == .some(2))
    }
}

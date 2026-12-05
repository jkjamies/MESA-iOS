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

import Observation
import SwiftUI
import Trapezio
import os

/// A lightweight SwiftUI host that owns a `NavigationStack` and a library-managed `TrapezioNavigator`.
///
/// You provide:
/// - A root `TrapezioScreen`
/// - A builder that can render any `TrapezioScreen` using your factories/DI
///
/// Features can request navigation by calling `navigator.goTo(...)` / `dismiss()`.
public struct TrapezioNavigationHost: View {

    /// Receives custom navigation/dismissal requests for legacy interop.
    public typealias InteropHandler = (_ event: TrapezioInteropEvent) -> Void

    @State private var navigator: TrapezioStackNavigator

    private let builder: @MainActor (any TrapezioScreen, any TrapezioNavigator, any TrapezioInterop) -> AnyView
    private let deepLinkRouter: TrapezioDeepLinkRouter?
    private let onUnmatchedDeepLink: (@MainActor (URL) -> Void)?

    /// - Parameters:
    ///   - root: Root screen for the navigation stack.
    ///   - onInterop: Called when a feature emits a custom interop event.
    ///   - deepLinkRouter: Optional router invoked via `.onOpenURL` to resolve incoming deep links.
    ///   - onUnmatchedDeepLink: Optional callback invoked when `deepLinkRouter` does not match an incoming URL.
    ///   - builder: Renders a screen into a view. The provided navigator is owned by this host.
    public init<Content: View>(
        root: any TrapezioScreen,
        onInterop: InteropHandler? = nil,
        deepLinkRouter: TrapezioDeepLinkRouter? = nil,
        onUnmatchedDeepLink: (@MainActor (URL) -> Void)? = nil,
        @ViewBuilder builder:
            @escaping @MainActor (
                _ screen: any TrapezioScreen,
                _ navigator: any TrapezioNavigator,
                _ interop: any TrapezioInterop
            ) -> Content
    ) {
        _navigator = State(wrappedValue: TrapezioStackNavigator(root: root, onInterop: onInterop))
        self.deepLinkRouter = deepLinkRouter
        self.onUnmatchedDeepLink = onUnmatchedDeepLink
        self.builder = {
            (screen: any TrapezioScreen, navigator: any TrapezioNavigator, interop: any TrapezioInterop) -> AnyView in
            AnyView(builder(screen, navigator, interop))
        }
    }

    /// Creates a navigation host that resolves screens through a ``TrapezioRegistry``.
    ///
    /// - Parameters:
    ///   - root: Root screen for the navigation stack.
    ///   - registry: Registry mapping concrete screen types to their view factories.
    ///   - onInterop: Called when a feature emits a custom interop event.
    ///   - deepLinkRouter: Optional router invoked via `.onOpenURL` to resolve incoming deep links.
    ///   - onUnmatchedDeepLink: Optional callback invoked when `deepLinkRouter` does not match an incoming URL.
    public init(
        root: any TrapezioScreen,
        registry: TrapezioRegistry,
        onInterop: InteropHandler? = nil,
        deepLinkRouter: TrapezioDeepLinkRouter? = nil,
        onUnmatchedDeepLink: (@MainActor (URL) -> Void)? = nil
    ) {
        _navigator = State(wrappedValue: TrapezioStackNavigator(root: root, onInterop: onInterop))
        self.deepLinkRouter = deepLinkRouter
        self.onUnmatchedDeepLink = onUnmatchedDeepLink
        self.builder = { screen, navigator, interop in
            registry.view(for: screen, navigator: navigator, interop: interop)
        }
    }

    public var body: some View {
        NavigationStack(path: $navigator.path) {
            rootView
                .navigationDestination(for: TrapezioAnyScreen.self) { anyScreen in
                    builder(anyScreen.base, navigator, navigator.interop)
                }
        }
        .onOpenURL { url in
            guard let deepLinkRouter else { return }
            if !deepLinkRouter.handle(url, navigator: navigator) {
                onUnmatchedDeepLink?(url)
            }
        }
    }

    private var rootView: some View {
        builder(navigator.rootEntry.base, navigator, navigator.interop)
            .id(navigator.rootEntry.id)
    }
}

/// Type-erased `TrapezioScreen` wrapper used as a `NavigationStack` path element.
internal struct TrapezioAnyScreen: Hashable {
    public let id: UUID
    public let base: any TrapezioScreen

    public init(_ base: any TrapezioScreen, id: UUID = UUID()) {
        self.id = id
        self.base = base
    }

    public static func == (lhs: TrapezioAnyScreen, rhs: TrapezioAnyScreen) -> Bool {
        lhs.id == rhs.id
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

private let logger = Logger(subsystem: "Trapezio", category: "Navigation")

/// A library-owned navigator that drives a `NavigationStack` by mutating its path.
@MainActor
@Observable
internal final class TrapezioStackNavigator: TrapezioNavigator {

    internal var path: [TrapezioAnyScreen] = [] {
        didSet {
            pruneResultsForRemovedEntries()
        }
    }

    internal private(set) var rootEntry: TrapezioAnyScreen

    internal var root: (any TrapezioScreen)? {
        rootEntry.base
    }

    @ObservationIgnored
    internal let interop: any TrapezioInterop

    /// Pending navigation results keyed first by the receiving backstack entry's UUID, then by
    /// the caller-supplied result key.
    ///
    /// Scoping by entry ensures two features using the same key cannot collide, two visits to
    /// the same screen type do not share results, and unconsumed results are automatically
    /// discarded when their entry leaves the stack (including on native swipe-back gestures).
    ///
    /// Not observed: results are consumed imperatively from lifecycle callbacks, never read
    /// during `body`.
    @ObservationIgnored
    private var resultsByEntry: [UUID: [String: any TrapezioNavigationResult]] = [:]

    /// The identity of the currently visible top entry (either the top of `path` or `rootEntry`).
    private var currentEntryId: UUID {
        path.last?.id ?? rootEntry.id
    }

    internal init(root: any TrapezioScreen, onInterop: TrapezioNavigationHost.InteropHandler?) {
        self.rootEntry = TrapezioAnyScreen(root)
        self.interop = ClosureTrapezioInterop { event in
            onInterop?(event)
        }
    }

    internal func goTo(_ screen: any TrapezioScreen) {
        // Guard against the double-tap duplicate push, including when at root.
        // `TrapezioAnyScreen` hashes on a per-entry UUID so the same route can legitimately
        // appear at several depths, which means the path itself cannot dedupe. Comparing
        // against the current top screen (or root when the path is empty) is enough: two taps
        // land back-to-back, while a genuine re-entry always has another screen in between.
        let topScreen = path.last?.base ?? rootEntry.base
        if AnyHashable(topScreen) == AnyHashable(screen) {
            logger.debug("goTo ignored — screen is already on top of the stack.")
            return
        }
        path.append(TrapezioAnyScreen(screen))
    }

    internal func setStack(_ screens: [any TrapezioScreen]) {
        guard let newRoot = screens.first else { return }
        if AnyHashable(rootEntry.base) != AnyHashable(newRoot) {
            rootEntry = TrapezioAnyScreen(newRoot)
        }
        path = screens.dropFirst().map { TrapezioAnyScreen($0) }
    }

    internal func dismiss() {
        guard !path.isEmpty else { return }
        _ = path.popLast()
    }

    internal func dismissToRoot() {
        path.removeAll()
        clearResults()
    }

    internal func dismissTo(_ screen: any TrapezioScreen) {
        // Find the last occurrence of the screen in the path to pop back to the most recent instance.
        // Use AnyHashable for proper Equatable comparison (hashValue alone risks collisions).
        let target = AnyHashable(screen)
        if let index = path.lastIndex(where: { AnyHashable($0.base) == target }) {
            // Keep everything up to (and including) the target index.
            let newPath = Array(path.prefix(through: index))

            if newPath.count < path.count {
                path = newPath
            }
        } else if AnyHashable(rootEntry.base) == target {
            path.removeAll()
        } else {
            // Dynamic descriptions default to `.private` in OSLog, keeping route parameters redacted.
            logger.warning("dismissTo(\(String(describing: screen))) failed — screen not found in stack.")
        }
    }

    internal func popWithResult<R: TrapezioNavigationResult>(key: String, result: R) {
        // Only publish the result if there is a screen below to receive it. Storing a result
        // when already at root would strand it because `dismiss()` is a no-op there.
        guard !path.isEmpty else {
            logger.debug("popWithResult ignored — already at root.")
            return
        }
        let targetEntryId = path.count >= 2 ? path[path.count - 2].id : rootEntry.id
        resultsByEntry[targetEntryId, default: [:]][key] = result
        dismiss()
    }

    internal func consumeResult(forKey key: String) -> (any TrapezioNavigationResult)? {
        guard var forEntry = resultsByEntry[currentEntryId],
            let raw = forEntry.removeValue(forKey: key)
        else { return nil }
        if forEntry.isEmpty {
            resultsByEntry.removeValue(forKey: currentEntryId)
        } else {
            resultsByEntry[currentEntryId] = forEntry
        }
        return raw
    }

    internal func consumeResult<R: TrapezioNavigationResult>(forKey key: String, as type: R.Type) -> R? {
        guard var forEntry = resultsByEntry[currentEntryId],
            let raw = forEntry.removeValue(forKey: key)
        else { return nil }
        if let typed = raw as? R {
            if forEntry.isEmpty {
                resultsByEntry.removeValue(forKey: currentEntryId)
            } else {
                resultsByEntry[currentEntryId] = forEntry
            }
            return typed
        }
        // Type mismatch — leave the stored entry untouched so a call with the right type succeeds.
        // Dynamic descriptions default to `.private` in OSLog.
        let expectedType = String(describing: R.self)
        let actualType = String(describing: Swift.type(of: raw))
        logger.warning("consumeResult(forKey: \(key)) type mismatch: expected \(expectedType), got \(actualType)")
        return nil
    }

    internal func clearResults() {
        resultsByEntry.removeAll()
    }

    /// Discards pending results addressed to entries that are no longer on the stack.
    private func pruneResultsForRemovedEntries() {
        guard !resultsByEntry.isEmpty else { return }
        var validIds = Set(path.map(\.id))
        validIds.insert(rootEntry.id)
        resultsByEntry = resultsByEntry.filter { validIds.contains($0.key) }
    }
}

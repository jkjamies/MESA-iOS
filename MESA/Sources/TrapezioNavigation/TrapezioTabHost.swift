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

private let tabLogger = Logger(subsystem: "Trapezio", category: "Tabs")

/// Identifies a top-level tab hosted by ``TrapezioTabHost``.
///
/// Each tab owns an isolated, lazily initialized navigation stack and modal overlay host.
public protocol TrapezioTab: Hashable, CaseIterable, Identifiable, Sendable {
    /// The root screen rendered when this tab is first visited or popped to root.
    var rootScreen: any TrapezioScreen { get }
}

extension TrapezioTab {
    public var id: Self { self }
}

/// Coordinates tab selection, lazy per-tab navigation stacks, reselect-to-root behavior, and
/// cross-tab deep link routing for ``TrapezioTabHost``.
///
/// Store this coordinator in `@State` (or a long-lived app container) so its per-tab stacks
/// survive SwiftUI view re-evaluations. Each tab's navigation stack is created lazily on first
/// visit and stored outside observation tracking so pushing or presenting inside one tab never
/// invalidates sibling tabs.
@MainActor
@Observable
public final class TrapezioTabCoordinator<Tab: TrapezioTab> {

    /// The currently active tab. Use ``select(_:)`` to switch tabs so lazy initialization and
    /// reselect-to-root invariants stay intact.
    public private(set) var selectedTab: Tab

    /// Tracks which tabs have been visited so unvisited tabs stay unmounted until first selection.
    internal private(set) var visitedTabs: Set<Tab>

    /// When `true` (default), re-selecting the currently active tab via ``select(_:)`` pops its
    /// stack to root.
    ///
    /// - Note: Stock SwiftUI `TabView` delegates tab-bar taps to the platform control. On iOS,
    ///   `UITabBarController` pops the active `NavigationStack` on re-tap natively even when this
    ///   flag is `false`. On macOS (and iPadOS floating tab bars), `TabView` may not invoke the
    ///   selection binding setter when re-selecting the active tab; calling ``select(_:)``
    ///   programmatically always honors this flag.
    @ObservationIgnored
    public let popToRootOnReselect: Bool

    @ObservationIgnored
    private let onInterop: TrapezioNavigationHost.InteropHandler?

    @ObservationIgnored
    private var navigators: [Tab: TrapezioStackNavigator] = [:]

    /// Creates a tab coordinator starting on `initialTab`.
    ///
    /// - Parameters:
    ///   - initialTab: The initially selected tab.
    ///   - popToRootOnReselect: When `true` (default), tapping the already-selected tab pops it to root.
    ///   - onInterop: Optional interop handler forwarded to every tab's navigation stack.
    public init(
        initialTab: Tab,
        popToRootOnReselect: Bool = true,
        onInterop: TrapezioNavigationHost.InteropHandler? = nil
    ) {
        self.selectedTab = initialTab
        self.visitedTabs = [initialTab]
        self.popToRootOnReselect = popToRootOnReselect
        self.onInterop = onInterop
    }

    /// Selects `tab`. If `tab` is already active and ``popToRootOnReselect`` is `true`, pops
    /// that tab's stack (and any active overlay) back to its root screen.
    public func select(_ tab: Tab) {
        if tab == selectedTab {
            if popToRootOnReselect {
                stackNavigator(for: tab).dismissToRoot()
            }
            return
        }
        visitedTabs.insert(tab)
        selectedTab = tab
    }

    /// Returns the ``TrapezioNavigator`` for `tab`, initializing its stack lazily if needed.
    public func navigator(for tab: Tab) -> any TrapezioNavigator {
        stackNavigator(for: tab)
    }

    /// Returns `true` if `tab` has been visited and its navigation stack has been instantiated.
    public func hasVisited(_ tab: Tab) -> Bool {
        visitedTabs.contains(tab)
    }

    /// Applies `target` to the appropriate tab (switching tabs for `.tab` targets) and returns
    /// `true` when navigation state was updated.
    ///
    /// Validates the resolved tab and nested target before mutating selection so invalid targets
    /// (such as an unrecognized tab type or an empty `.stack([])`) leave selection unchanged.
    @discardableResult
    public func handle(_ target: TrapezioDeepLinkTarget) -> Bool {
        guard let resolved = resolveTabTarget(target) else {
            return false
        }

        let targetTab = resolved.tab ?? selectedTab
        let wasVisited = visitedTabs.contains(targetTab)

        if let explicitTab = resolved.tab {
            visitedTabs.insert(explicitTab)
            selectedTab = explicitTab
        }

        guard let leafTarget = resolved.leaf else {
            return true
        }

        let nav = stackNavigator(for: targetTab)
        if !wasVisited,
            case .overlay(let screen, let style, let withNavigationStack) = leafTarget
        {
            // Defer overlay presentation by one main-actor turn so SwiftUI mounts the newly
            // visited tab's NavigationStack into the window hierarchy before presenting.
            nav.scheduleDeferredOverlay(
                screen,
                style: style,
                withNavigationStack: withNavigationStack
            )
            return true
        }
        return applyDeepLinkTarget(leafTarget, to: nav)
    }

    /// Resolves `url` using `router` and applies the resulting target to this tab coordinator.
    @discardableResult
    public func handle(_ url: URL, using router: TrapezioDeepLinkRouter) -> Bool {
        guard let target = router.resolve(url) else {
            tabLogger.debug("Incoming deep link did not match any registered route.")
            return false
        }
        return handle(target)
    }

    internal func stackNavigator(for tab: Tab) -> TrapezioStackNavigator {
        if let existing = navigators[tab] {
            return existing
        }
        let created = TrapezioStackNavigator(root: tab.rootScreen, onInterop: onInterop)
        navigators[tab] = created
        return created
    }

    private func resolveTabTarget(
        _ target: TrapezioDeepLinkTarget
    ) -> (tab: Tab?, leaf: TrapezioDeepLinkTarget?)? {
        var resolvedTab: Tab?
        var current: TrapezioDeepLinkTarget? = target

        while let active = current {
            switch active {
            case .tab(let rawTab, let nestedTarget):
                guard let tab = rawTab as? Tab else {
                    tabLogger.warning("Deep link targeted an unrecognized tab type.")
                    return nil
                }
                resolvedTab = tab
                current = nestedTarget
            case .stack(let screens, _):
                guard !screens.isEmpty else { return nil }
                return (tab: resolvedTab, leaf: active)
            case .overlay:
                return (tab: resolvedTab, leaf: active)
            }
        }

        return resolvedTab != nil ? (tab: resolvedTab, leaf: nil) : nil
    }
}

/// A SwiftUI tab shell that hosts an independent, lazily initialized ``TrapezioNavigationHost``
/// (`NavigationStack` + modal overlays) per tab inside a `TabView`.
///
/// Each tab owns a sibling `NavigationStack` (never nested stacks) so switching tabs preserves
/// every tab's independent history and overlays without cross-tab invalidation.
///
/// Own the ``TrapezioTabCoordinator`` in `@State` (or an app-scoped container) and pass it into
/// this view so tab state persists across view re-evaluations.
public struct TrapezioTabHost<Tab: TrapezioTab, TabItem: View>: View {

    private let coordinator: TrapezioTabCoordinator<Tab>
    private let tabs: [Tab]
    private let builder: TrapezioScreenViewBuilder
    private let deepLinkRouter: TrapezioDeepLinkRouter?
    private let onUnmatchedDeepLink: (@MainActor (URL) -> Void)?
    private let tabItem: @MainActor (Tab) -> TabItem

    /// Creates a tab host backed by a ``TrapezioRegistry``.
    ///
    /// - Parameters:
    ///   - coordinator: Tab coordinator owning selection and lazy per-tab navigators.
    ///   - tabs: Ordered tabs to render. Defaults to `Array(Tab.allCases)`.
    ///   - registry: Registry mapping concrete screen types to their view factories.
    ///   - deepLinkRouter: Optional router invoked via `.onOpenURL` to resolve incoming deep links.
    ///   - onUnmatchedDeepLink: Optional callback invoked when `deepLinkRouter` does not match a URL.
    ///   - tabItem: Builds the SwiftUI `.tabItem` label for each tab.
    public init(
        coordinator: TrapezioTabCoordinator<Tab>,
        tabs: [Tab] = Array(Tab.allCases),
        registry: TrapezioRegistry,
        deepLinkRouter: TrapezioDeepLinkRouter? = nil,
        onUnmatchedDeepLink: (@MainActor (URL) -> Void)? = nil,
        @ViewBuilder tabItem: @escaping @MainActor (Tab) -> TabItem
    ) {
        self.coordinator = coordinator
        self.tabs = tabs
        self.builder = { screen, navigator, interop in
            registry.view(for: screen, navigator: navigator, interop: interop)
        }
        self.deepLinkRouter = deepLinkRouter
        self.onUnmatchedDeepLink = onUnmatchedDeepLink
        self.tabItem = tabItem
    }

    /// Creates a tab host backed by a screen view builder closure.
    public init<Content: View>(
        coordinator: TrapezioTabCoordinator<Tab>,
        tabs: [Tab] = Array(Tab.allCases),
        deepLinkRouter: TrapezioDeepLinkRouter? = nil,
        onUnmatchedDeepLink: (@MainActor (URL) -> Void)? = nil,
        @ViewBuilder content:
            @escaping @MainActor (
                _ screen: any TrapezioScreen,
                _ navigator: any TrapezioNavigator,
                _ interop: any TrapezioInterop
            ) -> Content,
        @ViewBuilder tabItem: @escaping @MainActor (Tab) -> TabItem
    ) {
        self.coordinator = coordinator
        self.tabs = tabs
        self.builder = { screen, navigator, interop in
            AnyView(content(screen, navigator, interop))
        }
        self.deepLinkRouter = deepLinkRouter
        self.onUnmatchedDeepLink = onUnmatchedDeepLink
        self.tabItem = tabItem
    }

    private var selectionBinding: Binding<Tab> {
        Binding(
            get: { coordinator.selectedTab },
            set: { coordinator.select($0) }
        )
    }

    public var body: some View {
        TabView(selection: selectionBinding) {
            ForEach(tabs) { tab in
                tabContent(for: tab)
                    .tabItem { tabItem(tab) }
                    .tag(tab)
            }
        }
        .onOpenURL { url in
            guard let deepLinkRouter else { return }
            if !coordinator.handle(url, using: deepLinkRouter) {
                onUnmatchedDeepLink?(url)
            }
        }
    }

    @ViewBuilder
    private func tabContent(for tab: Tab) -> some View {
        if coordinator.hasVisited(tab) {
            TrapezioStackHostView(
                navigator: coordinator.stackNavigator(for: tab),
                builder: builder
            )
        } else {
            Color.clear
        }
    }
}

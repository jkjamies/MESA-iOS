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
/// Each tab's navigation stack is created lazily on first visit and stored outside observation
/// tracking so pushing or presenting inside one tab never invalidates sibling tabs.
@MainActor
@Observable
public final class TrapezioTabCoordinator<Tab: TrapezioTab> {

    /// The currently active tab.
    public var selectedTab: Tab

    /// Tracks which tabs have been visited so unvisited tabs stay unmounted until first selection.
    internal private(set) var visitedTabs: Set<Tab>

    /// When `true` (default), re-selecting the currently active tab pops its stack to root.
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
    @discardableResult
    public func handle(_ target: TrapezioDeepLinkTarget) -> Bool {
        switch target {
        case .tab(let rawTab, let nestedTarget):
            guard let tab = rawTab as? Tab else {
                tabLogger.warning("Deep link targeted an unrecognized tab type.")
                return false
            }
            visitedTabs.insert(tab)
            selectedTab = tab
            if let nestedTarget {
                return applyDeepLinkTarget(nestedTarget, to: stackNavigator(for: tab))
            }
            return true
        case .stack, .overlay:
            return applyDeepLinkTarget(target, to: stackNavigator(for: selectedTab))
        }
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
}

/// A SwiftUI tab shell that hosts an independent, lazily initialized ``TrapezioNavigationHost``
/// (`NavigationStack` + modal overlays) per tab inside a `TabView`.
///
/// Each tab owns a sibling `NavigationStack` (never nested stacks) so switching tabs preserves
/// every tab's independent history and overlays without cross-tab invalidation.
public struct TrapezioTabHost<Tab: TrapezioTab, TabItem: View>: View {

    @Bindable private var coordinator: TrapezioTabCoordinator<Tab>
    private let tabs: [Tab]
    private let builder: TrapezioScreenViewBuilder
    private let deepLinkRouter: TrapezioDeepLinkRouter?
    private let onUnmatchedDeepLink: (@MainActor (URL) -> Void)?
    private let tabItem: (Tab) -> TabItem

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
        @ViewBuilder tabItem: @escaping (Tab) -> TabItem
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
        @ViewBuilder tabItem: @escaping (Tab) -> TabItem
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

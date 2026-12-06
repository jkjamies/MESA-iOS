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
import Testing
@testable import Trapezio
@testable import TrapezioNavigation

private enum SampleTab: TrapezioTab {
    case home
    case search
    case profile

    var rootScreen: any TrapezioScreen {
        switch self {
        case .home:
            return FakeScreenA()
        case .search:
            return FakeScreenB()
        case .profile:
            return FakeScreenC(id: 0)
        }
    }
}

private enum OtherTab: TrapezioTab {
    case only

    var rootScreen: any TrapezioScreen {
        FakeScreenA()
    }
}

@Suite("TrapezioTabCoordinator")
struct TrapezioTabHostTests {

    @Test("Marks only initialTab as visited until other tabs are selected")
    @MainActor func lazyTabInitialization() {
        let coordinator = TrapezioTabCoordinator(initialTab: SampleTab.home)

        #expect(coordinator.selectedTab == .home)
        #expect(coordinator.hasVisited(.home) == true)
        #expect(coordinator.hasVisited(.search) == false)
        #expect(coordinator.hasVisited(.profile) == false)

        coordinator.select(.search)
        #expect(coordinator.selectedTab == .search)
        #expect(coordinator.hasVisited(.search) == true)
        #expect(coordinator.hasVisited(.profile) == false)
    }

    @Test("Maintains isolated navigation stacks and overlays per tab")
    @MainActor func isolatedPerTabStacks() {
        let coordinator = TrapezioTabCoordinator(initialTab: SampleTab.home)

        let homeNav = coordinator.stackNavigator(for: .home)
        homeNav.goTo(FakeScreenC(id: 1))
        homeNav.present(FakeScreenB(), style: .sheet(), withNavigationStack: false)

        coordinator.select(.search)
        let searchNav = coordinator.stackNavigator(for: .search)
        #expect(searchNav.path.isEmpty)
        #expect(searchNav.activeOverlay == nil)

        searchNav.goTo(FakeScreenC(id: 2))

        coordinator.select(.home)
        #expect(homeNav.path.count == 1)
        #expect(AnyHashable(homeNav.path[0].base) == AnyHashable(FakeScreenC(id: 1)))
        #expect(homeNav.activeOverlay != nil)
        #expect(searchNav.path.count == 1)
    }

    @Test("Re-selecting active tab pops its stack and active overlay to root by default")
    @MainActor func reselectPopsToRootByDefault() {
        let coordinator = TrapezioTabCoordinator(initialTab: SampleTab.home)
        let homeNav = coordinator.stackNavigator(for: .home)
        homeNav.goTo(FakeScreenC(id: 1))
        homeNav.present(FakeScreenB(), style: .sheet(), withNavigationStack: false)

        coordinator.select(.home)

        #expect(homeNav.path.isEmpty)
        #expect(homeNav.activeOverlay == nil)
    }

    @Test("Re-selecting active tab preserves stack when popToRootOnReselect is false")
    @MainActor func reselectPreservesStackWhenDisabled() {
        let coordinator = TrapezioTabCoordinator(
            initialTab: SampleTab.home,
            popToRootOnReselect: false
        )
        let homeNav = coordinator.stackNavigator(for: .home)
        homeNav.goTo(FakeScreenC(id: 1))

        coordinator.select(.home)

        #expect(homeNav.path.count == 1)
    }

    @Test("Cross-tab deep link switches tabs and applies nested synthetic stack")
    @MainActor func crossTabDeepLinkSwitchesTabAndAppliesStack() throws {
        let coordinator = TrapezioTabCoordinator(initialTab: SampleTab.home)
        let router = TrapezioDeepLinkRouter {
            $0.allowSchemes(["mesa"])
            $0.register("profile/:id") { match in
                guard let id = match.intParam("id") else { return nil }
                return .tab(
                    SampleTab.profile,
                    target: .stack([FakeScreenC(id: 0), FakeScreenC(id: id)])
                )
            }
        }

        let url = try #require(URL(string: "mesa://profile/42"))
        let handled = coordinator.handle(url, using: router)

        #expect(handled == true)
        #expect(coordinator.selectedTab == .profile)
        #expect(coordinator.hasVisited(.profile) == true)
        let profileNav = coordinator.stackNavigator(for: .profile)
        #expect(profileNav.path.count == 1)
        #expect(AnyHashable(profileNav.path[0].base) == AnyHashable(FakeScreenC(id: 42)))
    }

    @Test("Cross-tab deep link can switch tab and open an overlay inside that tab")
    @MainActor func crossTabDeepLinkOpensOverlay() async throws {
        let coordinator = TrapezioTabCoordinator(initialTab: SampleTab.home)
        let router = TrapezioDeepLinkRouter {
            $0.allowSchemes(["mesa"])
            $0.register("search/filters") { _ in
                .tab(SampleTab.search, target: .overlay(FakeScreenC(id: 9), style: .sheet()))
            }
        }

        let url = try #require(URL(string: "mesa://search/filters"))
        let handled = coordinator.handle(url, using: router)

        #expect(handled == true)
        #expect(coordinator.selectedTab == .search)
        await Task.yield()
        let searchNav = coordinator.stackNavigator(for: .search)
        let overlay = try #require(searchNav.activeOverlay)
        #expect(AnyHashable(overlay.screen) == AnyHashable(FakeScreenC(id: 9)))
    }

    @Test("Reselecting newly visited tab before deferred overlay runs cancels pending presentation")
    @MainActor func dismissToRootCancelsPendingDeferredOverlay() async {
        let coordinator = TrapezioTabCoordinator(initialTab: SampleTab.home)

        let handled = coordinator.handle(
            .tab(SampleTab.search, target: .overlay(FakeScreenC(id: 9), style: .sheet()))
        )
        #expect(handled == true)

        coordinator.select(.search)
        await Task.yield()

        #expect(coordinator.stackNavigator(for: .search).activeOverlay == nil)
    }

    @Test("Deep link targeting wrong tab type returns false without changing selection")
    @MainActor func deepLinkWithWrongTabTypeReturnsFalse() {
        let coordinator = TrapezioTabCoordinator(initialTab: SampleTab.home)

        let handled = coordinator.handle(.tab(OtherTab.only, target: .stack([FakeScreenB()])))

        #expect(handled == false)
        #expect(coordinator.selectedTab == .home)
    }

    @Test("Deep link with invalid empty nested stack returns false without mutating tab selection")
    @MainActor func deepLinkWithEmptyNestedStackDoesNotMutateSelection() {
        let coordinator = TrapezioTabCoordinator(initialTab: SampleTab.home)

        let handled = coordinator.handle(.tab(SampleTab.profile, target: .stack([])))

        #expect(handled == false)
        #expect(coordinator.selectedTab == .home)
        #expect(coordinator.hasVisited(.profile) == false)
    }

    @Test("Nested tab targets unwrap to innermost tab without visiting intermediate tabs")
    @MainActor func nestedTabTargetsUnwrapCleanly() {
        let coordinator = TrapezioTabCoordinator(initialTab: SampleTab.home)

        let handled = coordinator.handle(
            .tab(
                SampleTab.search,
                target: .tab(
                    SampleTab.profile,
                    target: .stack([FakeScreenC(id: 0), FakeScreenC(id: 5)])
                )
            )
        )

        #expect(handled == true)
        #expect(coordinator.selectedTab == .profile)
        #expect(coordinator.hasVisited(.search) == false)
        #expect(coordinator.hasVisited(.profile) == true)
        #expect(coordinator.stackNavigator(for: .profile).path.count == 1)
    }

    @Test("Tab-only deep link switches tab without altering existing stack")
    @MainActor func tabOnlyDeepLinkSwitchesTab() {
        let coordinator = TrapezioTabCoordinator(initialTab: SampleTab.home)

        let handled = coordinator.handle(.tab(SampleTab.profile, target: nil))

        #expect(handled == true)
        #expect(coordinator.selectedTab == .profile)
        #expect(coordinator.hasVisited(.profile) == true)
    }

    @Test("Plain stack deep link applies to currently selected tab")
    @MainActor func stackDeepLinkAppliesToSelectedTab() {
        let coordinator = TrapezioTabCoordinator(initialTab: SampleTab.home)
        coordinator.select(.search)

        let handled = coordinator.handle(.stack([FakeScreenB(), FakeScreenC(id: 7)]))

        #expect(handled == true)
        #expect(coordinator.stackNavigator(for: .home).path.isEmpty)
        #expect(coordinator.stackNavigator(for: .search).path.count == 1)
    }
}

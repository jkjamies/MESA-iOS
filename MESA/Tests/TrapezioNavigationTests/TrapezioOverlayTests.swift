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

@Suite("Trapezio Overlays")
struct TrapezioOverlayTests {

    @Test("present mounts activeOverlay with matching style and presentingEntryId")
    @MainActor func presentMountsSheetOverlay() {
        let nav = TrapezioStackNavigator(root: FakeScreenA(), onInterop: nil)
        let options = TrapezioSheetOptions(detents: [.medium, .large], showsDragIndicator: false)

        nav.present(FakeScreenB(), style: .sheet(options), withNavigationStack: false)

        let overlay = nav.activeOverlay
        #expect(overlay != nil)
        #expect(nav.sheetOverlay?.id == overlay?.id)
        #expect(nav.dialogOverlay == nil)
        #expect(overlay?.presentingEntryId == nav.rootEntry.id)
        #expect(overlay?.style == .sheet(options))
        #expect(overlay?.withNavigationStack == false)
    }

    @Test("present dialog style exposes dialogOverlay and not sheetOverlay")
    @MainActor func presentDialogStyle() {
        let nav = TrapezioStackNavigator(root: FakeScreenA(), onInterop: nil)

        nav.present(FakeScreenB(), style: .dialog, withNavigationStack: false)

        #expect(nav.dialogOverlay != nil)
        #expect(nav.sheetOverlay == nil)
    }

    @Test("dismiss on overlay navigator dismisses the overlay")
    @MainActor func childDismissClosesOverlay() throws {
        let nav = TrapezioStackNavigator(root: FakeScreenA(), onInterop: nil)
        nav.present(FakeScreenB(), style: .sheet(), withNavigationStack: false)
        let overlayNav = try #require(nav.activeOverlay?.navigator)

        overlayNav.dismiss()

        #expect(nav.activeOverlay == nil)
        #expect(nav.path.isEmpty)
    }

    @Test("dismiss on parent navigator dismisses active overlay before popping underlying stack")
    @MainActor func parentDismissClosesOverlayFirst() {
        let nav = TrapezioStackNavigator(root: FakeScreenA(), onInterop: nil)
        nav.goTo(FakeScreenB())
        nav.present(FakeScreenC(id: 1), style: .sheet(), withNavigationStack: false)

        nav.dismiss()

        #expect(nav.activeOverlay == nil)
        #expect(nav.path.count == 1)

        nav.dismiss()
        #expect(nav.path.isEmpty)
    }

    @Test("popWithResult from overlay delivers to presenting entry and increments resultVersion")
    @MainActor func overlayPopWithResultDeliversAndBumpsVersion() throws {
        let nav = TrapezioStackNavigator(root: FakeScreenA(), onInterop: nil)
        nav.goTo(FakeScreenB())
        let presentingId = try #require(nav.path.last?.id)
        #expect(nav.resultVersion(for: presentingId) == 0)

        nav.present(FakeScreenC(id: 1), style: .sheet(), withNavigationStack: false)
        let overlayNav = try #require(nav.activeOverlay?.navigator)

        overlayNav.popWithResult(key: "picked", result: FakeNavigationResult(value: "blue"))

        #expect(nav.activeOverlay == nil)
        #expect(nav.resultVersion(for: presentingId) == 1)
        let delivered = nav.consumeResult(forKey: "picked", as: FakeNavigationResult.self)
        #expect(delivered == FakeNavigationResult(value: "blue"))
    }

    @Test("Modal stack flow supports push, internal popWithResult, and root dismissal with result")
    @MainActor func modalFlowWithNavigationStack() throws {
        let nav = TrapezioStackNavigator(root: FakeScreenA(), onInterop: nil)
        nav.present(FakeScreenC(id: 1), style: .sheet(), withNavigationStack: true)
        let modalNav = try #require(nav.activeOverlay?.navigator)

        modalNav.goTo(FakeScreenC(id: 2))
        #expect(modalNav.path.count == 1)

        // Pop step 2 with result -> delivers to step 1 inside modal, does not dismiss sheet.
        modalNav.popWithResult(key: "step2", result: FakeNavigationResult(value: "inner"))
        #expect(nav.activeOverlay != nil)
        #expect(modalNav.path.isEmpty)
        let inner = modalNav.consumeResult(forKey: "step2", as: FakeNavigationResult.self)
        #expect(inner == FakeNavigationResult(value: "inner"))
        #expect(nav.consumeResult(forKey: "step2") == nil)

        // Pop step 1 (modal root) with result -> delivers to parent root and dismisses sheet.
        modalNav.popWithResult(key: "wizard", result: FakeNavigationResult(value: "done"))
        #expect(nav.activeOverlay == nil)
        #expect(nav.resultVersion(for: nav.rootEntry.id) == 1)
        let wizard = nav.consumeResult(forKey: "wizard", as: FakeNavigationResult.self)
        #expect(wizard == FakeNavigationResult(value: "done"))
    }

    @Test("Duplicate present of same top overlay screen is ignored")
    @MainActor func duplicateOverlayIgnored() throws {
        let nav = TrapezioStackNavigator(root: FakeScreenA(), onInterop: nil)
        nav.present(FakeScreenB(), style: .sheet(), withNavigationStack: false)
        let firstId = try #require(nav.activeOverlay?.id)

        nav.present(FakeScreenB(), style: .sheet(), withNavigationStack: false)

        #expect(nav.activeOverlay?.id == firstId)
        #expect(nav.activeOverlay?.navigator.activeOverlay == nil)
    }

    @Test("Nested overlays dismiss LIFO from top-most overlay down")
    @MainActor func nestedOverlaysDismissLifo() throws {
        let nav = TrapezioStackNavigator(root: FakeScreenA(), onInterop: nil)
        nav.present(FakeScreenB(), style: .sheet(), withNavigationStack: false)
        nav.present(FakeScreenC(id: 9), style: .dialog, withNavigationStack: false)

        let outerOverlay = try #require(nav.activeOverlay)
        #expect(outerOverlay.navigator.activeOverlay != nil)

        nav.dismiss()
        #expect(nav.activeOverlay != nil)
        #expect(outerOverlay.navigator.activeOverlay == nil)

        nav.dismiss()
        #expect(nav.activeOverlay == nil)
    }

    @Test("Interactive overlay dismissal clears activeOverlay and ignores stale IDs")
    @MainActor func interactiveDismissalIsIdempotent() throws {
        let nav = TrapezioStackNavigator(root: FakeScreenA(), onInterop: nil)
        nav.present(FakeScreenB(), style: .sheet(), withNavigationStack: false)
        let firstId = try #require(nav.activeOverlay?.id)

        nav.handleOverlayDismissed(id: UUID())
        #expect(nav.activeOverlay?.id == firstId)

        nav.handleOverlayDismissed(id: firstId)
        #expect(nav.activeOverlay == nil)
        #expect(nav.resultVersion(for: nav.rootEntry.id) == 0)
    }

    @Test("setStack and dismissToRoot dismiss any active overlay")
    @MainActor func stackResetsDismissActiveOverlay() {
        let nav = TrapezioStackNavigator(root: FakeScreenA(), onInterop: nil)
        nav.present(FakeScreenB(), style: .sheet(), withNavigationStack: false)
        #expect(nav.activeOverlay != nil)

        nav.setStack([FakeScreenA(), FakeScreenC(id: 3)])
        #expect(nav.activeOverlay == nil)

        nav.present(FakeScreenB(), style: .dialog, withNavigationStack: false)
        nav.dismissToRoot()
        #expect(nav.activeOverlay == nil)
        #expect(nav.path.isEmpty)
    }

    @Test("Deep link router can present an overlay target directly")
    @MainActor func deepLinkOverlayTargetPresentsOverlay() throws {
        let nav = TrapezioStackNavigator(root: FakeScreenA(), onInterop: nil)
        let router = TrapezioDeepLinkRouter {
            $0.allowSchemes(["mesa"])
            $0.register("help") { _ in
                .overlay(FakeScreenB(), style: .sheet(TrapezioSheetOptions(detents: [.medium])))
            }
        }

        let url = try #require(URL(string: "mesa://help"))
        let handled = router.handle(url, navigator: nav)

        #expect(handled == true)
        let overlay = try #require(nav.activeOverlay)
        #expect(AnyHashable(overlay.screen) == AnyHashable(FakeScreenB()))
        #expect(overlay.style == .sheet(TrapezioSheetOptions(detents: [.medium])))
    }

    @Test("Protocol convenience present overloads forward without recursion")
    @MainActor func protocolConvenienceOverloadsDoNotRecurse() throws {
        let nav = TrapezioStackNavigator(root: FakeScreenA(), onInterop: nil)
        let existential: any TrapezioNavigator = nav

        existential.present(FakeScreenB())
        #expect(nav.activeOverlay?.style == .sheet())
        #expect(nav.activeOverlay?.withNavigationStack == false)
        nav.dismiss()

        existential.present(FakeScreenB(), style: .dialog)
        #expect(nav.activeOverlay?.style == .dialog)
        #expect(nav.activeOverlay?.withNavigationStack == false)
        nav.dismiss()

        existential.present(FakeScreenB(), withNavigationStack: true)
        #expect(nav.activeOverlay?.style == .sheet())
        #expect(nav.activeOverlay?.withNavigationStack == true)
    }

    @Test("Single-screen overlay ignores goTo and multi-screen setStack so dismissal cannot trap")
    @MainActor func singleScreenOverlayIgnoresStackPushes() throws {
        let nav = TrapezioStackNavigator(root: FakeScreenA(), onInterop: nil)
        nav.present(FakeScreenB(), style: .sheet(), withNavigationStack: false)
        let overlayNav = try #require(nav.activeOverlay?.navigator)

        overlayNav.goTo(FakeScreenC(id: 1))
        #expect(overlayNav.path.isEmpty)

        overlayNav.setStack([FakeScreenB(), FakeScreenC(id: 2)])
        #expect(overlayNav.path.isEmpty)

        overlayNav.dismiss()
        #expect(nav.activeOverlay == nil)
    }

    @Test("Modal stack with pushed depth allows presenting its root screen as a nested overlay")
    @MainActor func modalStackAllowsPresentingRootScreenWhenPushed() throws {
        let nav = TrapezioStackNavigator(root: FakeScreenA(), onInterop: nil)
        nav.present(FakeScreenB(), style: .sheet(), withNavigationStack: true)
        let modalNav = try #require(nav.activeOverlay?.navigator)
        modalNav.goTo(FakeScreenC(id: 1))

        nav.present(FakeScreenB(), style: .dialog, withNavigationStack: false)

        let nested = try #require(modalNav.activeOverlay)
        #expect(AnyHashable(nested.screen) == AnyHashable(FakeScreenB()))
        #expect(nested.style == .dialog)
    }

    @Test("Overlay result delivery bumps only the presenting entry's resultSignal")
    @MainActor func perEntryResultSignalIsIsolated() throws {
        let nav = TrapezioStackNavigator(root: FakeScreenA(), onInterop: nil)
        nav.goTo(FakeScreenB())
        let rootEntry = nav.rootEntry
        let topEntry = try #require(nav.path.last)

        nav.present(FakeScreenC(id: 1), style: .sheet(), withNavigationStack: false)
        let overlayNav = try #require(nav.activeOverlay?.navigator)
        overlayNav.popWithResult(key: "picked", result: FakeNavigationResult(value: "yes"))

        #expect(rootEntry.resultSignal.version == 0)
        #expect(topEntry.resultSignal.version == 1)
    }

    @Test("fullScreenCover result delivery matches platform onAppear semantics")
    @MainActor func fullScreenCoverResultSignalMatchesPlatform() throws {
        let nav = TrapezioStackNavigator(root: FakeScreenA(), onInterop: nil)
        nav.present(FakeScreenB(), style: .fullScreenCover, withNavigationStack: false)
        let overlayNav = try #require(nav.activeOverlay?.navigator)

        overlayNav.popWithResult(key: "done", result: FakeNavigationResult(value: "ok"))

        #expect(nav.activeOverlay == nil)
        let delivered = nav.consumeResult(forKey: "done", as: FakeNavigationResult.self)
        #expect(delivered == FakeNavigationResult(value: "ok"))
        #if os(macOS)
            #expect(nav.resultVersion(for: nav.rootEntry.id) == 1)
        #else
            #expect(nav.resultVersion(for: nav.rootEntry.id) == 0)
        #endif
    }
}

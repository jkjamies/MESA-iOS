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

private struct DetailScreen: TrapezioScreen {
    let id: Int
    let filter: String?
}

private struct DocsScreen: TrapezioScreen {
    let segments: [String]
}

private struct SummaryRoute: TrapezioDeepLinkRoute {
    let pattern = "summary/:value"

    func resolve(_ match: TrapezioDeepLinkMatch) -> TrapezioDeepLinkTarget? {
        guard let value = match.intParam("value") else { return nil }
        return .stack([FakeScreenA(), FakeScreenC(id: value)])
    }
}

@Suite("TrapezioDeepLinkRouter")
struct TrapezioDeepLinkRouterTests {

    @Test("Matches custom-scheme URL by treating authority as first path segment")
    @MainActor func customSchemeAuthorityAsFirstSegment() throws {
        let router = TrapezioDeepLinkRouter {
            $0.allowSchemes(["mesa", "https"])
            $0.allowHosts(["mesa.app"])
            $0.register("summary/:value") { match in
                guard let value = match.intParam("value") else { return nil }
                return .stack([FakeScreenA(), FakeScreenC(id: value)])
            }
        }

        let target = router.resolve("mesa://summary/42")
        guard case .stack(let screens, let append) = target else {
            Issue.record("Expected stack target")
            return
        }
        #expect(append == false)
        #expect(screens.count == 2)
        #expect(AnyHashable(screens[0]) == AnyHashable(FakeScreenA()))
        #expect(AnyHashable(screens[1]) == AnyHashable(FakeScreenC(id: 42)))
    }

    @Test("Same route matches both custom scheme and Universal Link")
    @MainActor func matchesCustomSchemeAndUniversalLink() {
        let router = TrapezioDeepLinkRouter {
            $0.allowSchemes(["mesa", "https"])
            $0.allowHosts(["mesa.app"])
            $0.register("items/{id}") { match in
                guard let id = match.intParam("id") else { return nil }
                return .stack([DetailScreen(id: id, filter: match.query("filter"))])
            }
        }

        for raw in [
            "mesa://items/7?filter=recent",
            "https://mesa.app/items/7?filter=recent",
            "mesa:///items/7?filter=recent",
        ] {
            let target = router.resolve(raw)
            guard case .stack(let screens, _) = target else {
                Issue.record("Expected stack target for \(raw)")
                return
            }
            #expect(screens.count == 1)
            #expect(AnyHashable(screens[0]) == AnyHashable(DetailScreen(id: 7, filter: "recent")))
        }
    }

    @Test("Rejects disallowed schemes and hosts before matching")
    @MainActor func rejectsDisallowedSchemeAndHost() {
        let router = TrapezioDeepLinkRouter {
            $0.allowSchemes(["mesa", "https"])
            $0.allowHosts(["mesa.app"])
            $0.register("counter") { _ in .stack([FakeScreenA()]) }
        }

        #expect(router.resolve("http://mesa.app/counter") == nil)
        #expect(router.resolve("https://evil.example/counter") == nil)
        #expect(router.resolve("javascript://counter") == nil)
        #expect(router.resolve("mesa://counter") != nil)
        #expect(router.resolve("https://mesa.app/counter") != nil)
    }

    @Test("Orders routes by descending specificity regardless of registration order")
    @MainActor func specificityOrdering() {
        let router = TrapezioDeepLinkRouter {
            $0.register("docs/**") { match in
                .stack([DocsScreen(segments: match.remainingPath)])
            }
            $0.register("docs/*") { _ in
                .stack([FakeScreenB()])
            }
            $0.register("docs/:slug") { match in
                guard let slug = match.param("slug") else { return nil }
                return .stack([DocsScreen(segments: ["param:\(slug)"])])
            }
            $0.register("docs/getting-started") { _ in
                .stack([FakeScreenA()])
            }
        }

        if case .stack(let literalScreens, _) = router.resolve("mesa://docs/getting-started") {
            #expect(AnyHashable(literalScreens[0]) == AnyHashable(FakeScreenA()))
        } else {
            Issue.record("Expected literal route to win")
        }

        if case .stack(let paramScreens, _) = router.resolve("mesa://docs/architecture") {
            #expect(AnyHashable(paramScreens[0]) == AnyHashable(DocsScreen(segments: ["param:architecture"])))
        } else {
            Issue.record("Expected parameter route to beat wildcard")
        }

        if case .stack(let restScreens, _) = router.resolve("mesa://docs/a/b/c") {
            #expect(AnyHashable(restScreens[0]) == AnyHashable(DocsScreen(segments: ["a", "b", "c"])))
        } else {
            Issue.record("Expected catch-all route to capture remaining path")
        }
    }

    @Test("Falls through to less-specific route when resolver rejects parameter")
    @MainActor func fallsThroughWhenResolverReturnsNil() {
        let router = TrapezioDeepLinkRouter {
            $0.register("summary/:value") { match in
                guard let value = match.intParam("value") else { return nil }
                return .stack([FakeScreenC(id: value)])
            }
            $0.register("summary/*") { _ in
                .stack([FakeScreenB()])
            }
        }

        if case .stack(let validScreens, _) = router.resolve("mesa://summary/99") {
            #expect(AnyHashable(validScreens[0]) == AnyHashable(FakeScreenC(id: 99)))
        } else {
            Issue.record("Expected numeric parameter route to match")
        }

        if case .stack(let fallbackScreens, _) = router.resolve("mesa://summary/not-a-number") {
            #expect(AnyHashable(fallbackScreens[0]) == AnyHashable(FakeScreenB()))
        } else {
            Issue.record("Expected wildcard fallback when intParam fails")
        }
    }

    @Test("Decodes percent-encoded path segments and repeated query items")
    @MainActor func decodesPercentEncodingAndQueryValues() {
        var capturedParam: String?
        var capturedFlag: Bool?
        var capturedTags: [String] = []
        var capturedLimit: Int?

        let router = TrapezioDeepLinkRouter {
            $0.register("search/:term/:enabled") { match in
                capturedParam = match.param("term")
                capturedFlag = match.boolParam("enabled")
                capturedTags = match.queryValues("tag")
                capturedLimit = match.intQuery("limit")
                return .stack([FakeScreenA()])
            }
        }

        let target = router.resolve("https://mesa.app/search/hello%20world%2Fswift/true?tag=ios&tag=mesa&limit=25")
        #expect(target != nil)
        #expect(capturedParam == "hello world/swift")
        #expect(capturedFlag == true)
        #expect(capturedTags == ["ios", "mesa"])
        #expect(capturedLimit == 25)
    }

    @Test("Supports modular TrapezioDeepLinkRoute registration")
    @MainActor func modularRouteRegistration() {
        let router = TrapezioDeepLinkRouter {
            $0.register(SummaryRoute())
        }

        guard case .stack(let screens, _) = router.resolve("mesa://summary/15") else {
            Issue.record("Expected modular route match")
            return
        }
        #expect(screens.count == 2)
        #expect(AnyHashable(screens[1]) == AnyHashable(FakeScreenC(id: 15)))
    }

    @Test("handle replaces stack via setStack and preserves unchanged root identity")
    @MainActor func handleReplacesStackPreservingUnchangedRoot() throws {
        let nav = TrapezioStackNavigator(root: FakeScreenA(), onInterop: nil)
        let originalRootId = nav.rootEntry.id
        nav.goTo(FakeScreenB())

        let router = TrapezioDeepLinkRouter {
            $0.allowSchemes(["mesa"])
            $0.register("summary/:value") { match in
                guard let value = match.intParam("value") else { return nil }
                return .stack([FakeScreenA(), FakeScreenC(id: value)])
            }
        }

        let url = try #require(URL(string: "mesa://summary/42"))
        let handled = router.handle(url, navigator: nav)

        #expect(handled == true)
        #expect(nav.rootEntry.id == originalRootId)
        #expect(nav.path.count == 1)
        #expect(AnyHashable(nav.path[0].base) == AnyHashable(FakeScreenC(id: 42)))
    }

    @Test("setStack replaces root identity when root changes and prunes stale results")
    @MainActor func setStackReplacesRootAndPrunesResults() {
        let nav = TrapezioStackNavigator(root: FakeScreenA(), onInterop: nil)
        let originalRootId = nav.rootEntry.id
        nav.goTo(FakeScreenB())
        nav.popWithResult(key: "stale", result: FakeNavigationResult(value: "old"))

        nav.setStack([FakeScreenC(id: 1), FakeScreenB()])

        #expect(nav.rootEntry.id != originalRootId)
        #expect(AnyHashable(nav.rootEntry.base) == AnyHashable(FakeScreenC(id: 1)))
        #expect(nav.path.count == 1)

        nav.dismiss()
        #expect(nav.consumeResult(forKey: "stale") == nil)
    }

    @Test("handle with append pushes screens onto existing stack")
    @MainActor func handleAppendPushesOntoExistingStack() throws {
        let nav = TrapezioStackNavigator(root: FakeScreenA(), onInterop: nil)
        let router = TrapezioDeepLinkRouter {
            $0.register("detail/:id") { match in
                guard let id = match.intParam("id") else { return nil }
                return .stack([FakeScreenC(id: id)], append: true)
            }
        }

        let url = try #require(URL(string: "mesa://detail/7"))
        let handled = router.handle(url, navigator: nav)

        #expect(handled == true)
        #expect(AnyHashable(nav.rootEntry.base) == AnyHashable(FakeScreenA()))
        #expect(nav.path.count == 1)
        #expect(AnyHashable(nav.path[0].base) == AnyHashable(FakeScreenC(id: 7)))
    }

    @Test("handle returns false for unmatched URL without mutating navigator")
    @MainActor func handleUnmatchedLeavesNavigatorUnchanged() throws {
        let nav = TrapezioStackNavigator(root: FakeScreenA(), onInterop: nil)
        let router = TrapezioDeepLinkRouter {
            $0.allowSchemes(["mesa"])
            $0.register("counter") { _ in .stack([FakeScreenA()]) }
        }

        let url = try #require(URL(string: "mesa://unknown"))
        let handled = router.handle(url, navigator: nav)

        #expect(handled == false)
        #expect(nav.path.isEmpty)
    }

    @Test("Specificity comparator is strictly transitive across all permutations of exact, wildcard, and rest routes")
    @MainActor func specificityOrderingIsTransitive() {
        let apiRest = compilePathPattern("docs/api/**")
        let wildcard = compilePathPattern("docs/*")
        let exact = compilePathPattern("docs")

        // Verify strict weak ordering directly (reflexivity, antisymmetry, transitivity).
        #expect(compareRouteSpecificity(apiRest, apiRest) == 0)
        #expect(compareRouteSpecificity(wildcard, wildcard) == 0)
        #expect(compareRouteSpecificity(exact, exact) == 0)
        #expect(compareRouteSpecificity(apiRest, wildcard) < 0)
        #expect(compareRouteSpecificity(wildcard, exact) < 0)
        #expect(compareRouteSpecificity(apiRest, exact) < 0)
        #expect(compareRouteSpecificity(wildcard, apiRest) > 0)
        #expect(compareRouteSpecificity(exact, wildcard) > 0)
        #expect(compareRouteSpecificity(exact, apiRest) > 0)

        let permutations: [[String]] = [
            ["docs", "docs/*", "docs/api/**"],
            ["docs", "docs/api/**", "docs/*"],
            ["docs/*", "docs", "docs/api/**"],
            ["docs/*", "docs/api/**", "docs"],
            ["docs/api/**", "docs", "docs/*"],
            ["docs/api/**", "docs/*", "docs"],
        ]

        for order in permutations {
            let router = TrapezioDeepLinkRouter { builder in
                for pattern in order {
                    builder.register(pattern) { _ in
                        .stack([DocsScreen(segments: [pattern])])
                    }
                }
            }

            if case .stack(let exact, _) = router.resolve("mesa://docs") {
                #expect(AnyHashable(exact[0]) == AnyHashable(DocsScreen(segments: ["docs"])))
            } else {
                Issue.record("Expected exact 'docs' match for order \(order)")
            }

            if case .stack(let wildcard, _) = router.resolve("mesa://docs/guide") {
                #expect(AnyHashable(wildcard[0]) == AnyHashable(DocsScreen(segments: ["docs/*"])))
            } else {
                Issue.record("Expected wildcard 'docs/*' match for order \(order)")
            }

            if case .stack(let rest, _) = router.resolve("mesa://docs/api/v1/users") {
                #expect(AnyHashable(rest[0]) == AnyHashable(DocsScreen(segments: ["docs/api/**"])))
            } else {
                Issue.record("Expected catch-all 'docs/api/**' match for order \(order)")
            }
        }
    }

    @Test("Custom-scheme host preserves original casing when promoted to first path segment")
    @MainActor func customSchemeHostPreservesCasing() {
        var capturedUser: String?
        let router = TrapezioDeepLinkRouter {
            $0.allowSchemes(["mesa"])
            $0.register("MyProfile/:id") { match in
                guard let id = match.intParam("id") else { return nil }
                return .stack([FakeScreenC(id: id)])
            }
            $0.register(":handle") { match in
                capturedUser = match.param("handle")
                return .stack([FakeScreenB()])
            }
        }

        if case .stack(let profile, _) = router.resolve("mesa://MyProfile/7") {
            #expect(AnyHashable(profile[0]) == AnyHashable(FakeScreenC(id: 7)))
        } else {
            Issue.record("Expected case-sensitive literal match for custom-scheme host")
        }

        #expect(router.resolve("mesa://Alice_42") != nil)
        #expect(capturedUser == "Alice_42")
    }

    @Test("Rejects URLs with embedded authority credentials to prevent host spoofing")
    @MainActor func rejectsAuthorityCredentials() {
        let router = TrapezioDeepLinkRouter {
            $0.allowSchemes(["https"])
            $0.allowHosts(["mesa.app"])
            $0.register("summary/:value") { match in
                guard let value = match.intParam("value") else { return nil }
                return .stack([FakeScreenC(id: value)])
            }
        }

        #expect(router.resolve("https://evil.example@mesa.app/summary/42") == nil)
        #expect(router.resolve("https://user:pass@mesa.app/summary/42") == nil)
        #expect(router.resolve("https://mesa.app/summary/42") != nil)
    }

    @Test("Preserves interior empty path segments instead of silently collapsing them")
    @MainActor func preservesInteriorEmptyPathSegments() {
        let router = TrapezioDeepLinkRouter {
            $0.allowSchemes(["https"])
            $0.allowHosts(["mesa.app"])
            $0.register("summary/:value") { match in
                guard let value = match.intParam("value") else { return nil }
                return .stack([FakeScreenC(id: value)])
            }
        }

        #expect(router.resolve("https://mesa.app/summary//42") == nil)
        #expect(router.resolve("https://mesa.app/summary/42/") != nil)
    }

    @Test("boolQuery parses case-insensitive true/false and returns nil otherwise")
    @MainActor func boolQueryParsing() {
        var trueValue: Bool?
        var falseValue: Bool?
        var invalidValue: Bool? = true
        var missingValue: Bool? = true
        let router = TrapezioDeepLinkRouter {
            $0.register("flags") { match in
                trueValue = match.boolQuery("a")
                falseValue = match.boolQuery("b")
                invalidValue = match.boolQuery("c")
                missingValue = match.boolQuery("missing")
                return .stack([FakeScreenA()])
            }
        }

        #expect(router.resolve("mesa://flags?a=TRUE&b=false&c=yes") != nil)
        #expect(trueValue == true)
        #expect(falseValue == false)
        #expect(invalidValue == nil)
        #expect(missingValue == nil)
    }

    @Test("handle with append dismisses active overlays before pushing screens")
    @MainActor func handleAppendDismissesActiveOverlays() throws {
        let nav = TrapezioStackNavigator(root: FakeScreenA(), onInterop: nil)
        nav.present(FakeScreenB(), style: .sheet(), withNavigationStack: false)
        #expect(nav.activeOverlay != nil)

        let router = TrapezioDeepLinkRouter {
            $0.register("detail/:id") { match in
                guard let id = match.intParam("id") else { return nil }
                return .stack([FakeScreenC(id: id)], append: true)
            }
        }

        let url = try #require(URL(string: "mesa://detail/12"))
        #expect(router.handle(url, navigator: nav) == true)
        #expect(nav.activeOverlay == nil)
        #expect(nav.path.count == 1)
        #expect(AnyHashable(nav.path[0].base) == AnyHashable(FakeScreenC(id: 12)))
    }
}

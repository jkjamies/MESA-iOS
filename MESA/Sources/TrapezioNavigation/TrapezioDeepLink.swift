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
import Trapezio
import os

private let deepLinkLogger = Logger(subsystem: "Trapezio", category: "DeepLink")

/// Extracted path parameters, query parameters, and trailing catch-all segments from a matched deep link.
public struct TrapezioDeepLinkMatch: Sendable {
    private let pathParams: [String: String]
    private let queryParams: [String: [String]]

    /// Trailing segments captured by a terminal `**` wildcard, or empty when none.
    public let remainingPath: [String]

    internal init(
        pathParams: [String: String],
        queryParams: [String: [String]],
        remainingPath: [String]
    ) {
        self.pathParams = pathParams
        self.queryParams = queryParams
        self.remainingPath = remainingPath
    }

    /// Returns the captured path parameter for `name`, or `nil` if absent.
    public func param(_ name: String) -> String? {
        pathParams[name]
    }

    /// Returns the captured path parameter for `name` parsed as an `Int`, or `nil` if absent or invalid.
    public func intParam(_ name: String) -> Int? {
        pathParams[name].flatMap(Int.init)
    }

    /// Returns the captured path parameter for `name` parsed as a `Bool`, or `nil` if absent or invalid.
    public func boolParam(_ name: String) -> Bool? {
        guard let raw = pathParams[name]?.lowercased() else { return nil }
        switch raw {
        case "true":
            return true
        case "false":
            return false
        default:
            return nil
        }
    }

    /// Returns the first query parameter value for `name`, or `nil` if absent.
    public func query(_ name: String) -> String? {
        queryParams[name]?.first
    }

    /// Returns all query parameter values for `name` in order, or an empty array if absent.
    public func queryValues(_ name: String) -> [String] {
        queryParams[name] ?? []
    }

    /// Returns the first query parameter value for `name` parsed as an `Int`, or `nil` if absent or invalid.
    public func intQuery(_ name: String) -> Int? {
        query(name).flatMap(Int.init)
    }

    /// Returns the first query parameter value for `name` parsed as a `Bool`, or `nil` if absent or invalid.
    public func boolQuery(_ name: String) -> Bool? {
        guard let raw = query(name)?.lowercased() else { return nil }
        switch raw {
        case "true":
            return true
        case "false":
            return false
        default:
            return nil
        }
    }
}

/// The navigation outcome produced when a ``TrapezioDeepLinkRouter`` matches a URL.
public indirect enum TrapezioDeepLinkTarget {
    /// Navigates to a synthetic backstack of screens (root first).
    ///
    /// When `append` is `false` (default), the active navigation stack is replaced via
    /// ``TrapezioNavigator/setStack(_:)``. When `true`, each screen is pushed onto the
    /// existing stack via ``TrapezioNavigator/goTo(_:)``.
    case stack([any TrapezioScreen], append: Bool = false)

    /// Presents `screen` as a modal overlay over the current navigation state.
    case overlay(
        any TrapezioScreen,
        style: TrapezioPresentationStyle = .sheet(),
        withNavigationStack: Bool = false
    )

    /// Switches to `tab` (a ``TrapezioTab`` value) and optionally applies `target` to that tab's
    /// isolated navigation stack or overlay host.
    ///
    /// Handled by ``TrapezioTabCoordinator`` and ``TrapezioTabHost``. If handled by a
    /// single-stack ``TrapezioNavigator`` without a tab host, any nested `target` is applied
    /// directly.
    case tab(any TrapezioTab, target: TrapezioDeepLinkTarget? = nil)
}

/// Declarative route definition suitable for modular feature registration.
@MainActor
public protocol TrapezioDeepLinkRoute {
    /// Path template matched against incoming URLs (for example, `"summary/:value"`,
    /// `"items/{id}"`, `"docs/**"`).
    var pattern: String { get }

    /// Converts a matched URL into a ``TrapezioDeepLinkTarget``, or returns `nil` to reject
    /// the match (for example, when a parameter fails validation) and fall through to the next route.
    func resolve(_ match: TrapezioDeepLinkMatch) -> TrapezioDeepLinkTarget?
}

/// Pre-compiled deep link router that matches URLs by path segments in deterministic
/// specificity order (`literal > :param > * > **`).
///
/// Configure once at app startup and pass to ``TrapezioNavigationHost``:
///
/// ```swift
/// let deepLinks = TrapezioDeepLinkRouter {
///     $0.allowSchemes(["mesa", "https"])
///     $0.allowHosts(["mesa.app"])
///     $0.register("counter") { _ in
///         .stack([CounterScreen(initialValue: 0)])
///     }
///     $0.register("summary/:value") { match in
///         guard let value = match.intParam("value") else { return nil }
///         return .stack([CounterScreen(initialValue: 0), SummaryScreen(value: value)])
///     }
/// }
/// ```
///
/// For non-`http`/`https` custom schemes (such as `mesa://summary/42`), the URL host
/// (`summary`) is automatically treated as the first path segment unless it appears in
/// ``allowHosts(_:)``, so a single route template handles both custom schemes and Universal Links.
///
/// - Important: Always pair `http`/`https` in ``allowSchemes(_:)`` with explicit domains in
///   ``allowHosts(_:)`` so arbitrary web origins cannot match routes.
@MainActor
public struct TrapezioDeepLinkRouter {

    private struct CompiledRoute {
        let segments: [PathSegment]
        let registrationIndex: Int
        let resolver: @MainActor (TrapezioDeepLinkMatch) -> TrapezioDeepLinkTarget?
    }

    private var allowedSchemes: Set<String> = []
    private var allowedHosts: Set<String> = []
    private var routes: [CompiledRoute] = []
    private var nextRegistrationIndex = 0

    /// Creates an empty router.
    public init() {}

    /// Creates and configures a router in a single expression.
    ///
    /// - Parameter configure: Closure configuring allowed schemes, hosts, and route registrations.
    public init(_ configure: (inout TrapezioDeepLinkRouter) -> Void) {
        configure(&self)
    }

    /// Restricts matching to URLs whose scheme is in `schemes` (case-insensitive).
    ///
    /// Blank entries are ignored. When allowing `http` or `https`, always configure
    /// ``allowHosts(_:)`` as well.
    public mutating func allowSchemes(_ schemes: [String]) {
        for scheme in schemes {
            let normalized = scheme.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !normalized.isEmpty {
                allowedSchemes.insert(normalized)
            }
        }
    }

    /// Restricts web (`http`/`https`) matching to URLs whose host is in `hosts` (case-insensitive).
    public mutating func allowHosts(_ hosts: [String]) {
        for host in hosts {
            let normalized = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !normalized.isEmpty {
                allowedHosts.insert(normalized)
            }
        }
    }

    /// Registers a route for `pattern` backed by `resolver`.
    ///
    /// - Precondition: A catch-all `**` segment, if present, must appear only as the final segment.
    public mutating func register(
        _ pattern: String,
        resolver: @escaping @MainActor (TrapezioDeepLinkMatch) -> TrapezioDeepLinkTarget?
    ) {
        let compiled = CompiledRoute(
            segments: compilePathPattern(pattern),
            registrationIndex: nextRegistrationIndex,
            resolver: resolver
        )
        nextRegistrationIndex += 1
        routes.append(compiled)
        routes.sort { first, second in
            let specificity = compareRouteSpecificity(first.segments, second.segments)
            if specificity != 0 {
                return specificity < 0
            }
            return first.registrationIndex < second.registrationIndex
        }
    }

    /// Registers a modular ``TrapezioDeepLinkRoute``.
    public mutating func register<R: TrapezioDeepLinkRoute>(_ route: R) {
        register(route.pattern) { match in
            route.resolve(match)
        }
    }

    /// Resolves `url` against registered routes and returns the first matching
    /// ``TrapezioDeepLinkTarget``, or `nil` if the URL is disallowed or unmatched.
    public func resolve(_ url: URL) -> TrapezioDeepLinkTarget? {
        guard let parsed = parseDeepLinkURL(url), isAllowed(parsed) else {
            return nil
        }

        let effectiveSegments = effectivePathSegments(for: parsed)
        for route in routes {
            guard let pathMatch = matchPathSegments(route.segments, actual: effectiveSegments) else {
                continue
            }
            let match = TrapezioDeepLinkMatch(
                pathParams: pathMatch.params,
                queryParams: parsed.queryParameters,
                remainingPath: pathMatch.remainingPath
            )
            if let target = route.resolver(match) {
                return target
            }
        }
        return nil
    }

    /// Resolves `urlString` against registered routes and returns the first matching
    /// ``TrapezioDeepLinkTarget``, or `nil` if invalid, disallowed, or unmatched.
    public func resolve(_ urlString: String) -> TrapezioDeepLinkTarget? {
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        return resolve(url)
    }

    /// Resolves `url` and applies the resulting target to `navigator`.
    ///
    /// - Returns: `true` when `url` matched a route and updated `navigator`, `false` otherwise.
    @discardableResult
    public func handle(_ url: URL, navigator: any TrapezioNavigator) -> Bool {
        guard let target = resolve(url) else {
            deepLinkLogger.debug("Incoming deep link did not match any registered route.")
            return false
        }
        return applyDeepLinkTarget(target, to: navigator)
    }

    private func isAllowed(_ parsed: ParsedDeepLinkURL) -> Bool {
        if !allowedSchemes.isEmpty, !allowedSchemes.contains(parsed.scheme) {
            return false
        }
        let isWebScheme = parsed.scheme == "http" || parsed.scheme == "https"
        if isWebScheme, !allowedHosts.isEmpty, !allowedHosts.contains(parsed.host) {
            return false
        }
        return true
    }

    private func effectivePathSegments(for parsed: ParsedDeepLinkURL) -> [String] {
        let isWebScheme = parsed.scheme == "http" || parsed.scheme == "https"
        if !isWebScheme, !parsed.rawHost.isEmpty, !allowedHosts.contains(parsed.host) {
            return [parsed.rawHost] + parsed.pathSegments
        }
        return parsed.pathSegments
    }
}

@MainActor
internal func applyDeepLinkTarget(_ target: TrapezioDeepLinkTarget, to navigator: any TrapezioNavigator) -> Bool {
    switch target {
    case .stack(let screens, let append):
        guard !screens.isEmpty else { return false }
        if append {
            (navigator as? TrapezioStackNavigator)?.dismissAllOverlays()
            for screen in screens {
                navigator.goTo(screen)
            }
        } else {
            navigator.setStack(screens)
        }
        return true
    case .overlay(let screen, let style, let withNavigationStack):
        navigator.present(screen, style: style, withNavigationStack: withNavigationStack)
        return true
    case .tab(_, let nestedTarget):
        guard let nestedTarget else { return false }
        return applyDeepLinkTarget(nestedTarget, to: navigator)
    }
}

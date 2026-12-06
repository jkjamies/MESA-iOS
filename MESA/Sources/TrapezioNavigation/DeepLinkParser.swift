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

internal struct ParsedDeepLinkURL: Sendable {
    internal let scheme: String
    /// Lowercased host for case-insensitive allowlist comparison.
    internal let host: String
    /// Percent-decoded host preserving original casing for custom-scheme path promotion.
    internal let rawHost: String
    internal let pathSegments: [String]
    internal let queryParameters: [String: [String]]
}

internal enum PathSegment: Equatable, Sendable {
    case literal(String)
    case parameter(name: String)
    case wildcard
    case rest

    internal var specificityRank: Int {
        switch self {
        case .literal:
            return 4
        case .parameter:
            return 3
        case .wildcard:
            return 2
        case .rest:
            return 0
        }
    }
}

internal struct PathMatchResult: Sendable {
    internal let params: [String: String]
    internal let remainingPath: [String]
}

internal func parseDeepLinkURL(_ url: URL) -> ParsedDeepLinkURL? {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
        let rawScheme = components.scheme,
        !rawScheme.isEmpty
    else {
        return nil
    }

    // Reject authority credentials (`user:pass@host`) to prevent host-spoofing deep links.
    if components.user != nil || components.password != nil {
        return nil
    }

    let scheme = rawScheme.lowercased()
    let rawHost = components.host ?? ""
    let host = rawHost.lowercased()

    // Split the percent-encoded path first so an encoded slash (`%2F`) stays inside its segment,
    // while keeping interior empty segments (`//`) intact so they do not silently collapse.
    let pathSegments = splitEncodedPathSegments(components.percentEncodedPath)

    var queryParameters: [String: [String]] = [:]
    if let items = components.queryItems {
        for item in items where !item.name.isEmpty {
            queryParameters[item.name, default: []].append(item.value ?? "")
        }
    }

    return ParsedDeepLinkURL(
        scheme: scheme,
        host: host,
        rawHost: rawHost,
        pathSegments: pathSegments,
        queryParameters: queryParameters
    )
}

private func splitEncodedPathSegments(_ encodedPath: String) -> [String] {
    var trimmed = encodedPath[...]
    while trimmed.first == "/" {
        trimmed = trimmed.dropFirst()
    }
    while trimmed.last == "/" {
        trimmed = trimmed.dropLast()
    }
    guard !trimmed.isEmpty else { return [] }
    return trimmed.split(separator: "/", omittingEmptySubsequences: false).map { rawSegment in
        let string = String(rawSegment)
        return string.removingPercentEncoding ?? string
    }
}

internal func compilePathPattern(_ pattern: String) -> [PathSegment] {
    let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
    let rawSegments = trimmed.split(separator: "/").map(String.init).filter { !$0.isEmpty }

    var compiled: [PathSegment] = []
    compiled.reserveCapacity(rawSegments.count)
    var seenParams: Set<String> = []

    for (index, raw) in rawSegments.enumerated() {
        if raw == "**" {
            precondition(
                index == rawSegments.count - 1,
                "Catch-all segment '**' is only allowed at the end of pattern '\(pattern)'."
            )
            compiled.append(.rest)
        } else if raw == "*" {
            compiled.append(.wildcard)
        } else if raw.hasPrefix("{"), raw.hasSuffix("}"), raw.count > 2 {
            let start = raw.index(after: raw.startIndex)
            let end = raw.index(before: raw.endIndex)
            let name = String(raw[start..<end])
            precondition(
                seenParams.insert(name).inserted,
                "Duplicate parameter name '\(name)' in pattern '\(pattern)'."
            )
            compiled.append(.parameter(name: name))
        } else if raw.hasPrefix(":"), raw.count > 1 {
            let start = raw.index(after: raw.startIndex)
            let name = String(raw[start...])
            precondition(
                seenParams.insert(name).inserted,
                "Duplicate parameter name '\(name)' in pattern '\(pattern)'."
            )
            compiled.append(.parameter(name: name))
        } else {
            compiled.append(.literal(raw))
        }
    }

    return compiled
}

internal func matchPathSegments(_ pattern: [PathSegment], actual: [String]) -> PathMatchResult? {
    var params: [String: String] = [:]
    var actualIndex = 0

    for segment in pattern {
        if case .rest = segment {
            let remaining = actualIndex < actual.count ? Array(actual[actualIndex...]) : []
            return PathMatchResult(params: params, remainingPath: remaining)
        }

        guard actualIndex < actual.count else { return nil }
        let candidate = actual[actualIndex]

        switch segment {
        case .literal(let expected):
            guard candidate == expected else { return nil }
        case .parameter(let name):
            guard !candidate.isEmpty else { return nil }
            params[name] = candidate
        case .wildcard:
            guard !candidate.isEmpty else { return nil }
        case .rest:
            break
        }

        actualIndex += 1
    }

    guard actualIndex == actual.count else { return nil }
    return PathMatchResult(params: params, remainingPath: [])
}

/// Compares two compiled patterns by descending specificity using a provably transitive
/// lexicographical tuple over segment ranks (`literal(4) > parameter(3) > wildcard(2) >
/// endOfExactPattern(1) > rest(0)`).
///
/// Returns a negative value when `first` is more specific than `second`.
internal func compareRouteSpecificity(_ first: [PathSegment], _ second: [PathSegment]) -> Int {
    let maxLength = max(first.count, second.count)
    for index in 0..<maxLength {
        let firstRank = specificityRank(for: first, at: index)
        let secondRank = specificityRank(for: second, at: index)
        if firstRank != secondRank {
            return secondRank - firstRank
        }
    }
    return 0
}

private func specificityRank(for segments: [PathSegment], at index: Int) -> Int {
    if index < segments.count {
        return segments[index].specificityRank
    }
    return segments.last == .rest ? 0 : 1
}

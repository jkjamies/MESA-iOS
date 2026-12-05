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
    internal let host: String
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
            return 3
        case .parameter:
            return 2
        case .wildcard:
            return 1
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
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
        let rawScheme = components.scheme,
        !rawScheme.isEmpty
    else {
        return nil
    }

    let scheme = rawScheme.lowercased()
    let host = (components.host ?? "").lowercased()

    // Split the percent-encoded path first so an encoded slash (`%2F`) stays inside its segment.
    let pathSegments = components.percentEncodedPath
        .split(separator: "/")
        .map { rawSegment -> String in
            let string = String(rawSegment)
            return string.removingPercentEncoding ?? string
        }

    var queryParameters: [String: [String]] = [:]
    if let items = components.queryItems {
        for item in items where !item.name.isEmpty {
            queryParameters[item.name, default: []].append(item.value ?? "")
        }
    }

    return ParsedDeepLinkURL(
        scheme: scheme,
        host: host,
        pathSegments: pathSegments,
        queryParameters: queryParameters
    )
}

internal func compilePathPattern(_ pattern: String) -> [PathSegment] {
    let rawSegments = pattern
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .split(separator: "/")
        .map(String.init)
        .filter { !$0.isEmpty }

    var compiled: [PathSegment] = []
    compiled.reserveCapacity(rawSegments.count)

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
            compiled.append(.parameter(name: String(raw[start..<end])))
        } else if raw.hasPrefix(":"), raw.count > 1 {
            let start = raw.index(after: raw.startIndex)
            compiled.append(.parameter(name: String(raw[start...])))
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
            break
        case .rest:
            break
        }

        actualIndex += 1
    }

    guard actualIndex == actual.count else { return nil }
    return PathMatchResult(params: params, remainingPath: [])
}

/// Compares two compiled patterns by descending specificity (`literal > parameter > wildcard > rest`),
/// returning a negative value when `first` is more specific than `second`.
internal func compareRouteSpecificity(_ first: [PathSegment], _ second: [PathSegment]) -> Int {
    let minLength = min(first.count, second.count)
    for index in 0..<minLength {
        let diff = second[index].specificityRank - first[index].specificityRank
        if diff != 0 {
            return diff
        }
    }

    let firstHasRest = first.last == .rest
    let secondHasRest = second.last == .rest
    if firstHasRest != secondHasRest {
        return firstHasRest ? 1 : -1
    }
    return second.count - first.count
}

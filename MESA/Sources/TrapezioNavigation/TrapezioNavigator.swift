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

/// Hoists navigation and coordination logic out of the feature.
@MainActor
public protocol TrapezioNavigator: AnyObject {

    // MARK: - Navigation

    /// Requests navigation to a strongly-typed TrapezioScreen.
    ///
    /// - Note: The stack-backed implementation ignores a push whose screen is already on top of
    ///   the stack (including the root screen when the path is empty), so a double tap cannot
    ///   enqueue the destination twice. Pushing the same route again from a deeper screen still works.
    func goTo(_ screen: any TrapezioScreen)

    /// Replaces the current navigation stack with `screens`, where the first element becomes the
    /// root and any subsequent elements are pushed on top in order.
    ///
    /// If `screens` is empty, the call is a no-op. If the new root equals the current root screen,
    /// the root entry's identity is preserved so it is not unnecessarily rebuilt. Any unconsumed
    /// results belonging to removed entries are discarded.
    func setStack(_ screens: [any TrapezioScreen])

    // MARK: - Overlays

    /// Presents `screen` as a modal overlay (sheet, full-screen cover, or dialog).
    ///
    /// Inside the presented screen, calling ``dismiss()`` or ``popWithResult(key:result:)``
    /// dismisses the overlay automatically and delivers any result to the presenting entry.
    ///
    /// - Parameters:
    ///   - screen: The screen to present.
    ///   - style: Visual presentation style (`.sheet()`, `.fullScreenCover`, or `.dialog`).
    ///   - withNavigationStack: When `true`, mounts an isolated child navigation stack inside the
    ///     overlay so multi-step modal flows can push screens via ``goTo(_:)``.
    func present(
        _ screen: any TrapezioScreen,
        style: TrapezioPresentationStyle,
        withNavigationStack: Bool
    )

    // MARK: - Dismissal

    /// Dismisses the current active feature (or active modal overlay).
    func dismiss()

    /// Pops to the root of the current navigation stack.
    func dismissToRoot()

    /// Requests dismissal back to a specific strongly-typed TrapezioScreen.
    func dismissTo(_ screen: any TrapezioScreen)

    // MARK: - Result Passing

    /// Dismisses the current screen (or active modal overlay) and delivers `result` to the
    /// receiving backstack entry below it.
    ///
    /// If already at the root screen with no presenting overlay (nothing to dismiss), the call is
    /// a no-op and `result` is discarded rather than stranded. Results are scoped to the receiving
    /// entry and discarded automatically if that entry leaves the stack without consuming them.
    ///
    /// For overlays that do not re-fire SwiftUI `onAppear` on dismissal (sheets, dialogs, and macOS
    /// full-screen covers), this triggers `TrapezioLifecycle.onNavigationResult()` immediately.
    /// On iOS, `.fullScreenCover` dismissal re-fires `onAppear()` directly, matching pushed screens.
    ///
    /// - Parameters:
    ///   - key: Unique key matching the consumer's `consumeResult(forKey:)` call.
    ///   - result: The result data to pass back.
    func popWithResult<R: TrapezioNavigationResult>(key: String, result: R)

    /// Consumes and returns the pending result for `key` on the current backstack entry, or `nil` if none.
    /// Results are single-consumption: calling this a second time returns `nil`.
    func consumeResult(forKey key: String) -> (any TrapezioNavigationResult)?

    /// Type-safe convenience that consumes and casts the pending result for `key` on the current entry.
    /// Returns `nil` if no result exists or if the result is not of the expected type (preserving
    /// the stored result on type mismatch).
    func consumeResult<R: TrapezioNavigationResult>(forKey key: String, as type: R.Type) -> R?

    /// Removes all unconsumed results across all entries.
    /// Call during screen lifecycle teardown to prevent stale results from accumulating.
    func clearResults()
}

extension TrapezioNavigator {
    /// Presents `screen` as a single-screen modal sheet using default options.
    public func present(_ screen: any TrapezioScreen) {
        present(screen, style: .sheet(), withNavigationStack: false)
    }

    /// Presents `screen` as a single-screen modal overlay with the given `style`.
    public func present(_ screen: any TrapezioScreen, style: TrapezioPresentationStyle) {
        present(screen, style: style, withNavigationStack: false)
    }

    /// Presents `screen` as a modal sheet, optionally wrapped in an isolated navigation stack.
    public func present(_ screen: any TrapezioScreen, withNavigationStack: Bool) {
        present(screen, style: .sheet(), withNavigationStack: withNavigationStack)
    }
}

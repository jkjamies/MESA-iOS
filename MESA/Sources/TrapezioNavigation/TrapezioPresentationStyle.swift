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

import CoreGraphics
import Foundation

/// Presentation options for modal sheets opened via
/// ``TrapezioNavigator/present(_:style:withNavigationStack:)``.
public struct TrapezioSheetOptions: Equatable, Sendable {

    /// Height detent for a presented sheet.
    public enum Detent: Hashable, Sendable {
        case medium
        case large
        /// Fractional height of the screen (`0 < value <= 1`; out-of-range or non-finite values are clamped safely).
        case fraction(CGFloat)
    }

    /// Supported sheet detents. Defaults to `[.large]`.
    public let detents: [Detent]

    /// Whether the sheet displays the standard top drag indicator. Defaults to `true`.
    public let showsDragIndicator: Bool

    /// Whether interactive swipe-to-dismiss is disabled. Defaults to `false`.
    public let interactiveDismissDisabled: Bool

    public init(
        detents: [Detent] = [.large],
        showsDragIndicator: Bool = true,
        interactiveDismissDisabled: Bool = false
    ) {
        self.detents = detents
        self.showsDragIndicator = showsDragIndicator
        self.interactiveDismissDisabled = interactiveDismissDisabled
    }
}

/// Visual presentation style for modal overlays opened via
/// ``TrapezioNavigator/present(_:style:withNavigationStack:)``.
public enum TrapezioPresentationStyle: Equatable, Sendable {
    /// Presents the screen in a modal sheet.
    case sheet(TrapezioSheetOptions = TrapezioSheetOptions())

    /// Presents the screen as a full-screen modal cover (falls back to a sheet on macOS).
    case fullScreenCover

    /// Presents the screen centered over a dimmed modal scrim.
    case dialog
}

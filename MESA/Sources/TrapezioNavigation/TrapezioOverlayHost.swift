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

import SwiftUI
import Trapezio

internal typealias TrapezioScreenViewBuilder =
    @MainActor (any TrapezioScreen, any TrapezioNavigator, any TrapezioInterop) -> AnyView

/// Internal representation of a presented modal overlay and its isolated navigator.
@MainActor
internal final class TrapezioOverlayEntry: Identifiable {
    internal let id: UUID
    internal let screen: any TrapezioScreen
    internal let style: TrapezioPresentationStyle
    internal let withNavigationStack: Bool
    internal let presentingEntryId: UUID
    internal let navigator: TrapezioStackNavigator

    internal init(
        id: UUID,
        screen: any TrapezioScreen,
        style: TrapezioPresentationStyle,
        withNavigationStack: Bool,
        presentingEntryId: UUID,
        navigator: TrapezioStackNavigator
    ) {
        self.id = id
        self.screen = screen
        self.style = style
        self.withNavigationStack = withNavigationStack
        self.presentingEntryId = presentingEntryId
        self.navigator = navigator
    }
}

/// Renders a single backstack entry and passes its targeted overlay result-delivery signal
/// down via environment without forcing sibling entries to re-evaluate.
internal struct TrapezioEntryView: View {
    internal let entry: TrapezioAnyScreen
    internal let navigator: TrapezioStackNavigator
    internal let builder: TrapezioScreenViewBuilder

    internal var body: some View {
        builder(entry.base, navigator, navigator.interop)
            .environment(\.trapezioNavigationResultVersion, navigator.resultVersion(for: entry.id))
    }
}

/// Attaches modal presentation modifiers (`.sheet`, `.fullScreenCover`, and dialog scrim)
/// driven by `navigator.activeOverlay`.
internal struct TrapezioOverlayHostModifier: ViewModifier {
    internal let navigator: TrapezioStackNavigator
    internal let builder: TrapezioScreenViewBuilder

    private var sheetBinding: Binding<TrapezioOverlayEntry?> {
        Binding(
            get: { navigator.sheetOverlay },
            set: { newValue in
                if newValue == nil, let current = navigator.sheetOverlay {
                    navigator.handleOverlayDismissed(id: current.id)
                }
            }
        )
    }

    #if !os(macOS)
        private var fullScreenBinding: Binding<TrapezioOverlayEntry?> {
            Binding(
                get: { navigator.fullScreenOverlay },
                set: { newValue in
                    if newValue == nil, let current = navigator.fullScreenOverlay {
                        navigator.handleOverlayDismissed(id: current.id)
                    }
                }
            )
        }
    #endif

    internal func body(content: Content) -> some View {
        #if os(macOS)
            content
                .sheet(item: sheetBinding) { overlay in
                    TrapezioOverlayContentView(overlay: overlay, builder: builder)
                }
                .overlay {
                    dialogOverlayView
                }
        #else
            content
                .sheet(item: sheetBinding) { overlay in
                    TrapezioOverlayContentView(overlay: overlay, builder: builder)
                }
                .fullScreenCover(item: fullScreenBinding) { overlay in
                    TrapezioOverlayContentView(overlay: overlay, builder: builder)
                }
                .overlay {
                    dialogOverlayView
                }
        #endif
    }

    @ViewBuilder
    private var dialogOverlayView: some View {
        if let dialog = navigator.dialogOverlay {
            ZStack {
                Color.black.opacity(0.4)
                    .ignoresSafeArea()
                    .onTapGesture {
                        navigator.handleOverlayDismissed(id: dialog.id)
                    }

                TrapezioOverlayContentView(overlay: dialog, builder: builder)
                    .padding(24)
            }
            .accessibilityAddTraits(.isModal)
            .transition(.opacity)
        }
    }
}

private struct TrapezioOverlayContentView: View {
    let overlay: TrapezioOverlayEntry
    let builder: TrapezioScreenViewBuilder

    var body: some View {
        baseContent
            .modifier(TrapezioSheetOptionsModifier(style: overlay.style))
            .modifier(TrapezioOverlayHostModifier(navigator: overlay.navigator, builder: builder))
    }

    @ViewBuilder
    private var baseContent: some View {
        if overlay.withNavigationStack {
            TrapezioModalNavigationStackView(navigator: overlay.navigator, builder: builder)
        } else {
            TrapezioEntryView(
                entry: overlay.navigator.rootEntry,
                navigator: overlay.navigator,
                builder: builder
            )
            .id(overlay.navigator.rootEntry.id)
        }
    }
}

private struct TrapezioModalNavigationStackView: View {
    @Bindable var navigator: TrapezioStackNavigator
    let builder: TrapezioScreenViewBuilder

    var body: some View {
        NavigationStack(path: $navigator.path) {
            TrapezioEntryView(
                entry: navigator.rootEntry,
                navigator: navigator,
                builder: builder
            )
            .id(navigator.rootEntry.id)
            .navigationDestination(for: TrapezioAnyScreen.self) { anyScreen in
                TrapezioEntryView(entry: anyScreen, navigator: navigator, builder: builder)
            }
        }
    }
}

private struct TrapezioSheetOptionsModifier: ViewModifier {
    let style: TrapezioPresentationStyle

    func body(content: Content) -> some View {
        if case .sheet(let options) = style {
            let detents = Set(options.detents.map(presentationDetent(for:)))
            if detents.isEmpty {
                content
                    .presentationDragIndicator(options.showsDragIndicator ? .visible : .hidden)
                    .interactiveDismissDisabled(options.interactiveDismissDisabled)
            } else {
                content
                    .presentationDetents(detents)
                    .presentationDragIndicator(options.showsDragIndicator ? .visible : .hidden)
                    .interactiveDismissDisabled(options.interactiveDismissDisabled)
            }
        } else {
            content
        }
    }

    private func presentationDetent(for detent: TrapezioSheetOptions.Detent) -> PresentationDetent {
        switch detent {
        case .medium:
            return .medium
        case .large:
            return .large
        case .fraction(let value):
            return .fraction(value)
        }
    }
}

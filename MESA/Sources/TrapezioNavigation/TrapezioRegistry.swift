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
import os

private let registryLogger = Logger(subsystem: "Trapezio", category: "Registry")

/// Builds the SwiftUI view for a specific ``TrapezioScreen`` type.
///
/// Conform your feature factories to `TrapezioScreenFactory` and register them in a
/// ``TrapezioRegistry`` so ``TrapezioNavigationHost`` can resolve screens without a
/// monolithic `switch` statement.
///
/// ```swift
/// struct CounterFactory: TrapezioScreenFactory {
///     func make(
///         screen: CounterScreen,
///         navigator: any TrapezioNavigator,
///         interop: any TrapezioInterop
///     ) -> some View {
///         TrapezioContainer(
///             makeStore: CounterStore(
///                 screen: screen,
///                 divideUsecase: DivideUsecase(),
///                 navigator: navigator,
///                 interop: interop
///             ),
///             ui: CounterUI()
///         )
///     }
/// }
/// ```
@MainActor
public protocol TrapezioScreenFactory {
    associatedtype Screen: TrapezioScreen
    associatedtype Body: View

    /// Builds the destination view for `screen`.
    ///
    /// Build the feature's full dependency graph inside `TrapezioContainer`'s `makeStore`
    /// autoclosure so dependencies are constructed once per view identity.
    @ViewBuilder
    func make(
        screen: Screen,
        navigator: any TrapezioNavigator,
        interop: any TrapezioInterop
    ) -> Body
}

/// Maps concrete ``TrapezioScreen`` types to view factories.
///
/// Pass a configured registry to ``TrapezioNavigationHost/init(root:registry:onInterop:)``
/// to decouple the navigation host from individual feature factories:
///
/// ```swift
/// let registry = TrapezioRegistry {
///     $0.register(CounterFactory())
///     $0.register(SummaryFactory())
/// }
///
/// TrapezioNavigationHost(root: CounterScreen(initialValue: 0), registry: registry)
/// ```
///
/// Registering a second factory for the same screen type replaces the earlier registration.
/// If a screen is pushed whose type has no registered factory, `onMissingScreen` is called
/// when supplied; otherwise a fault is logged and `EmptyView` is rendered.
@MainActor
public struct TrapezioRegistry {

    /// Fallback rendered when a screen type has no registered factory.
    public typealias FallbackBuilder = @MainActor (
        _ screen: any TrapezioScreen,
        _ navigator: any TrapezioNavigator,
        _ interop: any TrapezioInterop
    ) -> AnyView

    private typealias ErasedFactory = @MainActor (
        _ screen: any TrapezioScreen,
        _ navigator: any TrapezioNavigator,
        _ interop: any TrapezioInterop
    ) -> AnyView

    private var factories: [ObjectIdentifier: ErasedFactory] = [:]
    private let onMissingScreen: FallbackBuilder?

    /// Creates an empty registry.
    public init() {
        self.onMissingScreen = nil
    }

    /// Creates and configures a registry in a single expression.
    ///
    /// - Parameter configure: Closure registering screen factories on the new registry.
    public init(_ configure: (inout TrapezioRegistry) -> Void) {
        self.onMissingScreen = nil
        configure(&self)
    }

    /// Creates a registry with a fallback for unregistered screens and optional configuration.
    ///
    /// - Parameters:
    ///   - onMissingScreen: Fallback view builder invoked when a screen type has no registered factory.
    ///   - configure: Optional closure registering screen factories on the new registry.
    public init(
        onMissingScreen: @escaping FallbackBuilder,
        configure: ((inout TrapezioRegistry) -> Void)? = nil
    ) {
        self.onMissingScreen = onMissingScreen
        configure?(&self)
    }

    /// Registers a closure factory for a concrete ``TrapezioScreen`` type.
    ///
    /// Re-registering the same screen type replaces the previous factory.
    public mutating func register<S: TrapezioScreen, Content: View>(
        _ screenType: S.Type = S.self,
        @ViewBuilder factory: @escaping @MainActor (
            _ screen: S,
            _ navigator: any TrapezioNavigator,
            _ interop: any TrapezioInterop
        ) -> Content
    ) {
        let key = ObjectIdentifier(screenType)
        factories[key] = { screen, navigator, interop in
            guard let typedScreen = screen as? S else {
                registryLogger.fault(
                    "TrapezioRegistry type mismatch: registered \(String(describing: S.self)), received \(String(describing: type(of: screen)))."
                )
                return AnyView(EmptyView())
            }
            return AnyView(factory(typedScreen, navigator, interop))
        }
    }

    /// Registers a ``TrapezioScreenFactory`` instance for its `Screen` type.
    public mutating func register<F: TrapezioScreenFactory>(_ factory: F) {
        register(F.Screen.self) { screen, navigator, interop in
            factory.make(screen: screen, navigator: navigator, interop: interop)
        }
    }

    /// Returns `true` when a factory is registered for `screen`'s concrete type.
    public func canResolve(_ screen: any TrapezioScreen) -> Bool {
        factories[ObjectIdentifier(type(of: screen))] != nil
    }

    /// Returns `true` when a factory is registered for `screenType`.
    public func canResolve<S: TrapezioScreen>(_ screenType: S.Type) -> Bool {
        factories[ObjectIdentifier(screenType)] != nil
    }

    /// Resolves `screen` into its view, or returns `nil` if no factory is registered.
    public func resolve(
        _ screen: any TrapezioScreen,
        navigator: any TrapezioNavigator,
        interop: any TrapezioInterop
    ) -> AnyView? {
        factories[ObjectIdentifier(type(of: screen))]?(screen, navigator, interop)
    }

    /// Resolves `screen` into its view, falling back to `onMissingScreen` or logging a fault
    /// and returning `EmptyView` when unregistered.
    internal func view(
        for screen: any TrapezioScreen,
        navigator: any TrapezioNavigator,
        interop: any TrapezioInterop
    ) -> AnyView {
        if let resolved = resolve(screen, navigator: navigator, interop: interop) {
            return resolved
        }
        if let onMissingScreen {
            return onMissingScreen(screen, navigator, interop)
        }
        // Dynamic description defaults to `.private` in OSLog, keeping route parameters redacted.
        registryLogger.fault(
            "No factory registered in TrapezioRegistry for screen type \(String(describing: type(of: screen)))."
        )
        return AnyView(EmptyView())
    }
}

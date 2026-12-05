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
import TrapezioNavigation

struct ContentView: View {
    private static let registry = TrapezioRegistry {
        $0.register(CounterFactory())
        $0.register(SummaryFactory())
    }

    static let deepLinkRouter = TrapezioDeepLinkRouter {
        $0.allowSchemes(["mesa", "https"])
        $0.allowHosts(["mesa.app"])

        $0.register("counter") { _ in
            .stack([CounterScreen(initialValue: 0)])
        }
        $0.register("counter/:initialValue") { match in
            guard let initialValue = match.intParam("initialValue") else { return nil }
            return .stack([CounterScreen(initialValue: initialValue)])
        }
        $0.register("summary/:value") { match in
            guard let value = match.intParam("value") else { return nil }
            return .stack([CounterScreen(initialValue: 0), SummaryScreen(value: value)])
        }
    }

    var body: some View {
        TrapezioNavigationHost(
            root: CounterScreen(initialValue: 0),
            registry: Self.registry,
            onInterop: { event in
                // Handle interop events at the app root
                if let appEvent = event as? AppInterop {
                    switch appEvent {
                    case .showAlert(let message):
                        print("App Interop: Alert requested - \(message)")
                    }
                }
            },
            deepLinkRouter: Self.deepLinkRouter
        )
    }
}

#Preview {
    TrapezioNavigationHost(
        root: CounterScreen(initialValue: 99),
        registry: TrapezioRegistry {
            $0.register(CounterFactory())
            $0.register(SummaryFactory())
        }
    )
}

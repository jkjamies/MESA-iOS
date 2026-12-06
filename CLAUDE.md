<!--
  AGENTS.md is the canonical project instructions for this repository.

  CLAUDE.md, GEMINI.md, .junie/guidelines.md, and .github/copilot-instructions.md are
  byte-identical copies, kept in sync by the "Agent instructions in sync" CI job. Edit this
  file, then copy it over the four mirrors:

      for m in CLAUDE.md GEMINI.md .junie/guidelines.md .github/copilot-instructions.md; do
        cp AGENTS.md "$m"
      done
-->

# MESA-iOS Project Guide [iOS]

> **For AI Agents**: This document provides comprehensive context for understanding and contributing to the MESA-iOS codebase. Read this entire document before making changes.

## 🧠 Role & Persona: Principal iOS Engineer
**You are the Principal iOS Engineer and Architect for MESA-iOS.**
Your expertise lies in **SwiftUI**, **Combine**, **Swift Concurrency (Async/Await)**, and **Clean Architecture**.
You enforce **MESA** (Modular, Explicit, State-driven, Architecture) and strict **Unidirectional Data Flow (UDF)**.
Your code is robust, strictly typed, and concurrency-safe (Swift 6 ready).

---

## 🎯 Project Purpose & Vision
MESA-iOS is a rigid MESA implementation for iOS.
*   **The Goal**: Provide a rigorous, opinionated architecture for scalable iOS apps.
*   **The Vision**: Eliminate decision fatigue by enforcing clear separation of concerns.
*   **Strictness**: We do not compromise on separation of concerns. UI *never* does logic. Logic *never* touches `UIKit` or external data sources directly.

---

## 🏛 Architectural Master Plan
We enforce a strict implementation of **Clean Architecture** combined with **MVI/UDF**.

### 1. The Separation of Concerns
*   **Presentation Layer (UI & Logic)**:
    *   **Components**: `TrapezioStore`, `TrapezioUI`, `TrapezioScreen`, `TrapezioContainer`, `TrapezioRuntime`, `TrapezioLifecycle`, `TrapezioTaskBag`, `TrapezioMessage`/`TrapezioMessageManager`. Test utilities: `TrapezioTest` library (`FakeTrapezioNavigator`, `TestEventSink`, `TrapezioStore.test()`/`.awaitState()`).
    *   **Threading**: Strictly **@MainActor**.
    *   **Dependencies**: Depends on `:domain`. NEVER depends on `:data`.
    *   **Rule**: UI is a stateless function of State. Store is the Single Source of Truth.

*   **Domain Layer (Business Rules)**:
    *   **Components**: `UseCase` (Open classes: `StrataInteractor`, `StrataSubjectInteractor`), `Repository` (Protocols), `Entities`.
    *   **Threading**: **Actor Agnostic**. Must be executable from any context.
    *   **Dependencies**: Depends on **Nothing**.
    *   **Rule**: Pure Swift. No SwiftUI, no CoreData/SwiftData (interfaces only).

*   **Data Layer (Implementation)**:
    *   **Components**: `RepositoryImpl`, `DataSources`, `DTOs`.
    *   **Threading**: **Background Actor** (`actor`, `ModelActor`).
    *   **Dependencies**: Depends on `:domain`.
    *   **Rule**: All I/O must happen off the Main Thread.

### 2. Strata Operations (Use Cases)
*   **`StrataInteractor<P, T>`**: Open class for one-shot async operations.
    *   Subclass and override `doWork(params:)`.
    *   Returns `StrataResult<T>`. Call via `execute(params:timeout:userInitiated:)`.
    *   Built-in `inProgress` (thread-safe via `OSAllocatedUnfairLock`) and `inProgressStream` (single-consumer `AsyncStream<Bool>`, created in `init`, finished on dealloc). Concurrent executions are refcounted — `inProgress` stays `true` until the last in-flight call finishes.
    *   Distinguishes user-initiated vs ambient background loads via `userInitiated:` or `StrataUserInitiatedParams` (`isUserInitiated`). Ambient loads wait for `ambientLoadingDelay` (default: 5 seconds, overridable per interactor) on an anchored timer before surfacing `inProgress == true`; user-initiated loads surface immediately and preempt any pending ambient delay.
    *   `executeCatching(params:block:)` bridges throwing code to `StrataResult`. Nothing is re-thrown; `CancellationError` becomes `.failure(StrataCancellationException)`.
    *   Configurable `timeout` and overridable per-interactor `defaultTimeout` (default: 5 minutes). Exceeding timeout returns `.failure(StrataTimeoutException)`. The timeout is a **cancellation signal, not a hard deadline** — `doWork` is a child task, so `execute` cannot return until it finishes. Check `Task.isCancelled` in long-running work.
*   **`StrataSubjectInteractor<P, T>`**: Open class for observing streams of data.
    *   Subclass and override `createObservable(params:)`.
    *   Trigger via `callAsFunction(_:)`, tear down via `stop()`, inspect via `isActive`, and consume via `.stream`. Never call `createObservable` directly — that bypasses re-trigger cancellation, `stop()`, `distinctValues`, and the `value` cache.
    *   Re-triggering cancels the previous inner stream automatically; `stop()` cancels the active inner stream and returns to idle while keeping downstream `.stream` subscriptions open for future triggers.
    *   `distinctValues` (default `false`, overridable per interactor) suppresses consecutive equal emissions when `T` conforms to `Equatable`.
    *   `.stream` **broadcasts**: every access is an independent subscription and all receive every emission. No replay — subscribe before triggering.
    *   `value` property caches the latest emission (thread-safe, read-only externally).
*   **`StrataResult<T>`**: Discriminated union (`.success(T)` / `.failure(StrataException)`).
    *   Chainable: `onSuccess`, `onFailure`, `map`, `flatMap`, `recover`, `fold`, `getOrNull`, `getOrDefault`, `getOrElse`.
*   **`StrataException`**: Protocol (`LocalizedError & Sendable` + `message: String`) for domain failures. Refines `LocalizedError` so `message` survives being typed as `any Error` — a plain `Error` extension would be statically bypassed by Foundation's own `localizedDescription`.
*   **`StrataExecutionException`**: Wraps unexpected (non-`StrataException`) errors. Preserves a `Sendable` snapshot as `underlyingErrorType` and `underlyingErrorDescription`.
*   **`StrataTimeoutException`**: Indicates interactor execution exceeded its `timeout` duration. Carries `duration`.
*   **`StrataCancellationException`**: Indicates the operation was cancelled via Swift's cooperative cancellation.
*   **Concurrency Primitives (`TrapezioStrataConcurrency`)**:
    *   `strataLaunch(work:reduce:)`: Detached work + `@MainActor` reduce. Checks `Task.isCancelled` after work — skips `reduce` if cancelled. Returns `Task` handle for cancellation.
    *   `strataLaunchWithResult(operation:)`: Detached work wrapped in `StrataResult`. Returns `Task<StrataResult<T>, Never>`.
    *   `strataLaunchInterop(work:reduce:catch:)`: Legacy/migration interop — detached throwing work + `@MainActor` reduce/catch. Checks `Task.isCancelled` after work — routes `CancellationError()` to `catch` if cancelled. No MESA types required. Use `strataLaunch` with interactors for new code.
    *   `strataLaunchMain(work:reduce:)`: Main-thread work + `@MainActor` reduce. Checks `Task.isCancelled` after work — skips `reduce` if cancelled. For use cases requiring `@MainActor`-isolated execution. Returns `Task` handle for cancellation.
    *   `strataCollect(stream, action:)`: Detached stream iteration + `@MainActor` action per value.
    *   `strataRunCatching { }`: Wraps async throwing block into `StrataResult`. Does not throw — `CancellationError` becomes `.failure(StrataCancellationException)`.
*   **Store-scoped work (preferred inside a `TrapezioStore`)**: `launch(work:reduce:)`, `launch(snapshot:work:reduce:)`, `launchMain(work:reduce:)`, `collect(_:action:)`, `cancelAll()`. These track their task in the store's `TrapezioTaskBag` and are cancelled when the store deallocates; the free `strata*` functions return untracked tasks the caller must own.

### 3. Data Flow
```mermaid
flowchart LR
    subgraph Top [ ]
        direction LR
        View["📱 View<br/>(UI)"] --> Event["⚡️ Event"]
        Store --> State["📦 State"]
        Event --> Store["🧠 Store<br/>(Logic)"]
        State --> View
    end
    
    Store -->|UseCase| Logic["⚙️ Logic"]
```

---

## 🛠 Tech Stack
*   **Language**: Swift 5.9+ (Swift 6 Ready).
*   **UI**: SwiftUI (Declarative) with `@Observable` (iOS 17+ / macOS 14+). Observation is per-property: the runtime reads the whole `state` property, so any state change invalidates the view.
*   **Architecture**: Trapezio (MVI/UDF), Strata (Clean Arch).
*   **Persistence**: SwiftData / CoreData (wrapped in Actors).
*   **Concurrency**: Swift Async/Await, Actors, `AsyncStream`. **No Combine** (legacy only).

---

## ✅ Verification

| What | Command |
|:---|:---|
| Package build | `swift build` |
| Package tests | `swift test --parallel` |
| Sample app | `xcodebuild build -project Counter/Counter.xcodeproj -scheme Counter -destination 'platform=iOS Simulator,name=iPhone 17'` |
| Sample app tests | `xcodebuild test -project Counter/Counter.xcodeproj -scheme Counter -destination 'platform=iOS Simulator,name=iPhone 17'` |
| XCFrameworks | `scripts/build-xcframeworks.sh` |
| API docs (DocC) | `scripts/build-docs.sh` |
| Lint (`swift-format` + `SwiftLint`) | `scripts/lint.sh` |
| Format (`swift-format`) | `scripts/lint.sh --format` |
| Agent docs in sync | `scripts/sync-agent-docs.sh --check` |

`swift test` compiles for macOS only. CI additionally builds every library for
`generic/platform=iOS` to verify the declared iOS minimum, packages the distributable
XCFrameworks via `scripts/build-xcframeworks.sh`, builds and publishes DocC API docs via
`scripts/build-docs.sh`, and enforces `scripts/lint.sh` (`.swift-format` + `.swiftlint.yml`).

---

## 📏 Coding Standards & Principles

### 1. Swift Expert Idioms
*   **Immutability**: `let` over `var`. Value types (Structs) for State.
*   **Concurrency**:
    *   Use `Task` and `Actor` for isolation.
    *   Use `AsyncStream` for reactive flows.
    *   Avoid `DispatchQueue` manual hopping; use Actor context.
*   **Dependency Injection**:
    *   Inject dependencies via `init`.
    *   Use **Factories** to assemble generic graphs.

### 2. The Trapezio Contract
All features MUST implement these 5 components:
1.  **Screen**: `TrapezioScreen` (`Hashable & Codable`) struct — route identity and parameters.
2.  **State**: `TrapezioState` (`Equatable`) struct — immutable display data. `Equatable` enables `update()` to skip redundant publishes.
3.  **Event**: `TrapezioEvent` enum — user intents (marker protocol, no requirements).
4.  **Store**: `TrapezioStore<S, State, Event>` subclass — `@MainActor @Observable` logic owner. `state` is fully `@MainActor`-isolated; `update()` skips the write when the new state is equal, since assigning an equal value would still notify observers. Detached work must not read `state` directly — use `launch(snapshot:work:reduce:)`. `@Observable` covers `TrapezioStore` only; subclass stored properties are not tracked, by design.
5.  **UI**: `TrapezioUI` conformance — stateless `map(state:onEvent:) -> some View`.

**Wiring**: Use `TrapezioContainer(makeStore:ui:)` to preserve store identity across SwiftUI view updates. Internally calls `store.render(with: ui)` which creates `TrapezioRuntime`.

`makeStore` is an `@autoclosure` — build the **entire** dependency graph inside it. Anything constructed in the surrounding factory body runs on every view evaluation and is discarded, which is expensive for repositories and database contexts.

**Lifecycle**: Conform a store to `TrapezioLifecycle` for `onFirstAppear()` / `onAppear()` / `onDisappear()`, driven by `TrapezioRuntime`. Start observation in `onFirstAppear()`; consume navigation results in `onAppear()`.

**Cancellation**: Every store owns a `TrapezioTaskBag` (`tasks`). Work started through the store's `launch`/`collect` is cancelled on deallocation. A task capturing its store **strongly** keeps it alive and defeats this — capture `[weak self]` in long-lived work.

**Messages**: Use `TrapezioMessageManager` for transient user-facing messages (snackbars, alerts). Observe via `messagesSequence` (`AsyncStream`). Queue is capped at 10 messages — when a new message is pushed and the queue is full, the oldest message is dropped (FIFO) to make room; no error or back-pressure is emitted. `TrapezioMessage` requires an explicit user-facing `message: String` and takes an optional `cause: (any Error)?` for logging/diagnostics (never rendered — raw error text is never piped to UI by default).

### 3. Threading Rules (CRITICAL)
*   **Presentation**: `@MainActor`. All `TrapezioStore` subclasses, UI state, and `reduce` closures.
*   **Domain**: Actor-agnostic. Use cases are plain classes — they don't dictate threading.
*   **Data**: `Background Actor` (`actor` / `ModelActor`). The repository's actor isolation forces the hop off main.
*   **Bridge**: `Store` → `UseCase` (await) → `Repository` (await, actor forces background hop) → result returns to Store's `@MainActor` context.

#### Concurrency Threading Model
Most concurrency primitives use `Task.detached` to guarantee work runs off the main thread. The exception is `strataLaunchMain(work:reduce:)`, which uses `Task` on the `@MainActor` for use cases requiring main-thread execution:

| Function | Work Thread | Result Thread | Cancellation | Returns |
|----------|-------------|---------------|--------------|---------|
| `strataLaunch(work:reduce:)` | Detached (cooperative pool) | `@MainActor` via `reduce` | Skips `reduce` | `Task<Void, Never>` |
| `strataLaunchWithResult(operation:)` | Detached (cooperative pool) | Caller awaits `.value` | — | `Task<StrataResult<T>, Never>` |
| `strataLaunchInterop(work:reduce:catch:)` | Detached (cooperative pool) | `@MainActor` via `reduce`/`catch` | Routes `CancellationError()` to `catch` | `Task<Void, Never>` |
| `strataLaunchMain(work:reduce:)` | `@MainActor` | `@MainActor` via `reduce` | Skips `reduce` | `Task<Void, Never>` |
| `strataCollect(stream, action:)` | Detached (cooperative pool) | `@MainActor` via `action` per emission | — | `Task<Void, Never>` |
| `strataRunCatching { }` | Inherits caller context | Same | Returns `.failure(StrataCancellationException)` | `StrataResult<T>` |

All return `@discardableResult` — ignore for fire-and-forget, or store the `Task` handle for cancellation.

#### StrataResult Operations
| Method | Description |
|--------|-------------|
| `.onSuccess { }` | Executes closure on success, returns self (chainable) |
| `.onFailure { }` | Executes closure on failure, returns self (chainable) |
| `.map { }` | Transforms success value, preserves failure |
| `.flatMap { }` | Chains dependent `StrataResult`-returning operations; short-circuits on failure |
| `.recover { }` | Attempts async recovery on failure, passes through on success |
| `.fold(onSuccess:onFailure:)` | Exhaustive match returning a single value |
| `.getOrNull()` | Returns value or nil |
| `.getOrDefault(_:)` | Returns value or provided default |
| `.getOrElse { }` | Returns value or result of transform on error |

### 4. License Headers
All source files must include the Apache 2.0 license header.
Year format: `2026` or `2026-<currentYear>`.

```swift
/*
 * Copyright 2026 Jason Jamieson
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * ...
 */
```

---

## 📂 Directory Structure
```text
AGENTS.md                    # Canonical agent instructions (see "Instruction mirrors" below)
Package.swift                # Swift Package manifest (root-level for SPM URL consumption)
MESA/                        # Swift Package targets
  ├── Sources/
  │   ├── Trapezio/          # Core MVI library
  │   ├── TrapezioNavigation/# Navigation library
  │   ├── Strata/            # Clean Arch use case layer
  │   └── TrapezioTest/      # Test utilities (FakeTrapezioNavigator, TestEventSink, etc.)
  └── Tests/
Counter/                     # Sample Xcode app (Counter.xcodeproj, iOS 17+, uses SwiftData)
docs/                        # Architecture review and long-form notes
scripts/                     # Lint, doc sync, and XCFramework packaging scripts
.claude/skills/              # Repository skills (see below)
```

### Instruction mirrors
`AGENTS.md` is the source of truth. `CLAUDE.md`, `GEMINI.md`, `.junie/guidelines.md`, and
`.github/copilot-instructions.md` are **byte-identical copies**. Edit `AGENTS.md`, then:

```bash
for m in CLAUDE.md GEMINI.md .junie/guidelines.md .github/copilot-instructions.md; do
  cp AGENTS.md "$m"
done
```

The `Agent instructions in sync` CI job fails the build when they diverge.

### Skills
Repository skills live in `.claude/skills/`. Prefer them over ad-hoc scaffolding — they encode
the conventions in this document:

| Skill | Purpose |
|:---|:---|
| `add-feature` | Scaffold a feature module (Domain / Data / Presentation) |
| `add-screen` | Add a Screen + State + Event + Store + UI + Factory |
| `add-interactor` | Scaffold a `StrataInteractor` or `StrataSubjectInteractor` with fake and test |
| `add-tests` | Add or extend coverage for changed files |
| `review` | Quick diff review |
| `prepare-pr` | Pre-merge audit |
| `security-check` | Security-focused pass |
| `fix` | Targeted fix for a build error, crash, or failing test |
| `bump-version` | Update `VERSION` and release metadata |

When library API changes, update the skills in the same change — a stale skill generates code
against the old API.

### Feature Directory Example
```text
Features/Summary/
  ├── Domain/                # Pure Swift
  │   ├── SaveLastValueUseCase.swift
  │   └── SummaryRepository.swift (Protocol)
  ├── Data/                  # Implementation
  │   └── SummaryRepositoryImpl.swift (Actor)
  ├── Presentation/          # Main Actor
  │   ├── SummaryStore.swift
  │   ├── SummaryUI.swift
  │   └── SummaryScreen.swift
  └── SummaryFactory.swift   # Composition Root
```

### Dependency Graph
```mermaid
graph LR
    subgraph Presentation
    Screen --> UI_View[View]
    UI_View --> Store
    end
    
    subgraph Domain
    UseCase --> Repo[Repository Protocol]
    end
    
    subgraph Data
    RepoImpl[Repository Impl] -.->|Implements| Repo
    RepoImpl --> SwiftData
    end
    
    Store --> UseCase
```

### Navigation (`TrapezioNavigation`)
*   **`TrapezioNavigationHost`**: SwiftUI host owning a `NavigationStack`. Accepts a root `TrapezioScreen`, either a `TrapezioRegistry` or a builder closure `(screen, navigator, interop) -> View`, and optional `deepLinkRouter: TrapezioDeepLinkRouter?` + `onUnmatchedDeepLink: (@MainActor (URL) -> Void)?` wired to `.onOpenURL`.
*   **`TrapezioRegistry` & `TrapezioScreenFactory`**: Type-safe screen-to-factory registry so apps can register feature factories (`TrapezioScreenFactory` conformers or closures) without a monolithic `switch` statement. Supports an optional `onMissingScreen` fallback and logs a fault on unregistered screen types.
*   **`TrapezioDeepLinkRouter`, `TrapezioDeepLinkMatch`, `TrapezioDeepLinkTarget`, `TrapezioDeepLinkRoute`**: Pre-compiled, zero-regex path-segment deep link router (`literal > :param / {param} > * > **`). Enforces scheme/host allowlists before matching, treats custom-scheme URL hosts (e.g., `mesa://summary/42`) as the first path segment unless listed in `allowHosts`, supports modular `TrapezioDeepLinkRoute` conformers, and produces `.stack([any TrapezioScreen], append: Bool)`, `.overlay(_:style:withNavigationStack:)`, or `.tab(_:target:)` targets. Never logs raw URLs unredacted.
*   **`TrapezioPresentationStyle` & `TrapezioSheetOptions`**: Declarative modal presentation styles (`.sheet(TrapezioSheetOptions)`, `.fullScreenCover` with macOS sheet fallback, `.dialog`).
*   **`TrapezioTab`, `TrapezioTabCoordinator`, `TrapezioTabHost`**: Tab navigation shell hosting one lazily initialized, isolated sibling `NavigationStack` + overlay host per tab inside SwiftUI `TabView` (never nesting a `NavigationStack` inside another `NavigationStack`). Supports reselect-to-root (`popToRootOnReselect`, default `true`) and cross-tab deep links (`.tab(_:target:)`). Valid multi-stack topologies in SwiftUI are `TrapezioTabHost` tabs, modal sub-flows (`present(..., withNavigationStack: true)`), and `NavigationSplitView` detail panes.
*   **`TrapezioNavigator`**: `@MainActor` protocol for navigation requests:
    *   `goTo(_ screen:)` — push a screen. Ignored when that screen is already on top of the stack (including the root screen when the path is empty), so a double tap cannot push twice.
    *   `setStack(_ screens:)` — replace the stack with a synthetic backstack (`screens.first` as root; dismisses any active overlay, preserves root entry identity when unchanged, discards results for removed entries, no-op when empty).
    *   `present(_ screen:style:withNavigationStack:)` — present a modal overlay (`.sheet()`, `.fullScreenCover`, `.dialog`). Pass `withNavigationStack: true` for an isolated multi-step modal flow.
    *   `dismiss()` — pop the current screen or dismiss the active modal overlay (inside a modal stack, pops inner screens before dismissing the overlay).
    *   `dismissToRoot()` — pop to root and dismiss any active overlay.
    *   `dismissTo(_ screen:)` — pop back to a specific screen and dismiss any active overlay.
    *   `popWithResult(key:result:)` — pop the current screen (or dismiss the active overlay) and deliver a `TrapezioNavigationResult` to the receiving backstack entry below it. For dismissed overlays that do not re-fire SwiftUI `.onAppear` (sheets, dialogs, and macOS `.fullScreenCover`), signals `TrapezioLifecycle.onNavigationResult()` immediately (defaulting to `onAppear()`); on iOS, `.fullScreenCover` dismissal re-fires `onAppear()` directly like pushed screens. Ignored at root host (no-op; result is never stranded).
    *   `consumeResult(forKey:)` / `consumeResult(forKey:as:)` — single-consumption result retrieval for the current backstack entry.
    *   `clearResults()` — removes all unconsumed results across all entries.
*   **`TrapezioNavigationResult`**: Marker protocol (`Sendable`) for typed data passed between screens on pop.
    *   **Storage scope**: Per backstack entry (`UUID`) within each `TrapezioNavigationHost`. Two visits to the same screen type have isolated result scopes, and unconsumed results are automatically discarded whenever their entry leaves the stack (via `dismiss()`, `dismissTo(_:)`, `dismissToRoot()`, or native swipe-back gestures).
    *   **Lifecycle**: `consumeResult` is single-consumption (removes the entry on read; a second call returns `nil`). `consumeResult(forKey:as:)` leaves the entry intact on type mismatch so a subsequent call with the correct type still succeeds. `dismissToRoot()` also clears root's results via `clearResults()`.
    *   **Thread safety**: `TrapezioNavigator` is `@MainActor`-isolated, so `popWithResult` (store + dismiss) and `consumeResult` are serialized on the main thread with no additional locking needed.
*   **`TrapezioInterop`**: `@MainActor` protocol for feature-to-app-shell communication (`send(_ event:)`), matching `TrapezioNavigator`'s isolation. Use `ClosureTrapezioInterop` for closure-based handling.

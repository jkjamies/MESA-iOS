# Changelog

All notable changes to MESA-iOS are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/); this project is pre-1.0, so breaking
changes ship in minor releases.

## [Unreleased]

### Added

- Tab navigation and nested flows in `TrapezioNavigation` (`TrapezioTab`, `TrapezioTabCoordinator`,
  `TrapezioTabHost`) with lazy, isolated per-tab sibling `NavigationStack`s, reselect-to-root
  (`popToRootOnReselect`), and cross-tab deep link composition (`TrapezioDeepLinkTarget.tab(_:target:)`).
- Modal overlays and multi-step modal flows in `TrapezioNavigation` (`TrapezioPresentationStyle`,
  `TrapezioSheetOptions`, `TrapezioNavigator.present(_:style:withNavigationStack:)`,
  `TrapezioDeepLinkTarget.overlay`), unified `dismiss()` / `popWithResult(key:result:)` across
  pushed screens and overlays, immediate post-sheet result delivery via
  `TrapezioLifecycle.onNavigationResult()` (defaulting to `onAppear()`), `NavigationEvent.present`
  in `TrapezioTest`, and a Quick Summary Sheet action in `Counter`.
- Declarative path-segment deep linking in `TrapezioNavigation` (`TrapezioDeepLinkRouter`,
  `TrapezioDeepLinkMatch`, `TrapezioDeepLinkTarget`, `TrapezioDeepLinkRoute`) with scheme/host
  allowlisting, deterministic specificity ordering (`literal > :param / {param} > * > **`),
  `.onOpenURL` integration on `TrapezioNavigationHost`, `TrapezioNavigator.setStack(_:)` for
  synthetic backstacks, `NavigationEvent.setStack` in `TrapezioTest`, and `mesa://` sample routes
  in `Counter`.
- Generated DocC API documentation for `Trapezio`, `TrapezioNavigation`, `Strata`, and
  `TrapezioTest` via `scripts/build-docs.sh` and `.github/workflows/docs.yml`, published to GitHub
  Pages on every push to `main`.

## [0.3.0] - 2026-11-30

### Breaking

- **Minimum deployment target is now iOS 17 / macOS 14** (was iOS 16 / macOS 13), required for the
  Observation framework.
- **`TrapezioStore` is `@Observable`, not `ObservableObject`.** Drop `@StateObject` /
  `@ObservedObject` on stores; `TrapezioContainer` owns them. `objectWillChange` no longer exists —
  use `withObservationTracking`. `TrapezioMessageManager` changed the same way. Note this does not
  change invalidation granularity: the runtime reads the whole `state` property, so any state
  change still invalidates the view.
- **`TrapezioStore.state` is fully `@MainActor`-isolated.** `nonisolated(unsafe)` is gone. Detached
  work takes a snapshot via `launch(snapshot:work:reduce:)`.
- **`StrataException` refines `LocalizedError`.** Existing conformers need no changes.
- **`TrapezioInterop` is `@MainActor`,** matching `TrapezioNavigator`.
- **`TrapezioMessage(_ error: Error)` is removed.** Supply an explicit user-facing `message: String`
  and pass any originating failure as `cause: (any Error)?` (carried for logging, never rendered).
- **`goTo` ignores a screen already on top of the stack (including at root).**
- **Navigation results are scoped per backstack entry** rather than globally per stack, and
  `popWithResult` at root is a no-op so results cannot be stranded or leak across entries.

See [Migrating to 0.3.0](Readme.md#-migrating-to-030) for the full upgrade path.

### Added

- `TrapezioRegistry` and `TrapezioScreenFactory` for type-safe screen-to-factory resolution in
  `TrapezioNavigationHost(root:registry:onInterop:)`.
- `StrataInteractor` ambient loading delay (`ambientLoadingDelay`, anchored timer,
  `StrataUserInitiatedParams`, `userInitiated:`) and overridable per-interactor `defaultTimeout`.
- Static analysis and formatting gate via `.swift-format` (Apple's Swift 6 `swift format`),
  `.swiftlint.yml` (SwiftLint), `scripts/lint.sh`, and the `Lint` CI job.
- `StrataSubjectInteractor.stop()`, `isActive`, and overridable `distinctValues`.
- `TrapezioTaskBag` — a cancellation scope owned by every store. Work started through the store's
  `launch` / `launchMain` / `collect` is cancelled when the store deallocates; completed tasks
  prune themselves.
- `TrapezioLifecycle` — optional `onFirstAppear()` / `onAppear()` / `onDisappear()` driven by
  `TrapezioRuntime`. Start observation in `onFirstAppear()`; consume navigation results in
  `onAppear()`.
- `TrapezioStore.launch(snapshot:work:reduce:)` for feeding current state into detached work.
- `AGENTS.md` as the canonical agent instructions, with `scripts/sync-agent-docs.sh` and a
  `.githooks/pre-commit` hook keeping the four mirrors honest.
- `SECURITY.md`, this changelog, `CONTRIBUTING.md`, and `.github/dependabot.yml`.
- Moved `Package.swift` to the repository root so external consumers can add the repository
  directly via Swift Package Manager, moved the sample app project to `Counter/Counter.xcodeproj`,
  and added `scripts/build-xcframeworks.sh` with CI verification to package and attach dynamic
  XCFrameworks on release.
- CI builds every library against the declared iOS minimum, uses `actions/checkout@v7`, and
  enforces lint + tests + XCFramework packaging before publishing.
- Hosted tests (`UIHostingController` in a real window) proving SwiftUI retains the container's
  store across re-renders, and that `onFirstAppear` fires once per view identity.
- End-to-end UI tests covering navigation, messages, persistence, and the detached-work round
  trip. The UI test target previously contained only Xcode's generated stub.
- Accessibility identifiers on the counter's Help, Error, message, and dismiss controls.

### Fixed

- **Data race on `TrapezioStore.state`.** A multi-field struct is not read atomically; any
  refcounted field raced the main actor's writes. The sample app triggered this on every
  concurrent tap.
- **Leaked tasks.** `strataCollect` opened detached tasks nothing ever cancelled, on streams that
  never finished. Each store instance leaked one per binding, for the lifetime of the process.
- **`StrataInteractor` races.** `inProgress` was locked but its stream continuation was not, and
  `inProgressStream` was a `lazy var` on an `@unchecked Sendable` class.
- **`inProgress` re-entrancy.** Concurrent executions on a shared interactor cleared the flag
  early; now refcounted.
- **`StrataSubjectInteractor.stream` split triggers between consumers** instead of broadcasting.
  All subscribers now receive every emission.
- **Streams never finished on deallocation,** parking consumers forever. Message, progress, and
  subject streams all finish now.
- **`StrataException.message` was lost** when a value was typed as `any Error` — Foundation's
  `localizedDescription` won the static lookup.
- **Navigation result leaks and root edge cases.** Unconsumed results belonging to a popped entry
  (including native swipe-back) are discarded automatically; `popWithResult` at root no longer
  strands results; `goTo` at root ignores pushing the root screen onto itself.
- **Sample app:** a fresh `ModelContext` per view evaluation, unbounded observer growth in the
  repository actor, `createObservable` called directly instead of `callAsFunction` + `.stream`,
  a hardcoded light-mode background, and `fatalError` on a failed SwiftData migration.
- **Documentation** claimed `strataRunCatching` re-throws `CancellationError` (it returns
  `.failure`), referenced a `StrataExecutionException.underlyingError` that does not exist, and
  omitted `StrataCancellationException`.
- **Repository skills** generated code against the pre-0.3.0 API; `security-check` listed
  `nonisolated(unsafe)` as an approved pattern.

### Security

- Raw `Error.localizedDescription` is no longer piped to UI by `TrapezioMessage`; callers must
  provide an explicit user-facing string and attach the error as `cause`.
- Release workflow passes `VERSION` and the release tag through the environment rather than
  interpolating them into shell bodies.
- Least-privilege `permissions:` and `persist-credentials: false` on all workflows.
- The sample's SwiftData store sets a `completeUnlessOpen` file-protection class.

## [0.2.0]

- Added the `TrapezioTest` library (`FakeTrapezioNavigator`, `TestEventSink`,
  `TrapezioStore.test()` / `.awaitState()`).
- Expanded navigation with typed result passing (`popWithResult`, `consumeResult`).
- Added cancellation handling to the Strata concurrency primitives.
- Added repository skills for scaffolding and review.

## [0.1.0]

- Initial release: `Trapezio`, `TrapezioNavigation`, and `Strata`.

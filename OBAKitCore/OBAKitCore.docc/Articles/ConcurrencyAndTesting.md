# Concurrency and Deterministic Testing

Swift 6 strict concurrency conventions and deterministic test patterns used across `OBAKitCore` and `OBAKitTests`.

## Isolation Defaults

- `OBAKitCore` defaults to `nonisolated` isolation. That alone doesn't move work off the main actor: `Package.swift` turns on `NonisolatedNonsendingByDefault`, so a nonisolated async function runs on its caller's actor.
- `RESTAPIService` and `ObacoAPIService` are actors, but nearly all their request methods are `nonisolated`, so those run on the caller's actor too. `URLSession` transfers the data off the main actor; a call made from the main actor decodes its response there.
- Synchronous work, such as `GTFSRealtimeFeedParser.parse` and `StopCacheRepository`'s database calls, runs wherever it's called. Call long work from an actor other than the main actor, or from a detached task as `RegionStopSyncScheduler` does.
- `OBAKit` and `OBAKitWatch` default to `@MainActor` isolation.
- Synchronize shared mutable state in `OBAKitCore` with `Synchronization.Mutex` or actors rather than `NSLock` or unchecked hatches.

## Testing Guidelines

- Author new unit tests with Swift Testing (`@Suite(.serialized)`, `@Test`, `#expect`, `#require`).
- Inherit `OBATestCase` when tests need isolated `UserDefaults` suites, temporary SQLite/file directories, or mock service builders.
- Inject `TestClock` and `MockDataLoader` instead of sleeping or making network calls.
- Verify CI slice coverage with `scripts/run_test_slice verify-coverage`.

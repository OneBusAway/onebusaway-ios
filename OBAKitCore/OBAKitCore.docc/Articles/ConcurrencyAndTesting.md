# Concurrency and Deterministic Testing

Swift 6 strict concurrency conventions and deterministic test patterns used across `OBAKitCore` and `OBAKitTests`.

## Isolation Defaults

- `OBAKitCore` defaults to `nonisolated` isolation so networking, protobuf parsing, and GRDB database work run off the main actor.
- `OBAKit` and `OBAKitWatch` default to `@MainActor` isolation.
- Synchronize shared mutable state in `OBAKitCore` with `Synchronization.Mutex` or actors rather than `NSLock` or unchecked hatches.

## Testing Guidelines

- Author new unit tests with Swift Testing (`@Suite(.serialized)`, `@Test`, `#expect`, `#require`).
- Inherit `OBATestCase` when tests need isolated `UserDefaults` suites, temporary SQLite/file directories, or mock service builders.
- Inject `TestClock` and `MockDataLoader` instead of sleeping or making network calls.
- Verify CI slice coverage with `scripts/run_test_slice`.

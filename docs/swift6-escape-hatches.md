# Swift 6 escape hatches unwound in #1198

Follow-up to the Swift 6 migration plan (`docs/swift6-migration-plan.md`) and
issue #1198. This change only takes hatches that are compiler-checked today
without new factories or Apple annotations.

## Done

- `ArrivalDeparture.route`, `.stop`, and `.trip` are `public private(set)`.
  `loadReferences` remains the only writer, which is the HasReferences
  "read-only after handoff" contract. Covered by
  `ArrivalDepartureTests` `Load references`.
- `StopArrivals.stop` is the same.
- `DecodingErrorReporter.reportHandler` is a `Mutex` instead of
  `nonisolated(unsafe)` plus `NSLock`. Existing
  `DecodingErrorReporterTests` still drive get/set/`report`.
- `UncheckedSendableBox` is gone. Main needs Xcode 27.1 (it uses iOS 27.1
  SDK API), and its Swift compiler accepts a plain `await` on
  `MKMapItemRequest.mapItem` and `MKLookAroundSceneRequest.scene` from the
  main actor, so `MapRegionManager.handleMapFeatureSelection` and
  `MapItemViewModel.fetchScene` no longer hop through a detached task.
- `SurveyService.userDataStore` and `.application`, and
  `LiveActivityTracker.registry`, lose `nonisolated(unsafe)`. It was only
  there so a `nonisolated init` could set them. Every caller (`CoreApplication`,
  the preview environment, the tests) is on the main actor, so both inits are
  now main-actor isolated like the rest of the class.

## Left alone on purpose

- `Trip.route` stays a public `var`. `TripTests` assign it because `References`
  has no public memberwise factory.
- `AnalyticsOrchestrator.userDefaults`, `Icons.iconCache`, and other
  `NSCache` / `UserDefaults` marks wait on Apple `Sendable` annotations.

## Automated CI Enforcement

`scripts/check_module_boundaries` maintains `ALLOWED_ESCAPE_HATCH_FILES` and
fails CI (`CONCURRENCY_UNAPPROVED_ESCAPE_HATCH`) if any new or unallowlisted file
introduces `@unchecked Sendable` or `nonisolated(unsafe)`. Removing an escape
hatch from an allowlisted file is always allowed.

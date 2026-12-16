# Release Smoke Tests

This document describes the release smoke testing scripts and workflows in OneBusAway iOS.

## Overview

Static compiles (`xcodebuild build`) and unit tests (`xcodebuild test`) do not verify whether an app actually launches and stays alive on a simulator device. In particular, failures such as:

- Missing or misconfigured `LD_RUNPATH_SEARCH_PATHS` causing immediate dynamic linker (`dyld`) termination (`Library not loaded`, `Reason: image not found`)
- Missing embedded frameworks or incorrect framework embedding paths
- Corrupted or missing keys in `Info.plist`
- Asset catalog or critical resource loading failures on startup
- Swift initialization runtime crashes or thread aborts during cold launch

are only caught when the app bundle is installed and launched on a simulator.

Three dedicated smoke test scripts automate this validation deterministically, backed by shared routines in `scripts/lib/smoke_common.sh`:
1. `scripts/app_smoke_test` — Smoke tests the main iOS app shell (`App.app` built for `OneBusAway` or `KiedyBus`).
2. `scripts/watch_smoke_test` — Smoke tests the watchOS app shell (`WatchApp.app`).
3. `scripts/ui_smoke_test` — Runs headless UI smoke tests (`OBAKitUITests`, defaulting to `MainFlowUITests`) with automatic simulator boot, execution timeout detection, `.xcresult` collection, and failure diagnostics.

---

## Simulator Resolution & Overrides

Simulators are resolved automatically using:
- `scripts/resolve_simulator_udid` (for iOS simulators)
- `scripts/resolve_watch_simulator_udid` (for watchOS simulators)

Both scripts pick the most appropriate simulator on the newest installed runtime and support deterministic overrides across local developer machines and CI runners:

### Named Simulator Override
Target a device by name (exact or case-insensitive substring):
```bash
scripts/resolve_simulator_udid --name "<device name>"
scripts/resolve_watch_simulator_udid --name "Apple Watch Ultra 2"
```

### Explicit UDID Override
Validate and use an explicit simulator UDID:
```bash
scripts/resolve_simulator_udid --udid "6F86FE65-A734-42C1-BF22-245618CCB265"
scripts/resolve_watch_simulator_udid --udid "$WATCH_UDID"
```

### iPad and Older-Runtime Selection
`--ipad` selects an iPad (an iPad Pro when the runtime has one) instead of an iPhone. `--os <MAJOR>` restricts the search to iOS `<MAJOR>.x` runtimes, newest minor first, and combines with `--ipad`, `--pro`, `--duo` and `--name`. `--os 18` reaches the iOS 18.0 deployment target, which the newest-runtime default never lands on. Without these flags the default selection is unchanged.
```bash
scripts/resolve_simulator_udid --ipad          # iPad on the newest runtime
scripts/resolve_simulator_udid --ipad --os 18  # iPad on the newest installed iOS 18.x runtime
```

### Environment Variables
You can also supply default overrides via environment variables:
- `SIMULATOR_OVERRIDE_UDID` / `SIMULATOR_OVERRIDE_NAME`
- `WATCH_SIMULATOR_OVERRIDE_UDID` / `WATCH_SIMULATOR_OVERRIDE_NAME`

---

## Running Smoke Tests

### iOS App Smoke Test (`scripts/app_smoke_test`)

```bash
# Basic run: builds App scheme, boots simulator, installs, launches, and verifies 8s liveness
scripts/app_smoke_test

# Specify custom DerivedData path
scripts/app_smoke_test DerivedData

# Reuse prebuilt binary (e.g. after building in an earlier step)
scripts/app_smoke_test --skip-build

# Override target simulator by name or UDID
scripts/app_smoke_test --name "<device name>"
scripts/app_smoke_test --udid "6F86FE65-A734-42C1-BF22-245618CCB265"

# iPad, and the iOS 18 deployment target; build once, then reuse it on another device
scripts/app_smoke_test --ipad
scripts/app_smoke_test --ipad --os 18 --skip-build

# Capture a screenshot if the app fails or crashes
scripts/app_smoke_test --screenshot-on-failure
scripts/app_smoke_test --screenshot-dir ./artifacts/smoke_screenshots

# Dry run preflight checks (validates simulator, paths, flags without building or launching)
scripts/app_smoke_test --dry-run
```

### watchOS App Smoke Test (`scripts/watch_smoke_test`)

```bash
# Basic run: builds WatchApp scheme, boots watch simulator, installs, launches, verifies liveness
scripts/watch_smoke_test

# Specify custom DerivedData path (used in CI)
scripts/watch_smoke_test DerivedData

# Target Apple Watch Ultra
scripts/watch_smoke_test --ultra

# Override watch simulator by name or UDID
scripts/watch_smoke_test --name "OBA Watch Smoke"
scripts/watch_smoke_test --udid "$WATCH_UDID"

# Reuse prebuilt binary
scripts/watch_smoke_test --skip-build

# Capture a screenshot if the watch app fails
scripts/watch_smoke_test --screenshot-on-failure

# Dry run preflight checks
scripts/watch_smoke_test --dry-run
```

### iOS UI Smoke Test (`scripts/ui_smoke_test`)

```bash
# Basic run: builds OBAKitUITests, boots simulator, runs MainFlowUITests, collects .xcresult
scripts/ui_smoke_test

# Specify custom DerivedData path and output .xcresult bundle
scripts/ui_smoke_test DerivedData --result-bundle DerivedData/ui_smoke.xcresult

# Reuse prebuilt test products (from an earlier build-for-testing)
scripts/ui_smoke_test --skip-build

# Run a specific UI test class, method, or the full OBAKitUITests suite
scripts/ui_smoke_test --only-testing OBAKitUITests/MainFlowUITests/test_appLaunches_withTabBar_andOnboardingIsSkipped
scripts/ui_smoke_test --all

# Override timeout (seconds) or target simulator
scripts/ui_smoke_test --timeout 300 --name "<device name>"

# Customize or disable automatic failure screenshot capture
scripts/ui_smoke_test --screenshot-dir ./artifacts/smoke_screenshots
scripts/ui_smoke_test --no-screenshot-on-failure

# Dry run preflight checks (validates flags, target filter, simulator, and paths)
scripts/ui_smoke_test --dry-run
```

---

## Failure Diagnostics

When an app crashes, times out, or fails during the smoke test verification window, the smoke test scripts output actionable diagnostics:

1. **Test Result Bundles (`.xcresult` in `ui_smoke_test`)**:
   Collects the full Xcode result bundle and prints a test summary via `xcrun xcresulttool get test-results summary` listing passed/failed counts and failing test assertions. On timeout, `ui_smoke_test` captures a screenshot of the hung simulator before terminating the runner process group and cleaning up simulator processes.

2. **Host Crash Reports (`~/Library/Logs/DiagnosticReports/`)**:
   Scans the local macOS DiagnosticReports directory for crash logs (`.ips` / `.crash`) generated during the smoke run (including `OBAKitUITests-Runner` crashes in `ui_smoke_test`). Extracts:
   - `Termination Reason` and `Termination Signal`
   - `Exception Type` and `Exception Codes`
   - `Dyld Error Message` and `Application Specific Information`
   - Crashed thread backtrace

3. **Targeted dyld & Simulator System Logs**:
   Queries `xcrun simctl spawn <UDID> log show` using compact filtering predicates:
   ```bash
   eventMessage CONTAINS "Library not loaded" OR eventMessage CONTAINS "OS_REASON_DYLD" OR eventMessage CONTAINS "dyld"
   ```
   This isolates the exact missing symbol or image before it is buried by system launch daemons.

4. **Process Logs**:
   Captures recent system log entries filtered by process name or bundle identifier.

5. **Diagnostic Screenshot Capture**:
   When `--screenshot-on-failure` or `--screenshot-dir <DIR>` (or `SMOKE_SCREENSHOT_ON_FAILURE=1` / `SMOKE_SCREENSHOT_DIR`) is enabled — which is on by default in `ui_smoke_test` unless `--no-screenshot-on-failure` or `SMOKE_SCREENSHOT_ON_FAILURE=0` is set — a full-resolution PNG of the simulator screen is captured via `xcrun simctl io <UDID> screenshot <PATH>` and saved for headless debugging.

---

## CI Integration

In GitHub Actions workflows (`.github/workflows/tests.yml`), the watch smoke test runs in the macOS `watch` job to assert that dyld loads and the application remains alive after boot:

```yaml
- name: Watch app launch smoke test
  if: success() || failure()
  timeout-minutes: 15
  run: scripts/watch_smoke_test DerivedData
```

The iOS app smoke tests run in the `smoke` (`App Smoke Tests`) job in parallel with the `test-slice` matrix once `build` finishes, against the `App.app` the `build` job already produced (`--skip-build`, laid out as `$RUNNER_TEMP/smoke/Build/Products`), on devices the test slices never use (plus the primary iPhone check), and feed into the `test` gate:

- **iPad app launch smoke test**: `scripts/app_smoke_test "$RUNNER_TEMP/smoke" --skip-build --ipad`, on the newest runtime.
- **iOS 18 runtime launch smoke test**: `--ipad --os 18`. If the image has no iOS 18 runtime, the step downloads one (`xcodebuild -downloadPlatform iOS -buildVersion $IOS_18_RUNTIME`) and creates an iPad on it if none appears. A runtime that cannot be downloaded, or no iPad device type on it, fails the step with an `::error::`; it never skips.

Failure screenshots from both are uploaded as the `smoke-test-screenshots-<attempt>` artifact.

### Suggested CI Enhancement: Diagnostic Screenshots (Optional)

When diagnosing headless CI simulator launch failures, workflows can optionally capture and preserve diagnostic screenshots as workflow artifacts:

```yaml
- name: Watch app launch smoke test
  if: success() || failure()
  timeout-minutes: 15
  run: scripts/watch_smoke_test DerivedData --screenshot-dir DerivedData/smoke_screenshots

- name: Upload smoke test diagnostics on failure
  if: failure()
  uses: actions/upload-artifact@v4
  with:
    name: smoke-test-diagnostics
    path: DerivedData/smoke_screenshots/
```

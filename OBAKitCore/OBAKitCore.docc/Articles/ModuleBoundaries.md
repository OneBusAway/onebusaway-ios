# Module Boundaries

Architectural invariants enforced across `OBAKitCore`, `OBAKit`, `OBAKitWatch`, and `OBAWidget`.

## Overview

OneBusAway iOS separates portable transit domain logic from platform UI and app extension targets so the same SwiftPM package compiles safely across iOS, watchOS, and app extensions (`APPLICATION_EXTENSION_API_ONLY=YES`).

## Core Rules

1. **Portable `OBAKitCore/` vs `OBAKitCore/iOS/`**:
   - Portable files under `OBAKitCore/` compile identically for iOS and watchOS and forbid `WidgetKit`, `ActivityKit`, `UIApplication`, and UIKit view/controller types.
   - Every file inside `OBAKitCore/iOS/` wraps its body in `#if os(iOS)` ... `#endif` and remains extension-safe.
2. **Watch and Widget Extension Isolation**:
   - `OBAKitWatch` and `OBAWidget` never instantiate `CoreApplication` or import `OBAKit`.
   - Extensions read persisted App Group defaults (`ResolvedRegionStore`, `WatchBookmarkStore`) and use standalone `RESTAPIService` loaders.
3. **32-bit Apple Watch Safety (`arm64_32`)**:
   - Never decode Unix epoch timestamps as `Int` in `OBAKitCore/`; use `Int64` or `Date`.

Run `scripts/check_module_boundaries` and `scripts/check_module_boundaries --test` locally to verify compliance before opening a pull request.

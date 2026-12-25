# Navigation and Floating Sheets

How `OBAKit` coordinates map-panel floating sheets, classic tabs, and stop-page observation.

## Overview

`OBAKit` supports both the SwiftUI map-panel interface (`MapPanelRootController`) and the classic `UITabBarController` shell (`ClassicApplicationRootController`).

## Key Components

- ``ViewRouter``: Coordinates push and modal transitions in classic UIKit navigation flows.
- `SheetCoordinator<AppSheetRoute>`: Manages stacked floating sheet routes in the modern map-panel experience.
- `AppSheetViewFactory`: Central dependency-injection factory mapping `AppSheetRoute` values to sheet views.

## Observation Invariant

Keep one view observing `StopViewModel` on each stop surface; its child views receive plain values or scoped bindings to avoid duplicate observation invalidations.

- Pushed page: `StopPageView` observes the model, which `StopPageViewController` owns and passes in.
- Map-panel sheet: `StopDetailsSheetView` observes the model and holds it in `@State`.

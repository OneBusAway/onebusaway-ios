# Navigation and Floating Sheets

How `OBAKit` coordinates map-panel floating sheets, classic tabs, and stop-page observation.

## Overview

`OBAKit` supports both the SwiftUI map-panel interface (`MapPanelRootController`) and the classic `UITabBarController` shell (`ClassicApplicationRootController`).

## Key Components

- ``ViewRouter``: Coordinates push and modal transitions in classic UIKit navigation flows.
- `SheetCoordinator<AppSheetRoute>`: Manages stacked floating sheet routes in the modern map-panel experience.
- `AppSheetViewFactory`: Central dependency-injection factory mapping `AppSheetRoute` values to sheet views.

## Observation Invariant

Keep `StopPageView` as the single owner observing `StopViewModel`; child views receive plain references or scoped bindings to avoid duplicate observation invalidations.

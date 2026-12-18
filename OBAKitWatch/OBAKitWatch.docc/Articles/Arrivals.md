# Watch Arrivals Architecture

Real-time arrival boards, scheduled fallback departures, and scene-phase lifecycle management on Apple Watch.

## Overview

The arrivals flow presents upcoming departures for a selected stop and refreshes automatically while the watch screen is active.

### Polling and Lifecycle

- `StopArrivalsScreen` bridges `StopArrivalsModel` from `OBAKitCore` into SwiftUI using `WatchAppHost`'s current `RESTAPIService`.
- Polling pauses when SwiftUI `scenePhase` leaves `.active` (such as wrist-down `.inactive` or `.background`) and resumes with an immediate fetch upon reactivation.
- Manual Retry actions trigger an immediate poll without tearing down active streams.

### Offline Resilience and Bookmarks

- ``OBAKitCore/WatchBookmarksModel`` pairs synced watch bookmarks from `WatchBookmarkStore` with live arrival batches, falling back to saved departures and scheduled timetables persisted on the watch when the server is unreachable.
- ``WatchBookmarksView`` groups bookmark rows into user-defined ``OBAKitCore/WatchBookmarkSection`` values using ``OBAKitCore/WatchBookmarkArrival`` models.

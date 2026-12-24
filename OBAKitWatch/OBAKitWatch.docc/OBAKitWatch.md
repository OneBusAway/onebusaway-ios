# ``OBAKitWatch``

SwiftUI screens and watch host orchestration for the companion and standalone Apple Watch experience.

## Overview

`OBAKitWatch` renders the Apple Watch user interface—bookmarks, nearby routes, stop arrivals, trip stops, and route-direction details—on top of ``OBAKitCore``'s portable data models, formatters, and polling services.

Logic, networking, caching, and unit-tested state machines remain in `OBAKitCore`, allowing `OBAKitTests` to exercise watch behavior on iOS Simulator without watchOS host overhead while `OBAKitWatch` compiles under `APPLICATION_EXTENSION_API_ONLY=YES` with `@MainActor` default isolation. Watch screens dim and pause live polling in Always-On (`isLuminanceReduced`) mode.

## Topics

### Architecture

- <doc:Arrivals>
- <doc:Trip>
- <doc:Nearby>
- <doc:Search>
- <doc:Connectivity>

### Host and Navigation

- ``WatchAppHost``
- ``WatchRootView``

### Bookmarks

- ``WatchBookmarksView``
- ``WatchBookmarksModel``
- ``WatchBookmarkSection``
- ``WatchBookmarkArrival``

### Route Details

- ``RouteDirectionModel``

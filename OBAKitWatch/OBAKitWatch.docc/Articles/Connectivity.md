# Watch Connectivity and Sync

Companion synchronization, standalone API access, and extension-safe persistence.

## Overview

``WatchAppHost`` owns the watch target's long-lived services so WatchConnectivity updates, region selection, and bookmark caching survive SwiftUI view re-evaluations.

### Core Components

- **Session State**: ``WatchAppHost`` publishes `sessionConnectionState` and `isCompanionReachable` while receiving bookmark and region payloads synced from the companion iOS app via `WatchBookmarkStore`.
- **Standalone Operation**: When the iPhone is out of reach or location fixes land outside known bounds, ``WatchAppHost`` uses bundled `regions.json` metadata and `StandaloneAPIServiceProvider` to fetch live departures directly over watch networking.
- **Root Coordination**: ``WatchRootView`` injects ``WatchAppHost`` into the SwiftUI environment and coordinates bookmark, nearby, and arrival navigation stacks.

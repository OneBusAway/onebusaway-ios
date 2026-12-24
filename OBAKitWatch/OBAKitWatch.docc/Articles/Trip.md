# Watch Trip Architecture

A trip's stops in order on Apple Watch, with the vehicle and the rider's stop marked, and how far away, how full and how recently seen the vehicle is.

## Overview

Tapping a departure on the stop screen or the route screen pushes the trip screen for that departure.

### Polling and Lifecycle

- `WatchTripScreen` owns a `WatchTripModel` from `OBAKitCore`, which fetches trip details from `WatchAppHost`'s current `RESTAPIService` on the stop screen's cadence.
- Polling runs only while the screen or its map is on top and the scene is active, and stops for good once the trip has ended or the watch is outside the trip's region, including a departure left on screen from the previous region. After a failed refresh the stops stay on screen, marked out of date.

### Stops

- `WatchTripStops` builds the list with the phone's `TripStopListModel`. It places the vehicle only from a real-time status for this trip, the rule `VehicleFix` applies.
- With the phone's thresholds, a run of two or more passed stops folds into one row, split around the rider's stop once the vehicle is past it, and more than three stops between the vehicle and the rider's stop fold into one row.

### Vehicle Status

- The header shows what the phone's trip card does: "1.2 mi away · 3 stops", how full the vehicle is, and "Vehicle 1402 · position updated 12s ago". `TripETADistance`, `OccupancyBadge` and `TripProvenanceLine` in `OBAKitCore` hold the wording for both.
- `WatchVehicleStatus` works the numbers out from the same trip details as the stops, with no request of its own. It exists only for a vehicle that is live on this trip, so a scheduled, canceled or ended trip, or one whose vehicle is still finishing an earlier trip of its block, shows the status line alone.
- Each line appears only when it has something to say. Past the rider's stop, "Already past your stop" stands in for the distance.
- `WatchVehicleLine` counts the position's age up every second, by the server's clock. With the wrist down the screen can redraw as rarely as once a minute, so the age shows only once it is a minute or more. VoiceOver gets the time of day instead of an age.
- On 40 and 41 mm watches, and at accessibility text sizes on any watch, the vehicle line moves from the header to the end of the list, above the update time. In the header it would leave no room for a stop on the first screen.

### Map

- The map button pushes `WatchTripMapView` over the trip screen. It reads the same `WatchTripModel`, so it adds no polling of its own, and the trip screen keeps the cadence running while the map is on top.
- `WatchTripMap` in `OBAKitCore` decides what it draws, from the same `WatchTripStops` as the list: the vehicle at its `VehicleFix`, the rider's stop, and the trip's shape split at the vehicle with the phone's `TripShapeSplit`, gray behind and in the route's color ahead.
- The camera frames once, with the phone's `TripCameraFraming` and the rider's stop in place of the rider; polls then move the vehicle, never the camera.
- A caption (past your stop, ended, scheduled, or the vehicle's last report) is a bottom safe area inset, not an overlay, so the camera frames above it even at the largest text sizes.
- A fix older than the phone's estimation horizon is faded and captioned with its time, measured against the server's clock.
- The shape is fetched once per trip screen, the first time the map opens, from the trip's region. Without one the map draws no line.
- The map never shows the rider's own location: that would need continuous location updates.

### Opening a Stop

- Tapping a stop pushes its departures, with the `Stop` destination every tab's stack already has. `WatchTripStops.stopOpened(by:)` in `OBAKitCore` says which rows open one.
- The stop the trip was opened from opens nothing, at any of its rows: its departures are one Back away, and opening them again would let the same stop and trip screens pile up on each other. A stop missing from the response's references has nothing to open either.

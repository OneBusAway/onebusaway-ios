# Watch Trip Architecture

A trip's stops in order on Apple Watch, with the vehicle and the rider's stop marked.

## Overview

Tapping a departure on the stop screen or the route screen pushes the trip screen for that departure.

### Polling and Lifecycle

- `WatchTripScreen` owns a `WatchTripModel` from `OBAKitCore`, which fetches trip details from `WatchAppHost`'s current `RESTAPIService` on the stop screen's cadence.
- Polling runs only while the screen is on top and the scene is active, and stops for good once the trip has ended or the watch is outside the trip's region, including a departure left on screen from the previous region. After a failed refresh the stops stay on screen, marked out of date.

### Stops

- `WatchTripStops` builds the list with the phone's `TripStopListModel`. It places the vehicle only from a real-time status for this trip, the rule `VehicleFix` applies.
- With the phone's thresholds, a run of two or more passed stops folds into one row, split around the rider's stop once the vehicle is past it, and more than three stops between the vehicle and the rider's stop fold into one row.

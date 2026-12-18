# Watch Trip Architecture

A trip's stops in order on Apple Watch, with the vehicle and the rider's stop marked.

## Overview

Tapping a departure on the stop screen or the route screen pushes the trip screen for that departure.

### Polling and Lifecycle

- `WatchTripScreen` owns a `WatchTripModel` from `OBAKitCore`, which fetches trip details from `WatchAppHost`'s current `RESTAPIService` on the stop screen's cadence.
- Polling runs only while the screen is on top and the scene is active, and stops for good once the trip has ended or the region changes. After a failed refresh the stops stay on screen, marked out of date.

### Stops

- `WatchTripStops` builds the list with the phone's `TripStopListModel`. It places the vehicle only from a real-time status for this trip, the rule `VehicleFix` applies.
- Passed stops, and the stops between the vehicle and the rider's stop, fold into one row each.

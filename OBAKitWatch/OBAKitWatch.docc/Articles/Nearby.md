# Nearby Routes and Directions

Location-driven transit discovery grouped by route and headsign.

## Overview

The Nearby flow minimizes wrist scrolling by grouping nearby stops into route-direction cards before drilling into individual stop departures.

### Discovery Pipeline

1. **Location & Region Resolution**: ``WatchAppHost`` monitors Core Location authorization and location fixes, updating `RegionsService` and exposing `currentRegion` to watch screens.
2. **Grouped Directions**: `NearbyRoutesModel` in `OBAKitCore` aggregates nearby departures into distinct route-and-headsign directions, adjusting polling cadence for Low Power Mode and offline states.
3. **Direction Detail**: Selecting a direction pushes a detail screen backed by `RouteDirectionModel` in `OBAKitCore`, which displays upcoming departures for the closest stop followed by nearby alternatives along the same route direction and supports switching to the opposite direction.

### Walk Time

The detail screen states the walk to each stop beside its distance ("0.2 miles · 4 min walk") and fades the departures that leave before the rider could get there, so the first one that can be caught stands out. If none of the three it lists can be caught, the last row shows the first one that can.

- The rule is the phone stop page's: `WalkTimeInfo` in `OBAKitCore` holds it for both. The distance is a straight line, the minutes round up, and there is no walk time within 40 meters of the stop.
- The speed is always the default one. The walking speed set on the phone isn't synced to the watch.
- The walk is first measured from the fix the Nearby list was built around. While the screen polls, it asks for a new one whenever that is older than `NearbyPollingCadencePolicy` lets the list's own fix get: a minute, or three in Low Power Mode. Each is a one-time request, and the departures don't wait for it.
- A fix that is two minutes old, or less accurate than the 100 meters Nearby asks for, gives no walk time. The screen then goes back to the distance alone and fades nothing. In Low Power Mode that happens between fixes.
- The stops keep the order they had when the screen opened, even if a new fix makes another one the nearest, so that no row moves from under the rider's finger.
- A faded row is gray as well, whatever its status color, and VoiceOver says that it is likely missed. With Increase Contrast on or the wrist down it is only gray.

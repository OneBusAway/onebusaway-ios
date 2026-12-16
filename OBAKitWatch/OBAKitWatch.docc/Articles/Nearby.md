# Nearby Routes and Directions

Location-driven transit discovery grouped by route and headsign.

## Overview

The Nearby flow minimizes wrist scrolling by grouping nearby stops into route-direction cards before drilling into individual stop departures.

### Discovery Pipeline

1. **Location & Region Resolution**: ``WatchAppHost`` monitors Core Location authorization and location fixes, updating `RegionsService` and exposing `currentRegion` to watch screens.
2. **Grouped Directions**: `NearbyRoutesModel` in `OBAKitCore` aggregates nearby departures into distinct route-and-headsign directions, adjusting polling cadence for Low Power Mode and offline states.
3. **Direction Detail**: Selecting a direction pushes a detail screen backed by ``RouteDirectionModel``, which displays upcoming departures for the closest stop followed by nearby alternatives along the same route direction and supports switching to the opposite direction.

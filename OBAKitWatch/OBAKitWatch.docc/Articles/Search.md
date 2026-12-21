# Search and Recents

Finding a stop or route by number or name, and opening one again.

## Overview

The Search tab looks up stops by code and routes by name in the current region, with `WatchSearchService` in `OBAKitCore`. Before a query is entered it shows two lists, both kept per region on the watch and never sent anywhere.

### Recent Stops

- `WatchRecentStopsStore` in `OBAKitCore` keeps the five stops most recently opened in each region, newest first. ``WatchAppHost`` owns it.
- The stop screen records its stop the first time it gets an answer from the server, arrivals or none, however it was opened. A stop that is still loading, offline, or failed isn't recorded, and neither is one whose screen was opened in a region that is no longer current.
- A stop bookmarked as a stop in its region isn't recorded and isn't listed, because Bookmarks already has it. Trip bookmarks don't count.
- The section shows the current region's stops, so a region change swaps the list at once. Swiping a row deletes it; Clear Recent Stops empties the region's list.

### Recent Searches

- The last eight queries run in each region, newest first. Tapping one runs it again.

//
//  StopAnnotationSync.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import MapKit
import OBAKitCore

/// The add/remove set `displayUniqueStopAnnotations` should apply. Extracted so
/// a pan that returns the same stop IDs cannot re-add pins (MapKit then
/// recycles views and the icons flash to the default image).
///
/// See: https://github.com/OneBusAway/onebusaway-ios/issues/563
enum StopAnnotationSync {

    struct BookmarkRef: Equatable {
        var id: UUID
        var stopID: StopID
    }

    struct Changes: Equatable {
        var stopIDsToRemove: Set<StopID>
        var bookmarkIDsToRemove: Set<UUID>
        var stopIDsToAdd: Set<StopID>
        var bookmarkIDsToAdd: Set<UUID>
    }

    /// Computes annotation diffs after culling `incomingStops` through a
    /// `SpatialStopIndex` viewport query and priority cap
    /// (`bookmarked > high-frequency > nearest center`).
    static func changes(
        existingStopIDs: Set<StopID>,
        existingBookmarks: [BookmarkRef],
        incomingStops: [Stop],
        viewport: MKCoordinateRegion?,
        spanFactor: Double = 1.5,
        maxStopCount: Int? = nil,
        spatialIndex: SpatialStopIndex? = nil,
        bookmarksByStopID: [StopID: UUID],
        selectedStopIDs: Set<StopID>,
        isStopsLayerEnabled: Bool,
        preserveStopsOutsideIncoming: Bool = false
    ) -> Changes {
        Logger.Signpost.measure("StopAnnotationSyncDiff") {
            let incomingStopIDs: Set<StopID>
            if preserveStopsOutsideIncoming || !isStopsLayerEnabled {
                incomingStopIDs = []
            } else if let viewport {
                let index = spatialIndex ?? SpatialStopIndex(stops: incomingStops)
                let bookmarkedStopIDs = Set(bookmarksByStopID.keys)
                let culled: [Stop]
                if let maxStopCount {
                    let selectedUnbookmarkedCount = selectedStopIDs.subtracting(bookmarkedStopIDs).count
                    let queryLimit = max(0, maxStopCount - selectedUnbookmarkedCount)
                    culled = index.prioritizedStops(
                        in: viewport,
                        spanFactor: spanFactor,
                        bookmarkedStopIDs: bookmarkedStopIDs,
                        limit: queryLimit
                    )
                } else {
                    culled = index.stops(in: viewport, spanFactor: spanFactor)
                }
                incomingStopIDs = Set(culled.map(\.id))
            } else if let maxStopCount, incomingStops.count > maxStopCount {
                let center = incomingStops.first?.coordinate ?? CLLocationCoordinate2D(latitude: 0, longitude: 0)
                let bookmarkedStopIDs = Set(bookmarksByStopID.keys)
                let selectedUnbookmarkedCount = selectedStopIDs.subtracting(bookmarkedStopIDs).count
                let queryLimit = max(0, maxStopCount - selectedUnbookmarkedCount)
                let culled = SpatialStopIndex.prioritize(
                    incomingStops,
                    center: center,
                    bookmarkedStopIDs: bookmarkedStopIDs,
                    limit: queryLimit
                )
                incomingStopIDs = Set(culled.map(\.id))
            } else {
                incomingStopIDs = Set(incomingStops.map(\.id))
            }

            return changes(
                existingStopIDs: existingStopIDs,
                existingBookmarks: existingBookmarks,
                incomingStopIDs: incomingStopIDs,
                bookmarksByStopID: bookmarksByStopID,
                selectedStopIDs: selectedStopIDs,
                isStopsLayerEnabled: isStopsLayerEnabled,
                preserveStopsOutsideIncoming: preserveStopsOutsideIncoming
            )
        }
    }

    static func changes(
        existingStopIDs: Set<StopID>,
        existingBookmarks: [BookmarkRef],
        incomingStopIDs: Set<StopID>,
        bookmarksByStopID: [StopID: UUID],
        selectedStopIDs: Set<StopID>,
        isStopsLayerEnabled: Bool,
        /// Route search puts `Stop` pins on the map that are not in `stops`.
        /// Viewport removal would delete them and add the stale pre-search set
        /// back. Bookmark identity changes still apply.
        preserveStopsOutsideIncoming: Bool = false
    ) -> Changes {
        Logger.Signpost.measure("StopAnnotationSyncDiff") {
            let wantedBookmarkIDs = Set(bookmarksByStopID.values)
            let existingBookmarkIDs = Set(existingBookmarks.map(\.id))

            // Identity diff only — deleted bookmark, or a different bookmark now
            // representing this stop. Do not exempt selection here: `MapRegionManager`
            // deselects a bookmark that leaves before it removes it.
            let bookmarkIDsToRemove = existingBookmarkIDs.subtracting(wantedBookmarkIDs)
            let bookmarkIDsToAdd = wantedBookmarkIDs.subtracting(existingBookmarkIDs)

            let bookmarkedStopIDs = Set(bookmarksByStopID.keys)
            var wantedStopIDs: Set<StopID> = []
            if preserveStopsOutsideIncoming {
                // Keep pins that didn't come from the region fetch. Only drop a
                // stop when a bookmark now shadows it.
                wantedStopIDs = existingStopIDs.subtracting(bookmarkedStopIDs)
            } else if isStopsLayerEnabled {
                wantedStopIDs = incomingStopIDs.subtracting(bookmarkedStopIDs)
            }
            wantedStopIDs.formUnion(selectedStopIDs.subtracting(bookmarkedStopIDs))

            return Changes(
                stopIDsToRemove: existingStopIDs.subtracting(wantedStopIDs),
                bookmarkIDsToRemove: bookmarkIDsToRemove,
                stopIDsToAdd: wantedStopIDs.subtracting(existingStopIDs),
                bookmarkIDsToAdd: bookmarkIDsToAdd
            )
        }
    }
}

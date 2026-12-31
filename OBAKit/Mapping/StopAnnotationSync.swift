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

        var isEmpty: Bool {
            stopIDsToRemove.isEmpty
                && bookmarkIDsToRemove.isEmpty
                && stopIDsToAdd.isEmpty
                && bookmarkIDsToAdd.isEmpty
        }
    }

    /// Computes annotation diffs after culling `incomingStops` through a
    /// `SpatialStopIndex` viewport query and visibility-first priority cap
    /// (`in-viewport > band-only`, then `high-frequency > nearest center`).
    ///
    /// Bookmarked stops render as `Bookmark` annotations and selected
    /// unbookmarked stops are always preserved; both are excluded from the
    /// candidate pool before capping so bookmarks never consume stop slots
    /// and selected stops are counted exactly once against `maxStopCount`.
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
            } else {
                let bookmarkedStopIDs = Set(bookmarksByStopID.keys)
                let selectedUnbookmarkedIDs = selectedStopIDs.subtracting(bookmarkedStopIDs)

                let rawCandidates: [Stop]
                if let viewport {
                    let index = spatialIndex ?? SpatialStopIndex(stops: incomingStops)
                    rawCandidates = index.stops(in: viewport, spanFactor: spanFactor)
                } else {
                    rawCandidates = incomingStops
                }

                if let maxStopCount {
                    var excluded = bookmarkedStopIDs
                    excluded.formUnion(selectedUnbookmarkedIDs)
                    let eligibleCandidates = rawCandidates.filter { excluded.insert($0.id).inserted }
                    let availableSlots = max(0, maxStopCount - selectedUnbookmarkedIDs.count)

                    if eligibleCandidates.count > availableSlots {
                        let center = viewport?.center
                            ?? eligibleCandidates.first?.coordinate
                            ?? incomingStops.first?.coordinate
                            ?? CLLocationCoordinate2D(latitude: 0, longitude: 0)
                        let visibleViewport = (viewport != nil && spanFactor > 1.0) ? viewport : nil
                        let culled = SpatialStopIndex.prioritize(
                            eligibleCandidates,
                            center: center,
                            visibleViewport: visibleViewport,
                            bookmarkedStopIDs: [],
                            limit: availableSlots
                        )
                        incomingStopIDs = Set(culled.map(\.id))
                    } else {
                        incomingStopIDs = Set(eligibleCandidates.map(\.id))
                    }
                } else {
                    incomingStopIDs = Set(rawCandidates.map(\.id))
                }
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

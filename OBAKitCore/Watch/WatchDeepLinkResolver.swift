//
//  WatchDeepLinkResolver.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// Resolved destination for an incoming watch stop deep link or universal link.
public struct WatchStopRouteTarget: Equatable, Sendable {
    public let stop: Stop
    public let regionID: Int?
    public let matchedBookmarkID: UUID?

    public init(stop: Stop, regionID: Int?, matchedBookmarkID: UUID? = nil) {
        self.stop = stop
        self.regionID = regionID
        self.matchedBookmarkID = matchedBookmarkID
    }
}

/// Resolves incoming URL-scheme and universal-link stop destinations for the watch app,
/// queuing cold-launch links until a region or synced bookmark is available and falling back
/// cleanly when a stop or region identifier is invalid.
@MainActor
public final class WatchDeepLinkResolver {
    public private(set) var pendingStopData: StopURLData?
    private var resolutionGeneration: UInt64 = 0

    public init() {}

    /// Parses `url` with `router` and queues the decoded stop destination if valid.
    @discardableResult
    public func enqueue(url: URL, router: URLSchemeRouter) -> Bool {
        guard let stopData = router.decodeIncomingStopURL(from: url) else {
            return false
        }
        enqueue(stopData)
        return true
    }

    /// Queues a decoded stop destination, superseding any earlier pending link.
    public func enqueue(_ stopData: StopURLData) {
        resolutionGeneration &+= 1
        pendingStopData = stopData
    }

    public func clearPending() {
        resolutionGeneration &+= 1
        pendingStopData = nil
    }

    /// Attempts to resolve the currently queued stop destination.
    ///
    /// Region switching is deferred until a matching bookmark's region is verified
    /// or the remote `getStop` fetch succeeds, so failed/404 links never mutate the
    /// active watch region.
    public func resolvePending(
        regionsService: RegionsService,
        bookmarkStore: WatchBookmarkStore,
        currentRegion: Region?,
        activateRegion: @MainActor (Region) -> Void,
        apiServiceForRegion: @MainActor (Region) -> RESTAPIService?
    ) async -> WatchStopRouteTarget? {
        guard !Task.isCancelled, let stopData = pendingStopData else {
            return nil
        }

        let generation = resolutionGeneration

        // 1. Determine the candidate region without mutating active state yet.
        let candidateRegion: Region?
        if let requestedRegionID = stopData.regionID {
            if let matchedRegion = regionsService.find(id: requestedRegionID) {
                candidateRegion = matchedRegion
            } else if currentRegion?.regionIdentifier == requestedRegionID {
                candidateRegion = currentRegion
            } else {
                // Unknown region ID that does not match active state: drop and fall back.
                pendingStopData = nil
                return nil
            }
        } else {
            candidateRegion = currentRegion
        }

        // 2. Prefer a matching synced bookmark, ensuring its host region can be activated.
        if let bookmark = matchingBookmark(for: stopData, in: bookmarkStore.bookmarks, currentRegion: candidateRegion) {
            let bookmarkRegionID = Int(bookmark.regionIdentifier)
            let resolvedBookmarkRegion = regionsService.find(id: bookmarkRegionID)
                ?? (currentRegion?.regionIdentifier == bookmarkRegionID ? currentRegion : nil)

            // Never present a bookmark against an unrelated region's API service.
            guard let resolvedBookmarkRegion else {
                if stopData.regionID != nil {
                    pendingStopData = nil
                }
                return nil
            }

            guard generation == resolutionGeneration, !Task.isCancelled else {
                return nil
            }

            if currentRegion?.regionIdentifier != resolvedBookmarkRegion.regionIdentifier {
                activateRegion(resolvedBookmarkRegion)
            }
            pendingStopData = nil
            return WatchStopRouteTarget(
                stop: bookmark.stop,
                regionID: bookmarkRegionID,
                matchedBookmarkID: bookmark.id
            )
        }

        // 3. No bookmark match: wait for a region on cold launch if regionID was omitted.
        guard let resolvedRegion = candidateRegion,
              let apiService = apiServiceForRegion(resolvedRegion) else {
            return nil
        }

        // 4. Fetch full Stop metadata before committing any region switch.
        do {
            let stop = try await apiService.getStop(id: stopData.stopID).entry
            guard generation == resolutionGeneration, !Task.isCancelled else {
                return nil
            }
            if currentRegion?.regionIdentifier != resolvedRegion.regionIdentifier {
                activateRegion(resolvedRegion)
            }
            pendingStopData = nil
            return WatchStopRouteTarget(
                stop: stop,
                regionID: resolvedRegion.regionIdentifier,
                matchedBookmarkID: nil
            )
        } catch {
            if generation == resolutionGeneration, !error.isCancellation {
                Logger.error("WatchDeepLinkResolver: Failed to load stop \(stopData.stopID): \(error.localizedDescription)")
                pendingStopData = nil
            }
            return nil
        }
    }

    private func matchingBookmark(
        for stopData: StopURLData,
        in bookmarks: [WatchBookmark],
        currentRegion: Region?
    ) -> WatchBookmark? {
        if let bookmarkID = stopData.bookmarkID,
           let bookmark = bookmarks.first(where: {
               $0.id == bookmarkID && $0.stopID == stopData.stopID
                   && (stopData.regionID == nil || Int($0.regionIdentifier) == stopData.regionID)
           }) {
            return bookmark
        }

        if let regionID = stopData.regionID {
            return bookmarks.first {
                $0.stopID == stopData.stopID && Int($0.regionIdentifier) == regionID
            }
        }
        if let currentRegion,
           let regionalMatch = bookmarks.first(where: {
               $0.stopID == stopData.stopID && Int($0.regionIdentifier) == currentRegion.regionIdentifier
           }) {
            return regionalMatch
        }
        return bookmarks.first { $0.stopID == stopData.stopID }
    }
}

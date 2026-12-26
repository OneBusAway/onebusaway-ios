//
//  LiveActivityShortcutDrain.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import ActivityKit
import Foundation
import OBAKitCore
import UIKit

/// Starts a Live Activity queued by the Track Bookmark Shortcut (#1222).
///
/// Runs from `Application` with `topViewController` for alerts — the same
/// shape as `drainPendingUIPresentations`. The Bookmarks tab cannot be the
/// only drain: `rootNavigateTo(.bookmarks)` does not pop a pushed stop page,
/// so that tab's lifecycle callbacks never fire.
enum LiveActivityShortcutDrain {

    /// Drops a request that cannot start, or fetches arrivals and starts the
    /// activity. Does not switch tabs.
    @MainActor
    static func consume(application: Application, presentingFrom presenter: UIViewController?) {
        guard let id = LiveActivityShortcutRequest.peek(userDefaults: application.userDefaults) else { return }
        guard let bookmark = application.userDataStore.findBookmark(id: id) else {
            LiveActivityShortcutRequest.clear(application.userDefaults)
            return
        }

        let currentRegionID = application.currentRegion?.regionIdentifier
        if bookmark.regionIdentifier != currentRegionID {
            Logger.warn("Track Bookmark Shortcut: bookmark \(id) is region \(String(describing: bookmark.regionIdentifier)); current region is \(String(describing: currentRegionID)). Dropping the queued request.")
            LiveActivityShortcutRequest.clear(application.userDefaults)
            return
        }

        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            Logger.warn("Track Bookmark Shortcut: Live Activities are disabled. Dropping the queued request \(id). Enable Live Activities for this app in iOS Settings to use Track Bookmark.")
            LiveActivityShortcutRequest.clear(application.userDefaults)
            return
        }

        Task { @MainActor in
            await start(bookmark: bookmark, id: id, application: application, presentingFrom: presenter)
        }
    }

    @MainActor
    static func start(
        bookmark: Bookmark,
        id: UUID,
        application: Application,
        presentingFrom presenter: UIViewController?,
        loadArrivals: @MainActor (Bookmark, Application) async -> [ArrivalDeparture] = loadBookmarkArrivals
    ) async {
        let apiService = application.apiService
        let arrivals = await loadArrivals(bookmark, application)

        // Another drain entry may have already claimed or cleared this id
        // while we awaited arrivals.
        guard LiveActivityShortcutRequest.peek(userDefaults: application.userDefaults) == id else { return }
        guard bookmark.regionIdentifier == application.currentRegion?.regionIdentifier else {
            // Match consume's handling of a queued shortcut for a region the rider left.
            LiveActivityShortcutRequest.clear(application.userDefaults)
            return
        }
        // An edited custom region keeps its ID but creates a new service. Let
        // a later drain retry with that service instead of starting from stale data.
        guard application.apiService === apiService else { return }

        let result = BookmarkActions(application: application)
            .startLiveActivity(for: bookmark, arrivalDepartures: arrivals, donateIntent: false)

        // Clear only after a successful start/promote. Empty arrivals, a nil
        // apiService, or ActivityKit failure must leave the request so another
        // drain entry (or the 90s window) can retry — clearing first ate the
        // Shortcut on cold launch when `topViewController` was still nil (#1222).
        switch result {
        case .started, .promotedExisting:
            LiveActivityShortcutRequest.clear(application.userDefaults)
        case .failed:
            // Retry only while nobody has been told. Once the alert is up, the
            // rider knows; leaving the request queued re-showed the same alert from
            // every later drain entry (became-active, store change, foreground)
            // for the rest of the 90s window.
            guard let presenter else { return }
            LiveActivityShortcutRequest.clear(application.userDefaults)
            presenter.showLiveActivityErrorAlert()
        }
    }

    @MainActor
    private static func loadBookmarkArrivals(_ bookmark: Bookmark, _ application: Application) async -> [ArrivalDeparture] {
        let loader = BookmarkDataLoader(
            application: application,
            delegate: DrainLoaderDelegate.shared,
            bookmarkProvider: { [bookmark] in [bookmark] },
            autoRefreshes: false
        )
        await loader.loadDataAndWait()
        guard let key = TripBookmarkKey(bookmark: bookmark) else { return [] }
        return loader.dataForKey(key)
    }
}

/// `BookmarkDataLoader` requires a delegate; this drain waits on
/// `loadDataAndWait()` instead of delegate callbacks.
private final class DrainLoaderDelegate: NSObject, BookmarkDataDelegate {
    static let shared = DrainLoaderDelegate()
    func dataLoaderDidUpdate(_ dataLoader: BookmarkDataLoader) {}
}

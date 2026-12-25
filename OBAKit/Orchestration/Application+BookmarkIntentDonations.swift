//
//  Application+BookmarkIntentDonations.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import ActivityKit
import Foundation
import OBAKitCore

extension Application {
    func makeBookmarkIntentDonations() -> BookmarkIntentDonations {
        BookmarkIntentDonations(
            store: userDataStore,
            userDefaults: userDefaults,
            regionID: { [weak self] in self?.currentRegion?.regionIdentifier },
            donor: { [weak self] in self?.intentDonor },
            regionsService: regionsService
        )
    }

    func observeBookmarkControlRequests() {
        // The Bookmark control's tap runs `OpenBookmarkControlIntent` in the
        // app, which hands its stop over here the same way as Open Stop.
        notificationCenter.addObserver(
            forName: .bookmarkControlOpenRequested,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            guard let stopID = notification.userInfo?[BookmarkControlOpenRequest.stopIDUserInfoKey] as? StopID,
                  let regionID = notification.userInfo?[BookmarkControlOpenRequest.regionIDUserInfoKey] as? Int else {
                Logger.warn("Bookmark control request has no stop; nothing to open.")
                return
            }
            let bookmarkID = (notification.userInfo?[BookmarkControlOpenRequest.bookmarkIDUserInfoKey] as? String)
                .flatMap(UUID.init(uuidString:))
            MainActor.assumeIsolated {
                self.queueOrOpenStop(AppLinksRouter.StopDestination(stopID: stopID, regionID: regionID, bookmarkID: bookmarkID))
            }
        }
    }

    func startBookmarkIntentDonations() {
        _ = bookmarkIntentDonations
        let activeIDs = Set(Activity<TripAttributes>.activities.filter {
            LiveActivityRegistry.isLive($0.activityState)
        }.map(\.id))
        LiveActivityBookmarkStore.retain(activityIDs: activeIDs, userDefaults: userDefaults)
    }

    func queueOrOpenStopLink(_ stopData: StopURLData) {
        let bookmarkID: UUID?
        if stopData.bookmarkID != nil || stopData.activityID != nil {
            bookmarkID = bookmarkIntentDonations.bookmarkID(for: stopData)
        } else {
            bookmarkID = nil
        }
        queueOrOpenStop(AppLinksRouter.StopDestination(
            stopID: stopData.stopID,
            regionID: stopData.regionID,
            bookmarkID: bookmarkID
        ))
    }

    func recordBookmarkOpen(_ bookmarkID: UUID?, at stopID: StopID) {
        guard let bookmarkID else { return }
        let destination = StopURLData(stopID: stopID, regionID: currentRegion?.regionIdentifier, bookmarkID: bookmarkID)
        guard let id = bookmarkIntentDonations.bookmarkID(for: destination) else { return }
        bookmarkIntentDonations.opened(id)
    }
}

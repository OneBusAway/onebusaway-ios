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
    func startBookmarkIntentDonations() {
        _ = bookmarkIntentDonations
        let activeIDs = Set(Activity<TripAttributes>.activities.filter {
            LiveActivityRegistry.isLive($0.activityState)
        }.map(\.id))
        LiveActivityBookmarkStore.retain(activityIDs: activeIDs, userDefaults: userDefaults)
    }

    func recordBookmarkOpen(_ bookmarkID: UUID?, at stopID: StopID) {
        guard let bookmarkID else { return }
        let destination = StopURLData(stopID: stopID, regionID: currentRegion?.regionIdentifier, bookmarkID: bookmarkID)
        guard let id = bookmarkIntentDonations.bookmarkID(for: destination) else { return }
        bookmarkIntentDonations.opened(id)
    }
}

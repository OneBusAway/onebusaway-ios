//
//  FakeIntentDonor.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
@testable import OBAKit

/// Records each donation instead of writing to the system's store.
final class FakeIntentDonor: IntentDonor {
    /// The entity id of each stop donated, in order.
    private(set) var openedStops: [String] = []
    private(set) var nextDepartures: [(bookmark: BookmarkEntity, summary: String)] = []
    private(set) var trackedBookmarks: [BookmarkEntity] = []
    private(set) var deletedBookmarks: [Set<UUID>] = []
    var onDelete: ((Set<UUID>) -> Void)?
    var onNextDepartures: ((BookmarkEntity) -> Void)?

    func donateOpenStop(_ stop: StopEntity) {
        openedStops.append(stop.id)
    }

    func donateNextDepartures(_ bookmark: BookmarkEntity, summary: String) {
        nextDepartures.append((bookmark, summary))
        onNextDepartures?(bookmark)
    }

    func donateTrackBookmark(_ bookmark: BookmarkEntity) {
        trackedBookmarks.append(bookmark)
    }

    func deleteBookmarkDonations(for identifiers: Set<UUID>) {
        deletedBookmarks.append(identifiers)
        onDelete?(identifiers)
    }
}

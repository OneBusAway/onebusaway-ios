//
//  BookmarkIntentDonations.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OBAKitCore

@MainActor
final class BookmarkIntentDonations: NSObject, RegionsServiceDelegate {
    private let store: any UserDataStore
    private let userDefaults: UserDefaults
    private let regionID: () -> Int?
    private let donor: () -> (any IntentDonor)?
    private let regionsService: RegionsService?
    private let load: @MainActor (UUID) async -> NextDeparturesSummary.Outcome
    private let now: () -> Date
    private var knownTripIDs: Set<UUID>

    init(
        store: any UserDataStore,
        userDefaults: UserDefaults,
        regionID: @escaping () -> Int?,
        donor: @escaping () -> (any IntentDonor)?,
        regionsService: RegionsService? = nil,
        notificationCenter: NotificationCenter = .default,
        load: @escaping @MainActor (UUID) async -> NextDeparturesSummary.Outcome = {
            await NextDeparturesStore.shared.load(NextDeparturesCardKey(bookmarkID: $0))
        },
        now: @escaping () -> Date = Date.init
    ) {
        self.store = store
        self.userDefaults = userDefaults
        self.regionID = regionID
        self.donor = donor
        self.regionsService = regionsService
        self.load = load
        self.now = now
        knownTripIDs = Set(store.bookmarks.filter(\.isTripBookmark).map(\.id))
        super.init()
        notificationCenter.addObserver(self, selector: #selector(bookmarksDidChange), name: .bookmarksDidChange, object: store)
        regionsService?.addDelegate(self)
    }

    isolated deinit {
        regionsService?.removeDelegate(self)
    }

    /// One task per explicit open. Arrival refreshes never call this method.
    @discardableResult
    func opened(_ bookmarkID: UUID) -> Task<Void, Never>? {
        guard let bookmark = eligibleBookmark(bookmarkID),
              let key = TripBookmarkKey(bookmark: bookmark) else { return nil }
        knownTripIDs.insert(bookmarkID)

        return Task { [weak self] in
            guard let self else { return }
            let outcome = await load(bookmarkID)
            guard let current = eligibleBookmark(bookmarkID),
                  TripBookmarkKey(bookmark: current) == key,
                  case .departures(_, let route, let headsign, let departures) = outcome else { return }
            let summary = NextDeparturesSummary.text(for: .departures(
                bookmarkName: current.name,
                routeShortName: route,
                headsign: headsign,
                departures: departures
            ), now: now())
            donor()?.donateNextDepartures(BookmarkEntity(id: current.id, name: current.name), summary: summary)
        }
    }

    func tracked(_ bookmark: Bookmark, activityID: String, donate: Bool) {
        guard let current = eligibleBookmark(bookmark.id) else { return }
        knownTripIDs.insert(current.id)
        LiveActivityBookmarkStore.associate(current.id, with: activityID, userDefaults: userDefaults)
        if donate {
            donor()?.donateTrackBookmark(BookmarkEntity(id: current.id, name: current.name))
        }
    }

    func bookmarkID(for activityID: String) -> UUID? {
        LiveActivityBookmarkStore.bookmarkID(for: activityID, userDefaults: userDefaults)
    }

    func bookmarkID(for destination: StopURLData) -> UUID? {
        let id = destination.bookmarkID ?? destination.activityID.flatMap { bookmarkID(for: $0) }
        guard let id, let bookmark = store.findBookmark(id: id), bookmark.isTripBookmark,
              bookmark.stopID == destination.stopID,
              destination.regionID == nil || destination.regionID == bookmark.regionIdentifier else { return nil }
        return id
    }

    private func eligibleBookmark(_ id: UUID) -> Bookmark? {
        guard let bookmark = store.findBookmark(id: id), bookmark.isTripBookmark,
              bookmark.regionIdentifier == regionID() else { return nil }
        return bookmark
    }

    @objc private nonisolated func bookmarksDidChange() {
        Task { @MainActor [weak self] in self?.bookmarksChanged() }
    }

    func bookmarksChanged() {
        let currentIDs = Set(store.bookmarks.filter(\.isTripBookmark).map(\.id))
        let removed = knownTripIDs.subtracting(currentIDs)
        knownTripIDs = currentIDs
        deleteDonations(for: removed)
    }

    func regionsService(_ service: RegionsService, deletedCustomRegionIdentifier identifier: RegionIdentifier) {
        let removed = Set(store.bookmarks.filter {
            $0.isTripBookmark && $0.regionIdentifier == identifier
        }.map(\.id))
        deleteDonations(for: removed)
    }

    private func deleteDonations(for identifiers: Set<UUID>) {
        guard !identifiers.isEmpty else { return }
        LiveActivityBookmarkStore.remove(bookmarkIDs: identifiers, userDefaults: userDefaults)
        donor()?.deleteBookmarkDonations(for: identifiers)
    }
}

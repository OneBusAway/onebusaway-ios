//
//  DomainStoreProtocolsTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

/// Verifies that `UserDefaultsStore` and `UserDataStore` compose and satisfy all
/// focused domain repository protocols (`BookmarksStoreProtocol`,
/// `RecentStopsStoreProtocol`, `ProximityAlertsStoreProtocol`,
/// `SavedRoutesStoreProtocol`, `SurveyStateStoreProtocol`, `TabStateStoreProtocol`) and persist mutations made
/// through those protocol boundaries.
@Suite(.serialized)
final class DomainStoreProtocolsTests: OBATestCase {

    private var store: UserDefaultsStore!
    private var stops: [Stop]!
    private var region: Region!

    override init() async throws {
        try await super.init()

        store = UserDefaultsStore(userDefaults: userDefaults)
        stops = try Fixtures.loadSomeStops()
        region = Fixtures.pugetSoundRegion
    }

    // MARK: - Protocol Composition

    @Test func `UserDataStore composes all focused domain store protocols`() {
        let userDataStore: any UserDataStore = store
        let bookmarksStore: any BookmarksStoreProtocol = userDataStore
        let recentStopsStore: any RecentStopsStoreProtocol = userDataStore
        let recentRoutesStore: any RecentRoutesStoreProtocol = userDataStore
        let proximityAlertsStore: any ProximityAlertsStoreProtocol = userDataStore
        let savedRoutesStore: any SavedRoutesStoreProtocol = userDataStore
        let surveyStateStore: any SurveyStateStoreProtocol = userDataStore
        let tabStateStore: any TabStateStoreProtocol = userDataStore
        let stopPreferencesStore: any StopPreferencesStore = store

        #expect(bookmarksStore === store)
        #expect(recentStopsStore === store)
        #expect(recentRoutesStore === store)
        #expect(proximityAlertsStore === store)
        #expect(savedRoutesStore === store)
        #expect(surveyStateStore === store)
        #expect(tabStateStore === store)
        #expect(stopPreferencesStore === store)
    }

    // MARK: - BookmarksStoreProtocol

    @Test func `BookmarksStoreProtocol operations persist across store instances`() throws {
        let bookmarksStore: any BookmarksStoreProtocol = store
        let stop = try #require(stops.first)
        let group = BookmarkGroup(name: "Commute", sortOrder: 0)
        let bookmark = Bookmark(name: "Morning Stop", regionIdentifier: region.regionIdentifier, stop: stop)
        bookmark.isFavorite = true

        bookmarksStore.upsert(bookmarkGroup: group)
        bookmarksStore.add(bookmark, to: group)
        bookmarksStore.setPinned(true, for: bookmark)

        let reloaded: any BookmarksStoreProtocol = UserDefaultsStore(userDefaults: userDefaults)
        #expect(reloaded.bookmarkGroups.map(\.id) == [group.id])
        #expect(reloaded.bookmarksInGroup(group).map(\.id) == [bookmark.id])
        #expect(reloaded.favoritedBookmarks.map(\.id) == [bookmark.id])
        #expect(reloaded.findBookmark(id: bookmark.id)?.isPinned == true)
        #expect(reloaded.findBookmark(stopID: stop.id)?.id == bookmark.id)
        #expect(reloaded.findBookmarks(matching: "Morning").map(\.id) == [bookmark.id])
        #expect(reloaded.findBookmarks(in: region).map(\.id) == [bookmark.id])
        #expect(reloaded.checkForDuplicates(bookmark: bookmark))

        reloaded.delete(bookmark: bookmark)
        reloaded.deleteGroup(id: group.id)

        let afterDelete: any BookmarksStoreProtocol = UserDefaultsStore(userDefaults: userDefaults)
        #expect(afterDelete.bookmarks.isEmpty)
        #expect(afterDelete.bookmarkGroups.isEmpty)
    }

    // MARK: - RecentStopsStoreProtocol

    @Test func `RecentStopsStoreProtocol operations persist across store instances`() throws {
        let recentsStore: any RecentStopsStoreProtocol = store
        let first = try #require(stops.first)
        let second = try #require(stops.dropFirst().first)
        first.regionIdentifier = region.regionIdentifier
        second.regionIdentifier = region.regionIdentifier

        recentsStore.addRecentStop(first, region: region)
        recentsStore.addRecentStop(second, region: region)

        let reloaded: any RecentStopsStoreProtocol = UserDefaultsStore(userDefaults: userDefaults)
        #expect(reloaded.maximumRecentStopsCount == 20)
        #expect(reloaded.recentStops.map(\.id) == [second.id, first.id])
        #expect(reloaded.recentStops(in: region).map(\.id) == [second.id, first.id])
        #expect(reloaded.findRecentStops(matching: first.name).contains { $0.id == first.id })

        reloaded.delete(recentStop: first)
        #expect(reloaded.recentStops.map(\.id) == [second.id])

        reloaded.deleteAllRecentStops()
        let afterDeleteAll: any RecentStopsStoreProtocol = UserDefaultsStore(userDefaults: userDefaults)
        #expect(afterDeleteAll.recentStops.isEmpty)
    }

    // MARK: - ProximityAlertsStoreProtocol

    @Test func `ProximityAlertsStoreProtocol operations persist across store instances`() throws {
        let alertsStore: any ProximityAlertsStoreProtocol = store
        let stop = try #require(stops.first)
        let freshAlert = ProximityAlert(stop: stop, regionID: region.regionIdentifier)
        let expiredAlert = ProximityAlert(
            stop: stop,
            createdAt: Date().addingTimeInterval(-25 * 60 * 60),
            regionID: region.regionIdentifier
        )

        #expect(alertsStore.add(proximityAlert: freshAlert))
        #expect(alertsStore.add(proximityAlert: expiredAlert))

        let reloaded: any ProximityAlertsStoreProtocol = UserDefaultsStore(userDefaults: userDefaults)
        #expect(reloaded.proximityAlerts.count == 2)

        reloaded.deleteExpiredProximityAlerts()
        #expect(reloaded.proximityAlerts.map(\.id) == [freshAlert.id])

        #expect(reloaded.delete(proximityAlert: freshAlert))
        #expect(reloaded.proximityAlerts.isEmpty)

        #expect(reloaded.add(proximityAlert: freshAlert))
        #expect(reloaded.deleteAllProximityAlerts())
        #expect(UserDefaultsStore(userDefaults: userDefaults).proximityAlerts.isEmpty)
    }

    // MARK: - SurveyStateStoreProtocol

    @Test func `SurveyStateStoreProtocol tracks completion, deferral cadence, and preferences`() {
        var surveyStore: any SurveyStateStoreProtocol = store
        let userID = surveyStore.surveyUserIdentifier
        #expect(!userID.isEmpty)

        surveyStore.alwaysShowSurveysOnStops = true
        surveyStore.isSurveyEnabled = false
        let reminderDate = Date(timeIntervalSince1970: 1_800_000_000)
        surveyStore.nextSurveyReminderDate = reminderDate

        surveyStore.markSurveyForLater(surveyId: 42, userIdentifier: userID)
        #expect(surveyStore.isSurveyMarkedForLater(surveyId: 42, userIdentifier: userID))
        #expect(!surveyStore.shouldShowSurveyLater(surveyId: 42, userIdentifier: userID))

        // Survey re-appears every 3 app launches after deferral.
        surveyStore.incrementAppLaunchCount()
        surveyStore.incrementAppLaunchCount()
        #expect(!surveyStore.shouldShowSurveyLater(surveyId: 42, userIdentifier: userID))

        surveyStore.incrementAppLaunchCount()
        #expect(surveyStore.shouldShowSurveyLater(surveyId: 42, userIdentifier: userID))

        // Completing a deferred survey clears its "for later" marker.
        surveyStore.markSurveyCompleted(surveyId: 42, userIdentifier: userID)

        let reloaded: any SurveyStateStoreProtocol = UserDefaultsStore(userDefaults: userDefaults)
        #expect(reloaded.surveyUserIdentifier == userID)
        #expect(reloaded.alwaysShowSurveysOnStops == true)
        #expect(reloaded.isSurveyEnabled == false)
        expectClose(reloaded.nextSurveyReminderDate, reminderDate, within: 1.0)
        #expect(reloaded.appLaunchCount == 3)
        #expect(reloaded.isSurveyCompleted(surveyId: 42, userIdentifier: userID))
        #expect(!reloaded.isSurveyMarkedForLater(surveyId: 42, userIdentifier: userID))
    }

    // MARK: - TabStateStoreProtocol

    @Test(arguments: [
        SelectedTab.map,
        SelectedTab.recentStops,
        SelectedTab.bookmarks,
        SelectedTab.vehicles,
        SelectedTab.settings,
    ])
    func `TabStateStoreProtocol persists selected tab across store instances`(tab: SelectedTab) {
        var tabStore: any TabStateStoreProtocol = store
        tabStore.lastSelectedView = tab

        let reloaded: any TabStateStoreProtocol = UserDefaultsStore(userDefaults: userDefaults)
        #expect(reloaded.lastSelectedView == tab)
    }
}

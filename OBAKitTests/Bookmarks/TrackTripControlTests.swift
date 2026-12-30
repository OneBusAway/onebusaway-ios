//
//  TrackTripControlTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import ActivityKit
import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
final class TrackTripControlTests: OBATestCase {
    private let regionID = Fixtures.pugetSoundRegion.regionIdentifier

    private func makeStopBookmark(name: String, isFavorite: Bool, regionIdentifier: Int? = nil) throws -> Bookmark {
        let stop = try #require(try Fixtures.loadSomeStops().first)
        let bookmark = Bookmark(
            name: name,
            regionIdentifier: regionIdentifier ?? regionID,
            stop: stop
        )
        bookmark.isFavorite = isFavorite
        return bookmark
    }

    private func makeTripBookmark(
        name: String,
        routeShortName: String,
        tripHeadsign: String,
        isFavorite: Bool = true,
        regionIdentifier: Int? = nil
    ) throws -> Bookmark {
        let stop = try #require(try Fixtures.loadSomeStops().first)
        var root = try #require(
            JSONSerialization.jsonObject(
                with: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_75414.json")
            ) as? [String: Any]
        )
        var dataSection = try #require(root["data"] as? [String: Any])
        var entry = try #require(dataSection["entry"] as? [String: Any])
        var arrivals = try #require(entry["arrivalsAndDepartures"] as? [[String: Any]])
        var first = try #require(arrivals.first)
        first["routeShortName"] = routeShortName
        first["tripHeadsign"] = tripHeadsign
        arrivals[0] = first
        entry["arrivalsAndDepartures"] = arrivals
        dataSection["entry"] = entry
        root["data"] = dataSection
        let body = try JSONSerialization.data(withJSONObject: root)
        let service = buildRESTService(dataLoader: MockDataLoader(testName: name))
        let arrival = try #require(service.decodeKeptBody(StopArrivals.self, from: body).entry.arrivalsAndDepartures.first)

        let bookmark = Bookmark(
            name: name,
            regionIdentifier: regionIdentifier ?? regionID,
            arrivalDeparture: arrival,
            stop: stop
        )
        bookmark.isFavorite = isFavorite
        return bookmark
    }

    // MARK: - Primary Trip Selection & Toggle State Synchronization

    @Test func `Resolver selects first favorited trip bookmark in display order and skips whole-stop bookmarks`() throws {
        let wholeStopFav = try makeStopBookmark(name: "Stop Only", isFavorite: true)
        let otherRegionTrip = try makeTripBookmark(
            name: "Other Region Trip",
            routeShortName: "1",
            tripHeadsign: "North",
            isFavorite: true,
            regionIdentifier: regionID + 1
        )
        let tripNonFav = try makeTripBookmark(name: "44 Ballard", routeShortName: "44", tripHeadsign: "Ballard", isFavorite: false)
        let tripFav = try makeTripBookmark(name: "49 U District", routeShortName: "49", tripHeadsign: "U District", isFavorite: true)

        let picked = TrackTripControlResolver.primaryTripBookmark(
            from: [wholeStopFav, otherRegionTrip, tripNonFav, tripFav],
            regionIdentifier: regionID
        )
        #expect(picked?.id == tripFav.id)

        // Falls back to first non-favorite trip bookmark when no trip bookmark is favorited.
        let nonFavFallback = TrackTripControlResolver.primaryTripBookmark(
            from: [wholeStopFav, tripNonFav],
            regionIdentifier: regionID
        )
        #expect(nonFavFallback?.id == tripNonFav.id)

        // Whole-stop-only region produces nil.
        #expect(TrackTripControlResolver.primaryTripBookmark(from: [wholeStopFav], regionIdentifier: regionID) == nil)
    }

    @Test func `Toggle state synchronizes with running Live Activities matching primary trip`() throws {
        let primary = try makeTripBookmark(name: "10 Capitol Hill", routeShortName: "10", tripHeadsign: "Capitol Hill", isFavorite: true)
        let other = try makeTripBookmark(name: "49 Downtown", routeShortName: "49", tripHeadsign: "Downtown", isFavorite: false)

        // Running activity for a different route leaves the primary toggle OFF.
        let otherActivity = TrackTripControlResolver.RunningActivity(
            id: "act-other",
            staticData: TrackTripControlResolver.staticData(for: other, regionID: regionID)
        )
        let offState = TrackTripControlResolver.resolve(
            bookmarks: [primary, other],
            regionIdentifier: regionID,
            runningActivities: [otherActivity],
            emptyTitle: WidgetStrings.controlTrackTripEmptyTitle,
            trackingSubtitle: WidgetStrings.controlTrackTripTrackingValue,
            idleSubtitle: WidgetStrings.controlTrackTripIdleValue
        )
        #expect(!offState.isTracking)
        #expect(offState.activeActivityID == nil)
        #expect(offState.bookmarkID == primary.id)
        #expect(offState.title == "10 Capitol Hill")
        #expect(offState.subtitle == WidgetStrings.controlTrackTripIdleValue)

        // Running activity matching primary trip (including pinned tripID) turns toggle ON.
        var matchingStatic = TrackTripControlResolver.staticData(for: primary, regionID: regionID)
        matchingStatic = TripAttributes.StaticData(
            routeShortName: matchingStatic.routeShortName,
            routeHeadsign: matchingStatic.routeHeadsign,
            stopID: matchingStatic.stopID,
            regionID: matchingStatic.regionID,
            tripID: "1_trip_pinned"
        )
        let matchingActivity = TrackTripControlResolver.RunningActivity(id: "act-primary", staticData: matchingStatic)

        let onState = TrackTripControlResolver.resolve(
            bookmarks: [primary, other],
            regionIdentifier: regionID,
            runningActivities: [otherActivity, matchingActivity],
            emptyTitle: WidgetStrings.controlTrackTripEmptyTitle,
            trackingSubtitle: WidgetStrings.controlTrackTripTrackingValue,
            idleSubtitle: WidgetStrings.controlTrackTripIdleValue
        )
        #expect(onState.isTracking)
        #expect(onState.activeActivityID == "act-primary")
        #expect(onState.subtitle == WidgetStrings.controlTrackTripTrackingValue)
    }

    @Test func `Toggle actions compute start, stop, alreadyStopped, and missing bookmark error`() throws {
        let stopOnly = try makeStopBookmark(name: "Stop Only", isFavorite: true)

        // Missing or whole-stop-only bookmarks throw a localized error dialog error.
        #expect(throws: TrackTripControlError.noTripBookmarks) {
            try TrackTripControlResolver.toggleAction(
                targetValue: true,
                bookmarks: [BookmarkSnapshot](),
                regionIdentifier: regionID,
                runningActivities: []
            )
        }
        #expect(throws: TrackTripControlError.noTripBookmarks) {
            try TrackTripControlResolver.toggleAction(
                targetValue: true,
                bookmarks: [stopOnly],
                regionIdentifier: regionID,
                runningActivities: []
            )
        }
        #expect(TrackTripControlError.noTripBookmarks.errorDescription == WidgetStrings.controlTrackTripNoBookmarksError)

        let trip = try makeTripBookmark(name: "8 Seattle Center", routeShortName: "8", tripHeadsign: "Seattle Center", isFavorite: true)
        let startAction = try TrackTripControlResolver.toggleAction(
            targetValue: true,
            bookmarks: [trip],
            regionIdentifier: regionID,
            runningActivities: []
        )
        #expect(startAction == .startTracking(bookmarkID: trip.id))

        let running = TrackTripControlResolver.RunningActivity(
            id: "act-8",
            staticData: TrackTripControlResolver.staticData(for: trip, regionID: regionID)
        )
        let stopAction = try TrackTripControlResolver.toggleAction(
            targetValue: false,
            bookmarks: [trip],
            regionIdentifier: regionID,
            runningActivities: [running]
        )
        #expect(stopAction == .stopTracking(activityID: "act-8"))

        let noopStop = try TrackTripControlResolver.toggleAction(
            targetValue: false,
            bookmarks: [trip],
            regionIdentifier: regionID,
            runningActivities: []
        )
        #expect(noopStop == .alreadyStopped)
    }

    /// A bookmark whose stored route short name is blank or padded must key its
    /// Live Activity the same way in the app and in the control, or the toggle
    /// shows Off while the trip is tracked and can't stop it.
    @Test(arguments: ["", "   ", "  44  "])
    func `Control matches an in-app activity when the route short name is blank or padded`(storedRouteShortName: String) throws {
        let source = try makeTripBookmark(name: "44 Ballard", routeShortName: "44", tripHeadsign: "Ballard")
        var json = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(source)) as? [String: Any]
        )
        json["routeShortName"] = storedRouteShortName
        let bookmark = try JSONDecoder().decode(Bookmark.self, from: JSONSerialization.data(withJSONObject: json))
        try #require(bookmark.routeShortName == storedRouteShortName)

        let inAppStaticData = BookmarkActions.liveActivityStaticData(
            for: bookmark,
            regionID: regionID,
            arrivalDepartures: []
        )
        // Raw, so it still matches the stop's arrivals and stop-page activities.
        #expect(inAppStaticData.routeShortName == storedRouteShortName)

        // A stop-page start stores the departure's raw route short name.
        let stopPageStaticData = TripAttributes.StaticData(
            routeShortName: storedRouteShortName,
            routeHeadsign: "Ballard",
            stopID: bookmark.stopID,
            tripID: "1_trip_pinned"
        )
        #expect(stopPageStaticData.tracksSameTrip(as: inAppStaticData))

        let activity = TrackTripControlResolver.RunningActivity(id: "act-in-app", staticData: inAppStaticData)
        let state = TrackTripControlResolver.resolve(
            bookmarks: [bookmark],
            regionIdentifier: regionID,
            runningActivities: [activity],
            emptyTitle: WidgetStrings.controlTrackTripEmptyTitle,
            trackingSubtitle: WidgetStrings.controlTrackTripTrackingValue,
            idleSubtitle: WidgetStrings.controlTrackTripIdleValue
        )
        #expect(state.isTracking)
        #expect(state.activeActivityID == "act-in-app")

        let stop = try TrackTripControlResolver.toggleAction(
            targetValue: false,
            bookmarks: [bookmark],
            regionIdentifier: regionID,
            runningActivities: [activity]
        )
        #expect(stop == .stopTracking(activityID: "act-in-app"))
    }

    // MARK: - TrackBookmarkIntent & Control Reload Synchronization

    @Test func `TrackBookmarkIntent throws error dialog when bookmark is missing`() async {
        let intent = TrackBookmarkIntent(bookmark: BookmarkEntity(id: UUID(), name: "Missing Trip"))
        await #expect(throws: (any Error).self) {
            _ = try await intent.perform()
        }
    }

    @Test func `Application wires LiveActivityTracker changes to reload Bookmark controls`() throws {
        let originalReloadControls = BookmarkWidgetRefresher.defaultReloadControls
        defer { BookmarkWidgetRefresher.defaultReloadControls = originalReloadControls }

        var reloadCalls = 0
        BookmarkWidgetRefresher.defaultReloadControls = {
            reloadCalls += 1
        }

        let application = buildApplication(queue: OperationQueue(), dataLoader: MockDataLoader(testName: name))
        reloadCalls = 0

        application.liveActivityTracker.onActivitiesChanged?()
        #expect(reloadCalls == 1)
    }
}

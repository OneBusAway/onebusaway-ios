//
//  WidgetNextBusControlTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import SwiftUI
import Testing
import UIKit
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
final class WidgetNextBusControlTests: OBATestCase {
    private static let formatters = Formatters(
        locale: Locale(identifier: "en_US"),
        calendar: Calendar(identifier: .gregorian),
        themeColors: ThemeColors.shared
    )

    private let regionID = Fixtures.pugetSoundRegion.regionIdentifier
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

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

    private func makeArrival(minutesFromNow: TimeInterval, routeShortName: String = "49") throws -> ArrivalDeparture {
        var root = try #require(
            JSONSerialization.jsonObject(
                with: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_75414.json")
            ) as? [String: Any]
        )
        var dataSection = try #require(root["data"] as? [String: Any])
        var entry = try #require(dataSection["entry"] as? [String: Any])
        var arrivals = try #require(entry["arrivalsAndDepartures"] as? [[String: Any]])
        var first = try #require(arrivals.first)
        let targetMillis = Int64(now.addingTimeInterval(minutesFromNow * 60).timeIntervalSince1970 * 1000)
        for key in ["predictedArrivalTime", "predictedDepartureTime", "scheduledArrivalTime", "scheduledDepartureTime"] {
            first[key] = targetMillis
        }
        first["routeShortName"] = routeShortName
        arrivals[0] = first
        entry["arrivalsAndDepartures"] = arrivals
        dataSection["entry"] = entry
        root["data"] = dataSection
        let body = try JSONSerialization.data(withJSONObject: root)
        let service = buildRESTService(dataLoader: MockDataLoader(testName: name))
        return try #require(service.decodeKeptBody(StopArrivals.self, from: body).entry.arrivalsAndDepartures.first)
    }

    private func renderControlTemplate(_ state: NextBusControlState) throws -> Data {
        let label = Label {
            Text(state.title)
            Text(state.subtitle)
        } icon: {
            Image(systemName: state.systemImageName)
        }
        .frame(width: 160, height: 64)

        let renderer = ImageRenderer(content: label)
        renderer.scale = 2.0
        let cgImage = try #require(renderer.cgImage)
        return try #require(UIImage(cgImage: cgImage).pngData())
    }

    // MARK: - Value Resolution

    @Test func `Prioritizes favorite bookmark in active region`() throws {
        let otherRegionFav = try makeStopBookmark(name: "Other Region", isFavorite: true, regionIdentifier: regionID + 1)
        let nonFav = try makeStopBookmark(name: "Regular", isFavorite: false)
        let fav = try makeStopBookmark(name: "Morning Bus", isFavorite: true)

        let resolved = NextBusControlResolver.primaryBookmark(
            from: [otherRegionFav, nonFav, fav],
            regionIdentifier: regionID
        )
        #expect(resolved?.id == fav.id)
    }

    @Test func `Empty bookmarks or nil region resolves placeholder state`() throws {
        let fav = try makeStopBookmark(name: "Morning Bus", isFavorite: true)

        let state = NextBusControlResolver.resolve(
            bookmarks: [fav],
            regionIdentifier: nil,
            arrivalsForBookmark: { _ in [] },
            formatters: Self.formatters,
            now: now,
            emptyTitle: "Next Departure",
            emptySubtitle: "Add a bookmark",
            noDeparturesSubtitle: "No upcoming departures"
        )

        #expect(state.bookmarkID == nil)
        #expect(state.title == "Next Departure")
        #expect(state.subtitle == "Add a bookmark")
        #expect(state.countdownText == nil)
    }

    @Test func `Resolves next upcoming departure countdown from cached arrivals`() throws {
        let fav = try makeStopBookmark(name: "15th & Galer", isFavorite: true)
        let pastArrival = try makeArrival(minutesFromNow: -3, routeShortName: "10")
        let soonArrival = try makeArrival(minutesFromNow: 6, routeShortName: "49")
        let laterArrival = try makeArrival(minutesFromNow: 18, routeShortName: "49")

        let state = NextBusControlResolver.resolve(
            bookmarks: [fav],
            regionIdentifier: regionID,
            arrivalsForBookmark: { _ in [laterArrival, pastArrival, soonArrival] },
            formatters: Self.formatters,
            now: now,
            emptyTitle: "Next Departure",
            emptySubtitle: "Add a bookmark",
            noDeparturesSubtitle: "No upcoming departures"
        )

        #expect(state.bookmarkID == fav.id)
        #expect(state.title == "49 · 6m")
        #expect(state.subtitle == "15th & Galer")
        #expect(state.countdownText == "6m")
    }

    @Test func `Falls back to scheduled departure and then no-departures subtitle`() throws {
        let fav = try makeStopBookmark(name: "15th & Galer", isFavorite: true)
        let scheduled = ScheduledDeparture(
            tripID: "trip_1",
            routeID: "1_49",
            tripHeadsign: "Downtown",
            route: nil,
            date: now.addingTimeInterval(9 * 60)
        )

        let scheduledState = NextBusControlResolver.resolve(
            bookmarks: [fav],
            regionIdentifier: regionID,
            arrivalsForBookmark: { _ in [] },
            scheduledForBookmark: { _ in [scheduled] },
            formatters: Self.formatters,
            now: now,
            emptyTitle: "Next Departure",
            emptySubtitle: "Add a bookmark",
            noDeparturesSubtitle: "No upcoming departures"
        )
        #expect(scheduledState.bookmarkID == fav.id)
        #expect(scheduledState.countdownText == "9m")

        let emptyArrivalsState = NextBusControlResolver.resolve(
            bookmarks: [fav],
            regionIdentifier: regionID,
            arrivalsForBookmark: { _ in [] },
            formatters: Self.formatters,
            now: now,
            emptyTitle: "Next Departure",
            emptySubtitle: "Add a bookmark",
            noDeparturesSubtitle: "No upcoming departures"
        )
        #expect(emptyArrivalsState.bookmarkID == fav.id)
        #expect(emptyArrivalsState.title == "15th & Galer")
        #expect(emptyArrivalsState.subtitle == "No upcoming departures")
        #expect(emptyArrivalsState.countdownText == nil)
    }

    // MARK: - Template Rendering

    @Test func `Control template renders distinct non-empty outputs across states`() throws {
        let active = NextBusControlState(
            bookmarkID: UUID(),
            title: "49 · 6m",
            subtitle: "15th & Galer",
            countdownText: "6m"
        )
        let empty = NextBusControlState(
            bookmarkID: nil,
            title: "Next Departure",
            subtitle: "Add a bookmark"
        )

        let activeData = try renderControlTemplate(active)
        let emptyData = try renderControlTemplate(empty)
        #expect(!activeData.isEmpty)
        #expect(!emptyData.isEmpty)
        #expect(activeData != emptyData)
    }

    // MARK: - Intent Action Invocation

    @Test func `Posting BookmarkControlOpenRequest for resolved bookmark delivers stop and region`() throws {
        let fav = try makeStopBookmark(name: "15th & Galer", isFavorite: true)
        let center = NotificationCenter()
        var receivedStopID: StopID?
        var receivedRegionID: Int?

        let token = center.addObserver(forName: .bookmarkControlOpenRequested, object: nil, queue: nil) { note in
            receivedStopID = note.userInfo?[BookmarkControlOpenRequest.stopIDUserInfoKey] as? StopID
            receivedRegionID = note.userInfo?[BookmarkControlOpenRequest.regionIDUserInfoKey] as? Int
        }
        defer { center.removeObserver(token) }

        BookmarkControlOpenRequest.post(fav, notificationCenter: center)

        #expect(receivedStopID == fav.stopID)
        #expect(receivedRegionID == fav.regionIdentifier)
    }
}

//
//  WatchBookmarkSectionOrderTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
import OBAKitCore

struct WatchBookmarkSectionOrderTests {
    @Test func `Sort upcoming departures without reordering unknown or tied departures`() {
        let now = Date(timeIntervalSince1970: 1_798_240_800)
        let near = now.addingTimeInterval(60)
        let far = now.addingTimeInterval(600)
        let departed = now.addingTimeInterval(-60)
        let rows = [
            row("Unknown"),
            row("Later", schedule: far),
            row("Sooner", schedule: near),
            row("Departed", schedule: departed),
            row("Also sooner", schedule: near),
            row("Departing now", schedule: now)
        ]
        let group = WatchBookmarkSection(id: UUID(), title: "Commute", bookmarks: rows)
        let ordered = group.orderedByDeparture(at: now)

        #expect(ordered.id == group.id)
        #expect(ordered.title == "Commute")
        #expect(ordered.bookmarks.map(\.bookmark.name) == ["Departing now", "Sooner", "Also sooner", "Later", "Unknown", "Departed"])
        #expect(group.bookmarks == rows)
    }

    @Test func `Order predicted arrivals and the saved timetable by what the row displays`() {
        let now = Date(timeIntervalSince1970: 1_798_240_800)
        let prediction = ArrivalDeparture(
            predicted: true,
            predictedDeparture: now.addingTimeInterval(60),
            routeID: "1_49",
            scheduledArrival: now.addingTimeInterval(600),
            scheduledDeparture: now.addingTimeInterval(600),
            serviceDate: now,
            stopID: "pine",
            tripID: "live"
        )
        let rows = [row("Saved timetable", schedule: now.addingTimeInterval(180)), row("Predicted", arrival: prediction)]
        let group = WatchBookmarkSection(id: UUID(), title: "", bookmarks: rows)
        #expect(group.orderedByDeparture(at: now).bookmarks.map(\.bookmark.name) == ["Predicted", "Saved timetable"])
    }

    private func row(_ name: String, arrival: ArrivalDeparture? = nil, schedule: Date? = nil) -> WatchBookmarkArrival {
        let bookmark = WatchBookmark(
            id: UUID(), name: name, regionIdentifier: 1, stopID: name, stopName: name,
            latitude: 47.61, longitude: -122.33, isFavorite: false
        )
        let timetable = schedule.map { ScheduledDeparture(tripID: name, routeID: "1_49", tripHeadsign: "Downtown", route: nil, date: $0) }
        return WatchBookmarkArrival(bookmark: bookmark, nextArrival: arrival, nextScheduledDeparture: timetable)
    }
}

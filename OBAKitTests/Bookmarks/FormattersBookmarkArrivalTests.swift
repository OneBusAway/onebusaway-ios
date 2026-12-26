//
//  FormattersBookmarkArrivalTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
final class FormattersBookmarkArrivalTests: OBATestCase {

    // MARK: - Helpers

    private var formatters: Formatters!

    override init() async throws {
        try await super.init()
        formatters = Formatters(
            locale: Locale(identifier: "en_US"),
            calendar: Calendar(identifier: .gregorian),
            themeColors: ThemeColors.shared
        )
        formatters.timeFormatter.timeZone = TimeZone(identifier: "America/Los_Angeles")
    }

    private func makeTripBookmark(
        name: String = "Route 40",
        isFavorite: Bool = false,
        withDestination: Bool = false
    ) throws -> Bookmark {
        let stopArrivals = try Fixtures.loadRESTAPIPayload(
            type: StopArrivals.self,
            fileName: "arrivals-and-departures-for-stop-1_10914.json"
        )
        let arrivalDeparture = try #require(stopArrivals.arrivalsAndDepartures.first)
        let destinationStop = withDestination ? try #require(try Fixtures.loadSomeStops().first) : nil
        let bookmark = try #require(Bookmark(
            name: name,
            regionIdentifier: pugetSoundRegionIdentifier,
            arrivalDeparture: arrivalDeparture,
            destinationStop: destinationStop
        ))
        bookmark.isFavorite = isFavorite
        return bookmark
    }

    private func makeStopBookmark(name: String = "Pine St") throws -> Bookmark {
        let stop = try #require(try Fixtures.loadSomeStops().first)
        return Bookmark(name: name, regionIdentifier: pugetSoundRegionIdentifier, stop: stop)
    }

    private func makeArrivalDeparture(
        tripID: String,
        minutesFromNow: Double,
        isArrival: Bool = false,
        isRealTime: Bool = true,
        scheduleDeviationMinutes: Double = 0,
        now: Date = Date()
    ) throws -> ArrivalDeparture {
        let scheduled = now.addingTimeInterval(minutesFromNow * 60)
        let predicted = scheduled.addingTimeInterval(scheduleDeviationMinutes * 60)
        let scheduledTs = Int(scheduled.timeIntervalSinceReferenceDate)
        let predictedTs = Int(predicted.timeIntervalSinceReferenceDate)
        return try Fixtures.arrivalDeparture(
            predicted: isRealTime,
            scheduledArrival: isArrival ? scheduledTs : 0,
            predictedArrival: (isRealTime && isArrival) ? predictedTs : 0,
            scheduledDeparture: !isArrival ? scheduledTs : 0,
            predictedDeparture: (isRealTime && !isArrival) ? predictedTs : 0,
            stopSequence: isArrival ? 2 : 0,
            tripID: tripID
        )
    }

    // MARK: - accessibilityLabel(for:)

    @Test func `accessibilityLabel formats stop, route, and favorite route bookmarks`() throws {
        let stopBookmark = try makeStopBookmark(name: "3rd & Pike")
        let stopRow = BookmarkRowViewModel(bookmark: stopBookmark, arrivalDepartures: [], highlightedTripIDs: [])
        #expect(formatters.accessibilityLabel(for: stopRow) == "Stop Bookmark, 3rd & Pike")

        let routeBookmark = try makeTripBookmark(name: "Route 40", isFavorite: false)
        let routeRow = BookmarkRowViewModel(bookmark: routeBookmark, arrivalDepartures: [], highlightedTripIDs: [])
        #expect(formatters.accessibilityLabel(for: routeRow) == "Route Bookmark, Route 40")

        let favBookmark = try makeTripBookmark(name: "Morning Express", isFavorite: true)
        let favRow = BookmarkRowViewModel(bookmark: favBookmark, arrivalDepartures: [], highlightedTripIDs: [])
        #expect(formatters.accessibilityLabel(for: favRow) == "Favorite Route Bookmark, Morning Express")
    }

    // MARK: - savedArrivalsText

    @Test func `savedArrivalsText returns nil when savedArrivalsDate is nil`() throws {
        let bookmark = try makeTripBookmark()
        let row = BookmarkRowViewModel(bookmark: bookmark, arrivalDepartures: [], highlightedTripIDs: [])
        #expect(formatters.savedArrivalsText(for: row) == nil)
    }

    @Test func `savedArrivalsText returns offline timetable text when showing timetable`() throws {
        let bookmark = try makeTripBookmark()
        let savedAt = Date().addingTimeInterval(-300)
        let d1 = ScheduledDeparture(tripID: "t1", routeID: "r1", tripHeadsign: "Downtown", route: nil, date: Date().addingTimeInterval(300))
        let row = BookmarkRowViewModel(
            bookmark: bookmark,
            arrivalDepartures: [],
            highlightedTripIDs: [],
            savedArrivalsDate: savedAt,
            scheduledDepartures: [d1]
        )
        #expect(formatters.savedArrivalsText(for: row) == Formatters.offlineTimetableText)
        #expect(formatters.savedArrivalsText(savedAt: savedAt, isShowingTimetable: true) == Formatters.offlineTimetableText)
    }

    @Test func `savedArrivalsText omits date for today and includes date for earlier days`() {
        let now = Date()
        let todayText = formatters.savedArrivalsText(savedAt: now, isShowingTimetable: false)
        let expectedTime = formatters.timeFormatter.string(from: now)
        #expect(todayText == "Offline, saved \(expectedTime)")

        var calendar = Calendar.current
        calendar.timeZone = formatters.timeFormatter.timeZone
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now)!
        let yesterdayText = formatters.savedArrivalsText(savedAt: yesterday, isShowingTimetable: false)
        #expect(yesterdayText.hasPrefix("Offline, saved "))
        #expect(yesterdayText != "Offline, saved \(formatters.timeFormatter.string(from: yesterday))")
    }

    // MARK: - destinationText(for:spoken:)

    @Test func `destinationText returns nil when destination stop or status is missing`() throws {
        let noDestBookmark = try makeTripBookmark(withDestination: false)
        let noDestRow = BookmarkRowViewModel(bookmark: noDestBookmark, arrivalDepartures: [], highlightedTripIDs: [])
        #expect(formatters.destinationText(for: noDestRow) == nil)

        let destBookmark = try makeTripBookmark(withDestination: true)
        let noStatusRow = BookmarkRowViewModel(bookmark: destBookmark, arrivalDepartures: [], highlightedTripIDs: [])
        #expect(formatters.destinationText(for: noStatusRow) == nil)
    }

    @Test func `destinationText formats loading and notServed states`() throws {
        let bookmark = try makeTripBookmark(withDestination: true)
        let stopName = try #require(bookmark.destinationStopName)

        let dep = try makeArrivalDeparture(tripID: "t1", minutesFromNow: 5)
        let loadingRow = BookmarkRowViewModel(
            bookmark: bookmark,
            arrivalDepartures: [dep],
            highlightedTripIDs: [],
            destinationLookup: { _ in .pending }
        )
        #expect(formatters.destinationText(for: loadingRow) == "Loading arrival at \(stopName)…")

        let notServedRow = BookmarkRowViewModel(
            bookmark: bookmark,
            arrivalDepartures: [dep],
            highlightedTripIDs: [],
            destinationLookup: { _ in .notServed }
        )
        #expect(formatters.destinationText(for: notServedRow) == "Upcoming trips don't stop at \(stopName)")
    }

    @Test(arguments: [
        (true, false),
        (false, false),
        (true, true),
        (false, true),
    ])
    func `destinationText formats real-time and scheduled arrivals for visual and spoken modes`(
        isRealTime: Bool,
        spoken: Bool
    ) throws {
        let bookmark = try makeTripBookmark(withDestination: true)
        let stopName = try #require(bookmark.destinationStopName)
        let arrivalDate = Date(timeIntervalSinceReferenceDate: 1_700_001_000)
        let arrival = DestinationArrival(
            arrivalDate: arrivalDate,
            scheduledArrivalDate: arrivalDate.addingTimeInterval(-60),
            isRealTime: isRealTime
        )
        let dep = try makeArrivalDeparture(tripID: "t1", minutesFromNow: 5)
        let row = BookmarkRowViewModel(
            bookmark: bookmark,
            arrivalDepartures: [dep],
            highlightedTripIDs: [],
            destinationLookup: { _ in .arrives(arrival) }
        )

        let timeString = formatters.timeFormatter.string(from: arrivalDate)
        let text = formatters.destinationText(for: row, spoken: spoken)
        switch (isRealTime, spoken) {
        case (true, false):
            #expect(text == "Arrives \(timeString) · \(stopName)")
        case (false, false):
            #expect(text == "Arrives \(timeString) (scheduled) · \(stopName)")
        case (true, true):
            #expect(text == "Arrives \(stopName) at \(timeString)")
        case (false, true):
            #expect(text == "Arrives \(stopName) at \(timeString) (scheduled)")
        }
    }

    // MARK: - accessibilityValue(for:)

    @Test func `accessibilityValue returns savedText with period when offline and no upcoming departures`() throws {
        let bookmark = try makeTripBookmark()
        let savedAt = Date()
        let row = BookmarkRowViewModel(
            bookmark: bookmark,
            arrivalDepartures: [],
            highlightedTripIDs: [],
            savedArrivalsDate: savedAt
        )
        let expectedTime = formatters.timeFormatter.string(from: savedAt)
        #expect(formatters.accessibilityValue(for: row) == "Offline, saved \(expectedTime).")
    }

    @Test func `accessibilityValue returns no upcoming departures when live and empty`() throws {
        let bookmark = try makeTripBookmark()
        let row = BookmarkRowViewModel(bookmark: bookmark, arrivalDepartures: [], highlightedTripIDs: [])
        #expect(formatters.accessibilityValue(for: row) == "No upcoming departures")
    }

    @Test func `accessibilityValue announces the first offline drop-off as an arrival`() throws {
        let bookmark = try makeTripBookmark()
        let now = Date()
        let arrival = ScheduledDeparture(
            tripID: "terminal",
            routeID: "r1",
            tripHeadsign: "Downtown",
            route: nil,
            date: now.addingTimeInterval(330),
            isArrivalOnly: true
        )
        let row = BookmarkRowViewModel(
            bookmark: bookmark,
            arrivalDepartures: [],
            highlightedTripIDs: [],
            savedArrivalsDate: now,
            scheduledDepartures: [arrival]
        )

        let value = try #require(formatters.accessibilityValue(for: row))
        #expect(value.hasPrefix(Formatters.offlineTimetableText + ". scheduled to arrive in 5 minutes at "))
    }

    @Test func `accessibilityValue formats offline timetable with one and two following departures`() throws {
        let bookmark = try makeTripBookmark()
        let now = Date()
        let d1 = ScheduledDeparture(tripID: "t1", routeID: "r1", tripHeadsign: "Downtown", route: nil, date: now.addingTimeInterval(60))
        let d2 = ScheduledDeparture(tripID: "t2", routeID: "r1", tripHeadsign: "Downtown", route: nil, date: now.addingTimeInterval(600))
        let d3 = ScheduledDeparture(tripID: "t3", routeID: "r1", tripHeadsign: "Downtown", route: nil, date: now.addingTimeInterval(1200))

        let oneFollowingRow = BookmarkRowViewModel(
            bookmark: bookmark,
            arrivalDepartures: [],
            highlightedTripIDs: [],
            savedArrivalsDate: now,
            scheduledDepartures: [d1, d2]
        )
        let oneFollowingVal = try #require(formatters.accessibilityValue(for: oneFollowingRow))
        #expect(oneFollowingVal.hasPrefix(Formatters.offlineTimetableText + ". "))
        #expect(oneFollowingVal.contains("Following departure in "))

        let twoFollowingRow = BookmarkRowViewModel(
            bookmark: bookmark,
            arrivalDepartures: [],
            highlightedTripIDs: [],
            savedArrivalsDate: now,
            scheduledDepartures: [d1, d2, d3]
        )
        let twoFollowingVal = try #require(formatters.accessibilityValue(for: twoFollowingRow))
        #expect(twoFollowingVal.hasPrefix(Formatters.offlineTimetableText + ". "))
        #expect(twoFollowingVal.contains("Following two departures in "))
    }

    @Test(arguments: [
        (true, true, "Following two arrivals in "),
        (false, false, "Following two departures in "),
        (true, false, "Following arrival in "),
        (false, true, "Following departure in "),
    ])
    func `accessibilityValue formats following two arrival and departure combinations`(
        secondIsArrival: Bool,
        thirdIsArrival: Bool,
        expectedSnippet: String
    ) throws {
        let bookmark = try makeTripBookmark()
        let now = Date()
        let first = try makeArrivalDeparture(tripID: "t1", minutesFromNow: 3, isArrival: false, now: now)
        let second = try makeArrivalDeparture(tripID: "t2", minutesFromNow: 12, isArrival: secondIsArrival, now: now)
        let third = try makeArrivalDeparture(tripID: "t3", minutesFromNow: 24, isArrival: thirdIsArrival, now: now)

        let row = BookmarkRowViewModel(
            bookmark: bookmark,
            arrivalDepartures: [first, second, third],
            highlightedTripIDs: []
        )
        let value = try #require(formatters.accessibilityValue(for: row))
        #expect(value.contains(expectedSnippet))
    }

    @Test func `accessibilityValue appends spoken destination sentence and offline prefix`() throws {
        let bookmark = try makeTripBookmark(withDestination: true)
        let stopName = try #require(bookmark.destinationStopName)
        let now = Date()
        let dep = try makeArrivalDeparture(tripID: "t1", minutesFromNow: 4, now: now)
        let arrivalDate = now.addingTimeInterval(900)
        let arrival = DestinationArrival(arrivalDate: arrivalDate, scheduledArrivalDate: arrivalDate, isRealTime: true)

        let offlineRow = BookmarkRowViewModel(
            bookmark: bookmark,
            arrivalDepartures: [dep],
            highlightedTripIDs: [],
            savedArrivalsDate: now
        )
        let offlineValue = try #require(formatters.accessibilityValue(for: offlineRow))
        let savedTime = formatters.timeFormatter.string(from: now)
        #expect(offlineValue.hasPrefix("Offline, saved \(savedTime). "))

        let liveRow = BookmarkRowViewModel(
            bookmark: bookmark,
            arrivalDepartures: [dep],
            highlightedTripIDs: [],
            destinationLookup: { _ in .arrives(arrival) }
        )
        let liveValue = try #require(formatters.accessibilityValue(for: liveRow))
        let arrivalTime = formatters.timeFormatter.string(from: arrivalDate)
        #expect(liveValue.hasSuffix(" Arrives \(stopName) at \(arrivalTime)."))
    }
}

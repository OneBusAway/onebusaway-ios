//
//  NextDepartureComplicationTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
import SwiftUI
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
struct NextDepartureComplicationTests {

    private let upcomingNow = Date(timeIntervalSinceReferenceDate: Double(Int(Date.timeIntervalSinceReferenceDate)))

    private func seconds(from offset: TimeInterval) -> Int {
        Int(upcomingNow.addingTimeInterval(offset).timeIntervalSinceReferenceDate)
    }

    private func makeBookmark(
        id: UUID = UUID(),
        name: String = "Morning Commute",
        stopID: StopID = "stop_1",
        stopName: String = "4th Ave & Pike St",
        regionIdentifier: Int = 1,
        routeShortName: String? = "550",
        tripHeadsign: String? = "Bellevue",
        isTripBookmark: Bool = true,
        isFavorite: Bool = true
    ) -> NextDepartureComplicationBookmark {
        NextDepartureComplicationBookmark(
            id: id,
            name: name,
            stopID: stopID,
            stopName: stopName,
            regionIdentifier: regionIdentifier,
            routeShortName: routeShortName,
            tripHeadsign: tripHeadsign,
            isTripBookmark: isTripBookmark,
            isFavorite: isFavorite
        )
    }

    private func makeDeparture(
        inSeconds offset: TimeInterval,
        predicted: Bool = true,
        tripID: String = "trip_1"
    ) throws -> ArrivalDeparture {
        let target = seconds(from: offset)
        return try Fixtures.arrivalDeparture(
            predicted: predicted,
            scheduledArrival: target,
            predictedArrival: predicted ? target : nil,
            scheduledDeparture: target,
            predictedDeparture: predicted ? target : nil,
            tripID: tripID
        )
    }

    private func makeArrivalDeparture(
        scheduledArrivalOffset: TimeInterval,
        scheduledDepartureOffset: TimeInterval,
        departureEnabled: Bool = true,
        stopSequence: Int = 5,
        tripID: String = "trip_1"
    ) throws -> ArrivalDeparture {
        let arrivalSec = seconds(from: scheduledArrivalOffset)
        let departureSec = seconds(from: scheduledDepartureOffset)
        let dictionary: [String: Any] = [
            "arrivalEnabled": true,
            "blockTripSequence": 1,
            "departureEnabled": departureEnabled,
            "distanceFromStop": 100.0,
            "lastUpdateTime": arrivalSec,
            "numberOfStopsAway": 1,
            "predicted": false,
            "routeId": "route_1",
            "scheduledArrivalTime": arrivalSec,
            "scheduledDepartureTime": departureSec,
            "serviceDate": arrivalSec,
            "situationIds": [],
            "status": "SCHEDULED",
            "stopId": "stop_1",
            "stopSequence": stopSequence,
            "tripId": tripID,
            "vehicleId": "vehicle_1"
        ]
        return try Fixtures.dictionaryToModel(type: ArrivalDeparture.self, dictionary: dictionary)
    }

    // MARK: - Accessory Family Limits

    @Test func `Accessory widget families request at most one bookmark`() {
        #expect(WidgetBookmarkFamily.accessoryCircular.maximumBookmarks == 1)
        #expect(WidgetBookmarkFamily.accessoryRectangular.maximumBookmarks == 1)
        #expect(WidgetBookmarkFamily.accessoryInline.maximumBookmarks == 1)
        #expect(WidgetBookmarkFamily.systemMedium.maximumBookmarks == 2)
        #expect(WidgetBookmarkFamily.systemLarge.maximumBookmarks == 7)
    }

    // MARK: - Empty & Fallback States

    @Test func `No bookmarks resolves to noBookmarks state`() {
        let state = NextDepartureComplication.resolve(
            bookmarks: [NextDepartureComplicationBookmark](),
            departuresByBookmark: [:],
            now: upcomingNow
        )

        #expect(state == .noBookmarks)
        #expect(state.bookmark == nil)
        #expect(state.departure == nil)
    }

    @Test func `Missing bookmark group resolves to missingGroup state`() {
        let state = NextDepartureComplication.resolve(
            bookmarks: [BookmarkSnapshot](),
            departuresByBookmark: [:],
            isMissingGroup: true,
            now: upcomingNow
        )

        #expect(state == .missingGroup)
        #expect(state.bookmark == nil)
        #expect(state.departure == nil)
    }

    @Test func `BookmarkSnapshot overload resolves upcoming departure`() throws {
        let snapshot = BookmarkSnapshot(
            name: "Commute",
            regionIdentifier: 1,
            stopID: "stop_1",
            stopName: "4th Ave & Pike St",
            isFavorite: true,
            routeShortName: "550",
            tripHeadsign: "Bellevue",
            routeID: "route_550"
        )
        let soonest = try makeDeparture(inSeconds: 6 * 60, tripID: "trip_snapshot")

        let state = NextDepartureComplication.resolve(
            bookmarks: [snapshot],
            departuresByBookmark: [snapshot.id: [soonest]],
            now: upcomingNow
        )

        let resolved = try #require(state.departure)
        #expect(resolved.departureDate == soonest.departureDate)
        #expect(resolved.routeShortName == "550")
        #expect(resolved.headsign == "Bellevue")
        #expect(state.bookmark?.id == snapshot.id)
    }

    @Test func `Missing departures entry resolves to unavailable state`() {
        let bookmark = makeBookmark()
        let state = NextDepartureComplication.resolve(
            bookmarks: [bookmark],
            departuresByBookmark: [:],
            now: upcomingNow
        )

        #expect(state == .unavailable(bookmark: bookmark))
        #expect(state.bookmark == bookmark)
        #expect(state.departure == nil)
    }

    @Test func `Empty departures list resolves to noDepartures state`() {
        let bookmark = makeBookmark()
        let state = NextDepartureComplication.resolve(
            bookmarks: [bookmark],
            departuresByBookmark: [bookmark.id: []],
            now: upcomingNow
        )

        #expect(state == .noDepartures(bookmark: bookmark))
        #expect(state.bookmark == bookmark)
        #expect(state.departure == nil)
    }

    @Test func `Past and exact-now departures are ignored and fall back to noDepartures`() throws {
        let bookmark = makeBookmark()
        let past = try makeDeparture(inSeconds: -120, tripID: "past")
        let atNow = try makeDeparture(inSeconds: 0, tripID: "now")

        let state = NextDepartureComplication.resolve(
            bookmarks: [bookmark],
            departuresByBookmark: [bookmark.id: [past, atNow]],
            now: upcomingNow
        )

        #expect(state == .noDepartures(bookmark: bookmark))
    }

    // MARK: - Next Departure Selection & Fallback Metadata

    @Test func `Soonest upcoming departure is selected regardless of input order`() throws {
        let bookmark = makeBookmark(routeShortName: "40", tripHeadsign: "Northgate")
        let past = try makeDeparture(inSeconds: -60, tripID: "past")
        let later = try makeDeparture(inSeconds: 20 * 60, tripID: "later")
        let soonest = try makeDeparture(inSeconds: 5 * 60, tripID: "soonest")

        let state = NextDepartureComplication.resolve(
            bookmarks: [bookmark],
            departuresByBookmark: [bookmark.id: [later, past, soonest]],
            now: upcomingNow
        )

        let resolved = try #require(state.departure)
        #expect(resolved.departureDate == soonest.arrivalDepartureDate)
        #expect(resolved.routeShortName == "40")
        #expect(resolved.headsign == "Northgate")
        #expect(resolved.isRealTime)
        #expect(resolved.stopName == "4th Ave & Pike St")
        #expect(resolved.minutesUntil(at: upcomingNow) == 5)
        #expect(!resolved.isArrivingNow(at: upcomingNow))
    }

    @Test func `Loaded REST arrival provides route badge, headsign, and color`() throws {
        let stopArrivals = try Fixtures.loadRESTAPIPayload(
            type: StopArrivals.self,
            fileName: "arrivals-and-departures-for-stop-1_10914.json"
        )
        let firstArrival = try #require(stopArrivals.arrivalsAndDepartures.first)
        let firstStop = try #require(firstArrival.stop)
        let referenceNow = firstArrival.arrivalDepartureDate.addingTimeInterval(-8 * 60)

        let bookmark = makeBookmark(
            name: "Campus Stop",
            stopID: firstArrival.stopID,
            stopName: firstStop.name,
            routeShortName: nil,
            tripHeadsign: nil,
            isTripBookmark: false
        )

        let state = NextDepartureComplication.resolve(
            bookmarks: [bookmark],
            departuresByBookmark: [bookmark.id: stopArrivals.arrivalsAndDepartures],
            now: referenceNow
        )

        let resolved = try #require(state.departure)
        #expect(!resolved.routeShortName.isEmpty)
        #expect(!resolved.headsign.isEmpty)
        #expect(resolved.routeShortName == firstArrival.routeShortName)
        #expect(resolved.headsign == (firstArrival.tripHeadsign ?? firstStop.name))
    }

    // MARK: - Countdown & Arriving Now

    @Test func `Countdown under sixty seconds reports arriving NOW`() {
        let departure = ComplicationDeparture(
            routeShortName: "10",
            headsign: "Downtown",
            departureDate: upcomingNow.addingTimeInterval(35),
            isRealTime: true,
            scheduleStatus: .onTime,
            stopName: "Pine St",
            bookmarkName: "10 to Downtown"
        )
        let expectedNow = Bundle.obaKitCore.localizedString(forKey: "stop_page.countdown.now", value: "NOW", table: nil)

        #expect(departure.minutesUntil(at: upcomingNow) == 0)
        #expect(departure.isArrivingNow(at: upcomingNow))
        #expect(departure.shortCountdownText(at: upcomingNow) == expectedNow)
    }

    @Test func `Countdown multiple minutes out formats compact minute snapshot`() {
        let departure = ComplicationDeparture(
            routeShortName: "C Line",
            headsign: "South Lake Union",
            departureDate: upcomingNow.addingTimeInterval(8 * 60 + 30),
            isRealTime: true,
            scheduleStatus: .delayed,
            stopName: "3rd Ave",
            bookmarkName: "C Line"
        )
        let shortFmt = Bundle.obaKitCore.localizedString(forKey: "formatters.short_time_fmt", value: "%dm", table: nil)
        let expectedLocalizedShort = String(format: shortFmt, 8)

        #expect(departure.minutesUntil(at: upcomingNow) == 8)
        #expect(!departure.isArrivingNow(at: upcomingNow))
        #expect(departure.shortCountdownText(at: upcomingNow) == expectedLocalizedShort)
    }

    // MARK: - Offline Timetable Fallback

    @Test func `Offline fallback shows next scheduled departure when saved live departures run out`() throws {
        let bookmark = makeBookmark(routeShortName: "44", tripHeadsign: "Ballard")
        let expired = try makeDeparture(inSeconds: -60, tripID: "expired")
        let scheduledLater = ScheduledDeparture(
            tripID: "sched_later",
            routeID: "route_44",
            tripHeadsign: "University Station",
            route: nil,
            date: upcomingNow.addingTimeInterval(25 * 60)
        )
        let scheduledSoon = ScheduledDeparture(
            tripID: "sched_soon",
            routeID: "route_44",
            tripHeadsign: "Montlake",
            route: nil,
            date: upcomingNow.addingTimeInterval(12 * 60)
        )

        let state = NextDepartureComplication.resolve(
            bookmarks: [bookmark],
            departuresByBookmark: [bookmark.id: [expired]],
            scheduledDeparturesByBookmark: [bookmark.id: [scheduledLater, scheduledSoon]],
            now: upcomingNow
        )

        let resolved = try #require(state.departure)
        #expect(resolved.departureDate == scheduledSoon.date)
        #expect(resolved.routeShortName == "44")
        #expect(resolved.headsign == "Montlake")
        #expect(!resolved.isRealTime)
        #expect(resolved.scheduleStatus == .unknown)
    }

    @Test func `Offline empty scheduled departures entry resolves to unavailable instead of noDepartures`() {
        let bookmark = makeBookmark()

        let state = NextDepartureComplication.resolve(
            bookmarks: [bookmark],
            departuresByBookmark: [bookmark.id: []],
            scheduledDeparturesByBookmark: [bookmark.id: []],
            now: upcomingNow
        )

        #expect(state == .unavailable(bookmark: bookmark))
    }

    @Test func `Offline saved live departure keeps clock symbol instead of real-time waves`() {
        #expect(ComplicationPresentation.statusSymbolName(isRealTime: true, isOffline: false) == "dot.radiowaves.up.forward")
        #expect(ComplicationPresentation.statusSymbolName(isRealTime: true, isOffline: true) == "clock")
        #expect(ComplicationPresentation.statusSymbolName(isRealTime: false, isOffline: false) == "clock")
        #expect(ComplicationPresentation.statusSymbolName(isRealTime: false, isOffline: true) == "clock")
    }

    @Test func `Planned boardable departure dates include timetable departures after saved cutoff`() throws {
        let bookmark = makeBookmark()
        let savedSoon = try makeDeparture(inSeconds: 5 * 60, tripID: "saved_5")
        let arrivalOnly = try makeArrivalDeparture(
            scheduledArrivalOffset: 8 * 60,
            scheduledDepartureOffset: 8 * 60,
            departureEnabled: false,
            tripID: "arrival_only"
        )
        let schedBeforeCutoff = ScheduledDeparture(
            tripID: "sched_3",
            routeID: "route_1",
            tripHeadsign: "Downtown",
            route: nil,
            date: upcomingNow.addingTimeInterval(3 * 60)
        )
        let schedAfterCutoff = ScheduledDeparture(
            tripID: "sched_15",
            routeID: "route_1",
            tripHeadsign: "Downtown",
            route: nil,
            date: upcomingNow.addingTimeInterval(15 * 60)
        )

        let dates = WidgetTimelinePlanner.plannedBoardableDepartureDates(
            departures: [bookmark.id: [savedSoon, arrivalOnly]],
            scheduledDepartures: [bookmark.id: [schedBeforeCutoff, schedAfterCutoff]],
            after: upcomingNow
        )

        #expect(dates == [savedSoon.departureDate, schedAfterCutoff.date])
    }

    // MARK: - Inline Presentation

    @Test func `Inline departure text renders route, ticking countdown, and headsign`() {
        let departure = ComplicationDeparture(
            routeShortName: "550",
            headsign: "Bellevue",
            departureDate: upcomingNow.addingTimeInterval(7 * 60 + 20),
            isRealTime: true,
            scheduleStatus: .onTime,
            stopName: "4th Ave & Pike St",
            bookmarkName: "Morning Commute"
        )
        let enUS = Locale(identifier: "en_US")
        let parts = ComplicationPresentation.inlineDepartureParts(
            for: departure,
            at: upcomingNow,
            locale: enUS
        )

        #expect(parts.routeShortName == "550")
        #expect(parts.countdown == "7m")
        #expect(parts.headsign == "Bellevue")
        #expect(parts.combinedText == "550 · 7m · Bellevue")

        let snapshot = ComplicationPresentation.inlineDepartureSnapshot(
            for: departure,
            at: upcomingNow,
            locale: enUS
        )
        #expect(snapshot == parts.combinedText)
    }

    @Test func `Reduced luminance and arriving now use static snapshot without ticking format`() {
        let enUS = Locale(identifier: "en_US")
        let departure = ComplicationDeparture(
            routeShortName: "550",
            headsign: "Bellevue",
            departureDate: upcomingNow.addingTimeInterval(8 * 60),
            isRealTime: true,
            scheduleStatus: .onTime,
            stopName: "4th Ave & Pike St",
            bookmarkName: "Morning Commute"
        )

        // Under reduced luminance, countdownText produces a static snapshot (preventing "–m" dash placeholder)
        let reducedLuminanceText = ComplicationPresentation.countdownText(
            for: departure,
            at: upcomingNow,
            locale: enUS,
            isLuminanceReduced: true
        )
        #expect(reducedLuminanceText == Text(verbatim: "8m"))

        // When arriving now, countdownText returns NOW snapshot regardless of luminance
        let nowDeparture = ComplicationDeparture(
            routeShortName: "550",
            headsign: "Bellevue",
            departureDate: upcomingNow.addingTimeInterval(30),
            isRealTime: true,
            scheduleStatus: .onTime,
            stopName: "4th Ave & Pike St",
            bookmarkName: "Morning Commute"
        )
        let arrivingNowText = ComplicationPresentation.countdownText(
            for: nowDeparture,
            at: upcomingNow,
            locale: enUS,
            isLuminanceReduced: false
        )
        let expectedNow = Bundle.obaKitCore.localizedString(forKey: "stop_page.countdown.now", value: "NOW", table: nil)
        #expect(arrivingNowText == Text(verbatim: expectedNow))

        // When reduced luminance is enabled on inlineDepartureText, it returns static snapshot
        let reducedInline = ComplicationPresentation.inlineDepartureText(
            for: departure,
            at: upcomingNow,
            locale: enUS,
            isLuminanceReduced: true
        )
        #expect(reducedInline == Text(verbatim: "550 · 8m · Bellevue"))
    }

    // MARK: - Timeline Boundary Progression

    @Test func `Complication advances cleanly across single-bookmark planner boundaries including NOW`() throws {
        let bookmark = makeBookmark(routeShortName: "8", tripHeadsign: "Seattle Center")
        let first = try makeDeparture(inSeconds: 8 * 60, tripID: "trip_8")
        let second = try makeDeparture(inSeconds: 20 * 60, tripID: "trip_20")
        let departures = [first, second]
        let expectedNow = Bundle.obaKitCore.localizedString(forKey: "stop_page.countdown.now", value: "NOW", table: nil)

        let plan = WidgetTimelinePlanner.singleBookmarkComplication().plan(
            departureDates: departures.map(\.departureDate),
            now: upcomingNow
        )

        let firstNow = first.departureDate.addingTimeInterval(-59)
        let secondNow = second.departureDate.addingTimeInterval(-59)
        #expect(plan.entryDates == [
            upcomingNow,
            first.departureDate.addingTimeInterval(-5 * 60),
            firstNow,
            first.departureDate,
            second.departureDate.addingTimeInterval(-5 * 60),
            secondNow,
            second.departureDate
        ])

        let entry0State = NextDepartureComplication.resolve(
            bookmarks: [bookmark],
            departuresByBookmark: [bookmark.id: WidgetTimelinePlanner.boardableDepartures(departures, visibleAt: upcomingNow)],
            now: upcomingNow
        )
        let entry0Departure = try #require(entry0State.departure)
        #expect(entry0Departure.departureDate == first.departureDate)
        #expect(!entry0Departure.isArrivingNow(at: upcomingNow))

        let nowEntryState = NextDepartureComplication.resolve(
            bookmarks: [bookmark],
            departuresByBookmark: [bookmark.id: WidgetTimelinePlanner.boardableDepartures(departures, visibleAt: firstNow)],
            now: firstNow
        )
        let nowDeparture = try #require(nowEntryState.departure)
        #expect(nowDeparture.departureDate == first.departureDate)
        #expect(nowDeparture.isArrivingNow(at: firstNow))
        #expect(nowDeparture.shortCountdownText(at: firstNow) == expectedNow)

        let entry2State = NextDepartureComplication.resolve(
            bookmarks: [bookmark],
            departuresByBookmark: [bookmark.id: WidgetTimelinePlanner.boardableDepartures(departures, visibleAt: first.departureDate)],
            now: first.departureDate
        )
        #expect(entry2State.departure?.departureDate == second.departureDate)

        let finalState = NextDepartureComplication.resolve(
            bookmarks: [bookmark],
            departuresByBookmark: [bookmark.id: WidgetTimelinePlanner.boardableDepartures(departures, visibleAt: second.departureDate)],
            now: second.departureDate
        )
        #expect(finalState == .noDepartures(bookmark: bookmark))
    }

    // MARK: - Boardable Vehicles, Layovers, Zero Spacing & Accessibility

    @Test func `Arrival-only vehicles are ignored and layover stops use departure timestamp`() throws {
        let bookmark = makeBookmark(routeShortName: "40", tripHeadsign: "Northgate")
        let arrivalOnly = try makeArrivalDeparture(
            scheduledArrivalOffset: 2 * 60,
            scheduledDepartureOffset: 2 * 60,
            departureEnabled: false,
            tripID: "arrival_only"
        )
        let layover = try makeArrivalDeparture(
            scheduledArrivalOffset: -60,
            scheduledDepartureOffset: 4 * 60,
            departureEnabled: true,
            stopSequence: 5,
            tripID: "layover"
        )

        let state = NextDepartureComplication.resolve(
            bookmarks: [bookmark],
            departuresByBookmark: [bookmark.id: [arrivalOnly, layover]],
            now: upcomingNow
        )

        let resolved = try #require(state.departure)
        #expect(resolved.departureDate == layover.departureDate)
        #expect(resolved.minutesUntil(at: upcomingNow) == 4)

        let visible = WidgetTimelinePlanner.boardableDepartures([arrivalOnly, layover], visibleAt: upcomingNow)
        #expect(visible.map(\.tripID) == ["layover"])
    }

    @Test func `Single-bookmark complication planner emits zero-spaced entries for all departures within 30 minutes`() {
        // 14 departures spaced 2 minutes apart inside the 30-minute reload window.
        let departureDates = (1...14).map { upcomingNow.addingTimeInterval(Double($0) * 2 * 60) }
        let plan = WidgetTimelinePlanner.singleBookmarkComplication().plan(departureDates: departureDates, now: upcomingNow)

        let expectedBoundaries = departureDates.flatMap { [$0.addingTimeInterval(-59), $0] }
        #expect(plan.entryDates == [upcomingNow] + expectedBoundaries)
        #expect(plan.reloadDate == upcomingNow.addingTimeInterval(30 * 60))
    }

    @Test func `Departure accessibility label renders formatted departure details`() {
        let departureDate = upcomingNow.addingTimeInterval(6 * 60)
        let formatters = Formatters(
            locale: Locale(identifier: "en_US"),
            calendar: Calendar(identifier: .gregorian),
            themeColors: ThemeColors.shared
        )
        let departure = ComplicationDeparture(
            routeShortName: "550",
            headsign: "Bellevue",
            departureDate: departureDate,
            isRealTime: true,
            scheduleStatus: .onTime,
            stopName: "4th Ave & Pike St",
            bookmarkName: "Morning Commute"
        )

        let parts = ComplicationPresentation.departureAccessibilityParts(
            for: departure,
            formatters: formatters,
            at: upcomingNow,
            locale: Locale(identifier: "en_US")
        )

        #expect(parts.routeLabel.contains("550"))
        #expect(parts.routeLabel.contains("Bellevue"))
        #expect(parts.countdown.contains("6 minutes"))
        #expect(parts.stopName == "4th Ave & Pike St")
        #expect(parts.combinedText.contains("550"))
        #expect(parts.combinedText.contains("6 minutes"))

        let snapshot = ComplicationPresentation.departureAccessibilitySnapshot(
            for: departure,
            formatters: formatters,
            at: upcomingNow,
            locale: Locale(identifier: "en_US")
        )

        #expect(snapshot == parts.combinedText)
    }

    // One composite preview keeps the reviewer screenshot's standard, NOW,
    // and reduced-luminance states together for visual comparison.
    // swiftlint:disable function_body_length
    @Test @MainActor
    func `Render complication snapshots for Lock Screen and Always-On`() throws {
        let departure = ComplicationDeparture(
            routeShortName: "550",
            headsign: "Bellevue",
            departureDate: upcomingNow.addingTimeInterval(8 * 60),
            isRealTime: true,
            scheduleStatus: .onTime,
            stopName: "4th Ave & Pike St",
            bookmarkName: "Morning Commute"
        )
        let formatters = Formatters(
            locale: Locale(identifier: "en_US"),
            calendar: Calendar(identifier: .gregorian),
            themeColors: ThemeColors.shared
        )

        let nowDeparture = ComplicationDeparture(
            routeShortName: "550",
            headsign: "Bellevue",
            departureDate: upcomingNow.addingTimeInterval(30),
            isRealTime: true,
            scheduleStatus: .onTime,
            stopName: "4th Ave & Pike St",
            bookmarkName: "Morning Commute"
        )

        let standardSection = VStack(alignment: .leading, spacing: 16) {
            Text("Lock Screen Accessory Widgets").font(.headline).foregroundStyle(.white)

            Text("Standard Luminance (8m away)").font(.subheadline).foregroundStyle(.secondary)
            HStack(spacing: 20) {
                ZStack {
                    Circle().fill(Color.gray.opacity(0.3)).frame(width: 60, height: 60)
                    ComplicationCircularDepartureContent(departure: departure, referenceDate: upcomingNow, formatters: formatters, isFullColor: false)
                }
                ComplicationRectangularDepartureContent(departure: departure, referenceDate: upcomingNow, formatters: formatters, isFullColor: false)
                    .frame(width: 160)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.gray.opacity(0.3)))
            }
            HStack {
                ComplicationPresentation.inlineDepartureText(for: departure, at: upcomingNow, locale: Locale(identifier: "en_US"))
                    .foregroundStyle(.white)
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.gray.opacity(0.3)))

            Divider().background(Color.gray)

            Text("Arriving Under 1 Minute (NOW)").font(.subheadline).foregroundStyle(.secondary)
            HStack(spacing: 20) {
                ZStack {
                    Circle().fill(Color.gray.opacity(0.3)).frame(width: 60, height: 60)
                    ComplicationCircularDepartureContent(departure: nowDeparture, referenceDate: upcomingNow, formatters: formatters, isFullColor: false)
                }
                ComplicationRectangularDepartureContent(departure: nowDeparture, referenceDate: upcomingNow, formatters: formatters, isFullColor: false)
                    .frame(width: 160)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.gray.opacity(0.3)))
            }
            HStack {
                ComplicationPresentation.inlineDepartureText(for: nowDeparture, at: upcomingNow, locale: Locale(identifier: "en_US"))
                    .foregroundStyle(.white)
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.gray.opacity(0.3)))
        }

        let dimSection = VStack(alignment: .leading, spacing: 16) {
            Text("Always-On (Reduced Luminance)").font(.subheadline).foregroundStyle(.secondary)
            HStack(spacing: 20) {
                ZStack {
                    Circle().fill(Color.gray.opacity(0.2)).frame(width: 60, height: 60)
                    ComplicationCircularDepartureContent(departure: departure, referenceDate: upcomingNow, formatters: formatters, isFullColor: false)
                }
                ComplicationRectangularDepartureContent(departure: departure, referenceDate: upcomingNow, formatters: formatters, isFullColor: false)
                    .frame(width: 160)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.gray.opacity(0.2)))
            }
            .foregroundStyle(.gray)
            .environment(\.isLuminanceReduced, true)

            HStack {
                ComplicationPresentation.inlineDepartureText(
                    for: departure,
                    at: upcomingNow,
                    locale: Locale(identifier: "en_US"),
                    isLuminanceReduced: true
                )
                .foregroundStyle(.gray)
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.gray.opacity(0.2)))
        }

        let previewView = VStack(alignment: .leading, spacing: 16) {
            standardSection
            Divider().background(Color.gray)
            dimSection
        }
        .padding(20)
        .background(Color.black)
        .environment(\.colorScheme, .dark)

        let standardView = standardSection
            .padding(20)
            .background(Color.black)
            .environment(\.colorScheme, .dark)

        let dimView = dimSection
            .padding(20)
            .background(Color.black)
            .environment(\.colorScheme, .dark)

        let renderView = { (view: AnyView) throws -> Data in
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2.0
            let uiImage = try #require(renderer.uiImage)
            let data = try #require(uiImage.pngData())
            #expect(uiImage.size.width > 0)
            #expect(uiImage.size.height > 0)
            return data
        }

        let allData = try renderView(AnyView(previewView))
        let standardData = try renderView(AnyView(standardView))
        let dimData = try renderView(AnyView(dimView))

        let tempDir = FileManager.default.temporaryDirectory
        let outputURL = ProcessInfo.processInfo.environment["OBA_COMPLICATION_PREVIEW_OUTPUT"]
            .map { URL(fileURLWithPath: $0) }
            ?? tempDir.appendingPathComponent("complication_preview_all.png")
        try allData.write(to: outputURL)
        #expect(FileManager.default.fileExists(atPath: outputURL.path))

        let standardURL = tempDir.appendingPathComponent("lockscreen_complications_standard.png")
        try standardData.write(to: standardURL)
        #expect(FileManager.default.fileExists(atPath: standardURL.path))

        let dimURL = tempDir.appendingPathComponent("lockscreen_complications_dim.png")
        try dimData.write(to: dimURL)
        #expect(FileManager.default.fileExists(atPath: dimURL.path))
    }
    // swiftlint:enable function_body_length
}

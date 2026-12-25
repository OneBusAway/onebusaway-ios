//
//  NearbyStopsWidgetTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import Testing
@testable import OBAKitCore

@Suite struct NearbyStopsWidgetContentTests {
    /// Years from the clock the tests run on, so anything worked out from
    /// `Date()` rather than the entry's date can't pass by coincidence.
    private let entryDate = Date(timeIntervalSinceReferenceDate: 900_000_000)

    private let formatters = Formatters(
        locale: Locale(identifier: "en_US"),
        calendar: Calendar(identifier: .gregorian),
        themeColors: ThemeColors()
    )

    private let near = NearbyStopsWidgetStop(id: "1_100", name: "Pine St & 3rd Ave")
    private let middle = NearbyStopsWidgetStop(id: "1_200", name: "Pike St & 4th Ave")
    private let far = NearbyStopsWidgetStop(id: "1_300", name: "Union St & 5th Ave")

    /// A departure `offset` seconds after the entry, `late` seconds behind its schedule.
    private func departure(in offset: Int, route: String = "route_1", late: Int = 0, realTime: Bool = true) throws -> ArrivalDeparture {
        let predicted = Int(entryDate.timeIntervalSinceReferenceDate) + offset
        return try Fixtures.arrivalDeparture(
            predicted: realTime,
            scheduledArrival: predicted - late,
            predictedArrival: realTime ? predicted : nil,
            scheduledDeparture: predicted - late,
            predictedDeparture: realTime ? predicted : nil,
            routeID: route,
            tripID: "trip_\(route)_\(offset)"
        )
    }

    private func loaded(
        _ stops: [NearbyStopsWidgetStop],
        _ arrivals: [StopID: [ArrivalDeparture]],
        savedAt: Date? = nil,
        locatedAgo: TimeInterval = 60,
        isApproximate: Bool = false
    ) -> NearbyStopsWidgetState {
        .loaded(NearbyStopsWidgetData(
            regionID: 1,
            stops: stops,
            arrivals: arrivals,
            loadedAt: entryDate,
            savedAt: savedAt,
            locatedAt: entryDate.addingTimeInterval(-locatedAgo),
            isApproximate: isApproximate
        ))
    }

    private func content(_ state: NearbyStopsWidgetState, stops: Int = 1, departures: Int = 3, at date: Date? = nil) -> NearbyStopsWidgetContent {
        NearbyStopsWidgetContent(state: state, maximumStops: stops, departuresPerStop: departures, at: date ?? entryDate, formatters: formatters)
    }

    private func shown(_ content: NearbyStopsWidgetContent) -> [NearbyStopsWidgetContent.StopDepartures] {
        guard case .stops(let stops) = content.body else { return [] }
        return stops
    }

    private func message(_ content: NearbyStopsWidgetContent) -> String? {
        guard case .message(let message) = content.body else { return nil }
        return message
    }

    private func offsets(_ stop: NearbyStopsWidgetContent.StopDepartures?) -> [TimeInterval] {
        (stop?.departures ?? []).map { $0.departure.date.timeIntervalSince(entryDate) }
    }

    // MARK: - Which stops and departures

    @Test func `The small widget shows the nearest stop that has departures coming`() throws {
        let state = try loaded([near, middle, far], [
            near.id: [departure(in: -120)],
            middle.id: [departure(in: 600), departure(in: 300, route: "route_2")],
            far.id: [departure(in: 60)]
        ])

        let stops = shown(content(state))

        #expect(stops.map(\.id) == [middle.id])
        #expect(stops.first?.name == middle.name)
        #expect(offsets(stops.first) == [300, 600])
    }

    /// Home's Nearby rule: a frequent route doesn't fill the stop.
    @Test func `A stop lists the next departure of each route, soonest first, up to the limit`() throws {
        let state = try loaded([near], [near.id: [
            departure(in: 900, route: "route_3"),
            departure(in: 300),
            departure(in: 600),
            departure(in: 1200, route: "route_2"),
            departure(in: 1500, route: "route_4")
        ]])

        #expect(offsets(shown(content(state)).first) == [300, 900, 1200])
        #expect(offsets(shown(content(state, departures: 2)).first) == [300, 900])
    }

    @Test func `The medium widget shows the two nearest stops with departures, nearest first`() throws {
        let state = try loaded([near, middle, far], [
            near.id: [departure(in: 900), departure(in: 1200, route: "route_2"), departure(in: 1500, route: "route_3")],
            middle.id: [],
            far.id: [departure(in: 60)]
        ])

        let stops = shown(content(state, stops: 2, departures: NearbyDepartures.perStopLimit))

        #expect(stops.map(\.id) == [near.id, far.id])
        #expect(offsets(stops.first) == [900, 1200])
        #expect(offsets(stops.last) == [60])
    }

    /// WidgetKit draws entries ahead of time, and an entry dated at a
    /// departure exists to take that bus off the screen.
    @Test func `Departures are picked at the entry's date, strictly after it`() throws {
        let state = try loaded([near], [near.id: [departure(in: 0), departure(in: 300), departure(in: 600, route: "route_2")]])

        #expect(offsets(shown(content(state)).first) == [300, 600])
        #expect(offsets(shown(content(state, at: entryDate.addingTimeInterval(300))).first) == [600])
    }

    @Test func `Each departure says in words how it's running, and VoiceOver reads it with the route`() throws {
        let late = try departure(in: 600, late: 120)
        let scheduled = try departure(in: 900, route: "route_2", realTime: false)
        let state = loaded([near], [near.id: [late, scheduled]])

        let departures = try #require(shown(content(state)).first).departures

        #expect(departures.map(\.status) == [
            formatters.deviationLabel(for: late, now: entryDate),
            Strings.scheduledNotRealTime
        ])
        #expect(departures.first?.status.contains("2 min late") == true)
        for departure in departures {
            #expect(departure.departure.accessibilityLabel.contains(departure.status))
        }
    }

    // MARK: - Header

    @Test func `Live data says when it loaded`() throws {
        let shown = try content(loaded([near], [near.id: [departure(in: 300)]]))

        #expect(shown.header == WidgetStrings.lastUpdated(at: formatters.timeFormatter.string(from: entryDate)))
        #expect(shown.isStale == false)
    }

    @Test func `Saved arrivals say they are saved and when, never as if live`() throws {
        let savedAt = entryDate.addingTimeInterval(-1800)
        let shown = try content(loaded([near], [near.id: [departure(in: 300)]], savedAt: savedAt))

        #expect(shown.header == WidgetStrings.offlineSaved(at: formatters.timeFormatter.string(from: savedAt)))
        #expect(shown.isStale)
    }

    @Test func `Stops picked for an older location say when the rider was there`() throws {
        let recent = try content(loaded([near], [near.id: [departure(in: 300)]], locatedAgo: 4 * 60))
        let older = try content(loaded([near], [near.id: [departure(in: 300)]], locatedAgo: 20 * 60))

        #expect(recent.isStale == false)
        #expect(older.header == WidgetStrings.nearbyLocationFrom(formatters.timeFormatter.string(from: entryDate.addingTimeInterval(-20 * 60))))
        #expect(older.isStale)
    }

    @Test func `With Precise Location off, the header says the location is approximate, unless the data is old`() throws {
        let arrivals = try [near.id: [departure(in: 300)]]
        let live = content(loaded([near], arrivals, isApproximate: true))
        let older = content(loaded([near], arrivals, locatedAgo: 20 * 60, isApproximate: true))
        let offline = content(loaded([near], arrivals, savedAt: entryDate, isApproximate: true))
        let precise = content(loaded([near], arrivals))

        #expect(live.header == WidgetStrings.nearbyApproximateLocation)
        #expect(live.isApproximate && !live.isStale)
        for shown in [older, offline] {
            #expect(shown.header != WidgetStrings.nearbyApproximateLocation)
            #expect(shown.isStale && !shown.isApproximate)
        }
        #expect(!precise.isApproximate)
    }

    // MARK: - Timeline

    private func plannedOffsets(_ state: NearbyStopsWidgetState, stops: Int) -> [TimeInterval] {
        state.departureDates(maximumStops: stops).map { $0.timeIntervalSince(entryDate) }.sorted()
    }

    /// The stop behind takes over once the shown one has run out, so its later
    /// departures do need entries.
    @Test func `The timeline is planned from the stops shown, not every stop fetched`() throws {
        let state = try loaded([near, middle, far], [
            near.id: [departure(in: 300), departure(in: 900)],
            middle.id: [departure(in: 600), departure(in: 1200)],
            far.id: [departure(in: 100), departure(in: 1000), departure(in: 1500)]
        ])

        #expect(plannedOffsets(state, stops: 1) == [300, 900, 1200, 1500])
        #expect(plannedOffsets(state, stops: 2) == [300, 600, 900, 1000, 1200, 1500])
    }

    @Test func `A nearer stop with nothing coming doesn't hold a place in the timeline`() throws {
        let state = try loaded([near, middle, far], [near.id: [departure(in: -120)], middle.id: [departure(in: 600)]])

        #expect(plannedOffsets(state, stops: 1).filter { $0 > 0 } == [600])
        #expect(NearbyStopsWidgetState.failed.departureDates(maximumStops: 1).isEmpty)
    }

    /// Every change on screen has an entry: at each planned date, and at no
    /// other departure, the stops or departures shown differ from just before.
    @Test(arguments: [1, 2]) func `Each planned departure changes what the widget shows`(maximumStops: Int) throws {
        let all = [300, 900, 600, 1200, 100, 1000, 1500]
        let state = try loaded([near, middle, far], [
            near.id: [departure(in: 300), departure(in: 900)],
            middle.id: [departure(in: 600), departure(in: 1200)],
            far.id: [departure(in: 100), departure(in: 1000), departure(in: 1500)]
        ])

        let changes = all.sorted().filter { offset in
            let date = entryDate.addingTimeInterval(TimeInterval(offset))
            let before = shown(content(state, stops: maximumStops, at: date.addingTimeInterval(-1)))
            let after = shown(content(state, stops: maximumStops, at: date))
            return before.map { offsets($0) } != after.map { offsets($0) }
        }

        #expect(plannedOffsets(state, stops: maximumStops) == changes.map(TimeInterval.init))
    }

    // MARK: - Messages

    @Test func `Each state without departures says why`() throws {
        #expect(message(content(.noRegion)) == Strings.noTransitRegion)
        #expect(message(content(.locationNotAllowed)) == WidgetStrings.nearbyLocationNotAllowed)
        #expect(message(content(.noLocation)) == Strings.locationUnavailable)
        #expect(message(content(.outsideRegion(regionName: "Puget Sound")))?.contains("Puget Sound") == true)
        #expect(message(content(.failed)) == WidgetStrings.tapForMoreInformation)
        #expect(content(.failed).header == nil)

        #expect(message(content(loaded([], [:]))) == WidgetStrings.nearbyNoStops)
        #expect(try message(content(loaded([near], [near.id: [departure(in: -60)]]))) == WidgetStrings.noDepartures(inNextMinutes: 60))
        #expect(message(content(loaded([near], [:]))) == WidgetStrings.tapForMoreInformation)
    }

    /// Saved arrivals can't say nothing is coming: more may have been added since.
    @Test func `Saved arrivals that have all left read as no data, not as nothing coming`() throws {
        let state = try loaded([near], [near.id: [departure(in: -60)]], savedAt: entryDate.addingTimeInterval(-600))

        #expect(message(content(state)) == WidgetStrings.tapForMoreInformation)
    }
}

@Suite struct NearbyStopsWidgetLocationTests {
    private let now = Date(timeIntervalSinceReferenceDate: 900_000_000)
    private let region = Fixtures.customMinneapolisRegion

    private func location(_ coordinate: CLLocationCoordinate2D, minutesAgo: Double) -> CLLocation {
        CLLocation(
            coordinate: coordinate,
            altitude: 0,
            horizontalAccuracy: 50,
            verticalAccuracy: -1,
            timestamp: now.addingTimeInterval(-minutesAgo * 60)
        )
    }

    private func inRegion(minutesAgo: Double = 1) -> CLLocation {
        location(CLLocationCoordinate2D(latitude: 44.9778, longitude: -93.2650), minutesAgo: minutesAgo)
    }

    private func saved(regionID: RegionIdentifier? = nil, minutesAgo: Double = 10) -> NearbyStopsWidgetSavedStops {
        NearbyStopsWidgetSavedStops(
            regionID: regionID ?? region.regionIdentifier,
            stops: [NearbyStopsWidgetStop(id: "1_100", name: "Nicollet Mall")],
            locatedAt: now.addingTimeInterval(-minutesAgo * 60)
        )
    }

    private func choose(authorized: Bool = true, fix: CLLocation?, saved: NearbyStopsWidgetSavedStops?) -> NearbyStopsWidgetLocation {
        NearbyStopsWidgetLocation.choose(isAuthorized: authorized, fix: fix, saved: saved, region: region, now: now)
    }

    @Test func `Taking location away shows that, not the stops saved before`() {
        #expect(choose(authorized: false, fix: inRegion(), saved: saved()) == .notAllowed)
        #expect(choose(authorized: false, fix: nil, saved: saved()) == .notAllowed)
    }

    @Test func `A recent location in the region is used, ahead of saved stops`() {
        let fix = inRegion()

        #expect(choose(fix: fix, saved: saved()) == .fix(fix))
    }

    @Test func `A recent location outside the region says so`() {
        let seattle = location(CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321), minutesAgo: 1)

        #expect(choose(fix: seattle, saved: saved()) == .outsideRegion)
    }

    @Test func `Without a location, stops saved recently in this region stand in`() {
        let recent = saved()

        #expect(choose(fix: nil, saved: recent) == .saved(recent))
        #expect(choose(fix: inRegion(minutesAgo: 61), saved: recent) == .saved(recent))
    }

    @Test func `Stops saved in another region are never shown after a region switch`() {
        #expect(choose(fix: nil, saved: saved(regionID: region.regionIdentifier + 1)) == .noLocation)
    }

    @Test func `A location or saved stops over an hour old are not where the rider is`() {
        #expect(choose(fix: inRegion(minutesAgo: 61), saved: saved(minutesAgo: 61)) == .noLocation)
        #expect(choose(fix: nil, saved: nil) == .noLocation)
    }

    /// Only the region, the stops and the time: never where the rider was.
    @Test func `Saved stops keep no coordinate, and each save replaces the last`() throws {
        let suiteName = "NearbyStopsWidgetLocationTests.\(UUID().uuidString)"
        let userDefaults = try #require(UserDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        saved(minutesAgo: 30).save(to: userDefaults)
        let latest = saved(minutesAgo: 5)
        latest.save(to: userDefaults)

        #expect(NearbyStopsWidgetSavedStops.load(from: userDefaults) == latest)
        let data = try #require(userDefaults.data(forKey: NearbyStopsWidgetSavedStops.userDefaultsKey))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(json.keys) == ["regionID", "stops", "locatedAt"])
        let stops = try #require(json["stops"] as? [[String: Any]])
        #expect(stops.allSatisfy { Set($0.keys) == ["id", "name"] })
    }
}

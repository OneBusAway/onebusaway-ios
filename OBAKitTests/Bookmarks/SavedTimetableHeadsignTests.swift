//
//  SavedTimetableHeadsignTests.swift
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

/// Offline timetables for routes whose arrivals carry a stop's own headsign.
/// At stop 1_75403, route 72's arrivals say "University District", but its
/// timetable and trips say "University District Lake City". The fixtures are
/// the server's real responses for the stop, fetched together.
@Suite(.serialized)
final class SavedTimetableHeadsignTests: OBATestCase {

    private let arrivalsFixture = "arrivals-and-departures-for-stop-1_75403-route-72.json"
    private let scheduleFixture = "schedule-for-stop_1_75403-route-72.json"

    private var directory: URL!
    private var store: SavedArrivalsStore!

    override init() async throws {
        try await super.init()
        directory = FileManager.default.temporaryDirectory.appending(path: "SavedTimetableHeadsignTests-\(UUID().uuidString)")
        store = SavedArrivalsStore(directory: directory)
    }

    isolated deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    @MainActor
    private final class Delegate: NSObject, BookmarkDataDelegate {
        func dataLoaderDidUpdate(_ dataLoader: BookmarkDataLoader) {}
    }

    /// `body` with every epoch time in it moved by `shift` milliseconds.
    private func shifted(_ body: Data, by milliseconds: Int64) throws -> Data {
        func shift(_ value: Any) -> Any {
            switch value {
            case let dictionary as [String: Any]: return dictionary.mapValues(shift)
            case let array as [Any]: return array.map(shift)
            case let number as NSNumber where number.int64Value > 1_000_000_000_000: return number.int64Value + milliseconds
            default: return value
            }
        }
        return try JSONSerialization.data(withJSONObject: shift(try JSONSerialization.jsonObject(with: body)))
    }

    /// Saves stop 1_75403's arrivals and timetable, shifted so the latest
    /// saved departure is `lastDepartureOffset` seconds from `now`, and
    /// bookmarks the trip on `routeShortName`.
    private func saveOfflineFixtures(
        forRoute routeShortName: String,
        regionID: Int,
        now: Date = Date(),
        arrivalsAge: TimeInterval = 0,
        lastDepartureOffset: TimeInterval = -600
    ) throws -> (bookmark: Bookmark, timetable: [ScheduledDeparture]) {
        let arrivals = try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: arrivalsFixture).arrivalsAndDepartures
        let lastDeparture = try #require(arrivals.map { max($0.scheduledDeparture, $0.predictedDeparture ?? $0.scheduledDeparture) }.max())
        let shift = Int64(now.addingTimeInterval(lastDepartureOffset).timeIntervalSince(lastDeparture) * 1000)
        let arrivalsBody = try shifted(Fixtures.loadData(file: arrivalsFixture), by: shift)
        let scheduleBody = try shifted(Fixtures.loadData(file: scheduleFixture), by: shift)

        let arrivalDeparture = try #require(arrivals.first { $0.routeShortName == routeShortName })
        let bookmark = try #require(Bookmark(name: routeShortName, regionIdentifier: pugetSoundRegionIdentifier, arrivalDeparture: arrivalDeparture))

        store.save(arrivalsBody, stopID: bookmark.stopID, regionID: regionID, savedAt: now.addingTimeInterval(-arrivalsAge))
        store.save(scheduleBody, kind: .schedule, stopID: bookmark.stopID, regionID: regionID, savedAt: now)

        let timetable = try buildRESTService().decodeKeptBody(ScheduleForStop.self, from: scheduleBody).entry.scheduledDepartures
        return (bookmark, timetable)
    }

    /// Offline at stop 1_75403, with its arrivals and timetable saved and moved
    /// in time so every saved departure left 10 minutes ago: the timetable
    /// departures each route's bookmark gets.
    @MainActor
    private func offlineTimetable(forRoute routeShortName: String) async throws -> (key: TripBookmarkKey, departures: [ScheduledDeparture], timetable: [ScheduledDeparture]) {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
        let regionID = try #require(application.apiService?.regionIdentifier)

        let (bookmark, timetable) = try saveOfflineFixtures(forRoute: routeShortName, regionID: regionID)
        application.userDataStore.add(bookmark, to: nil)
        let key = try #require(TripBookmarkKey(bookmark: bookmark))

        dataLoader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: URLError(.notConnectedToInternet)) { request in
            request.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false
        })

        let loader = BookmarkDataLoader(application: application, delegate: Delegate(), bookmarkProvider: { [bookmark] }, autoRefreshes: false, savedArrivals: store)
        await loader.loadDataAndWait()
        #expect(loader.dataForKey(key).isEmpty)

        return (key, loader.scheduledDepartures(for: key), timetable)
    }

    private func offlineService() -> RESTAPIService {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: URLError(.notConnectedToInternet)) { _ in true })
        return buildRESTService(dataLoader: dataLoader)
    }

    @Test @MainActor
    func `Offline, a route with the stop's own headsign still gets its timetable`() async throws {
        let (key, departures, timetable) = try await offlineTimetable(forRoute: "72")
        #expect(key.tripHeadsign == "University District")

        let expected = timetable.filter { $0.routeID == key.routeID && $0.minutes >= 0 }
        #expect(expected.isEmpty == false)
        #expect(expected.allSatisfy { $0.tripHeadsign == "University District Lake City" })
        #expect(departures.map(\.tripID) == expected.map(\.tripID))
    }

    @Test @MainActor
    func `Offline, a route whose headsigns agree keeps only its own timetable`() async throws {
        let (key, departures, timetable) = try await offlineTimetable(forRoute: "67")

        let expected = timetable.filter { $0.routeID == key.routeID && $0.minutes >= 0 }
        #expect(expected.isEmpty == false)
        #expect(departures.map(\.tripID) == expected.map(\.tripID))
    }

    @Test func `A saved timetable can match its explicit stop headsign without saved arrivals`() async throws {
        let original = try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: arrivalsFixture)
        let arrival = try #require(original.arrivalsAndDepartures.first { $0.routeShortName == "72" })
        let bookmark = try #require(Bookmark(name: "72", regionIdentifier: pugetSoundRegionIdentifier, arrivalDeparture: arrival))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let nowMillis = Int64(now.timeIntervalSince1970 * 1000)

        func route(_ routeID: RouteID, visits: [(String, String)]) -> [String: Any] {
            let stopTimes: [[String: Any]] = visits.map { tripID, headsign in
                [
                    "tripId": tripID, "serviceId": "weekday", "arrivalTime": nowMillis + 299_000,
                    "departureTime": nowMillis + 300_000, "arrivalEnabled": true,
                    "departureEnabled": true, "stopHeadsign": headsign
                ]
            }
            return ["routeId": routeID, "stopRouteDirectionSchedules": [[
                "tripHeadsign": "University District Lake City", "scheduleStopTimes": stopTimes
            ]]]
        }

        let body = try JSONSerialization.data(withJSONObject: [
            "version": 2, "code": 200, "text": "OK", "currentTime": nowMillis,
            "data": ["entry": ["date": nowMillis, "stopId": bookmark.stopID, "stopRouteSchedules": [
                route(arrival.routeID, visits: [("match", "University District"), ("other-direction", "Ballard")]),
                route("1_other", visits: [("other-route", "University District")])
            ]]]
        ])
        store.save(body, kind: .schedule, stopID: bookmark.stopID, regionID: pugetSoundRegionIdentifier, savedAt: now)

        let result = await BookmarkArrivalsLoader(savedArrivals: store, now: { now })
            .departuresByBookmarkKeepingSaved(for: [bookmark], using: offlineService())

        #expect(result.departures[bookmark.id]?.isEmpty == true)
        #expect(result.scheduledDepartures[bookmark.id]?.map(\.tripID) == ["match"])
    }

    @Test
    func `Offline, the widget gets the timetable for a route with the stop's own headsign`() async throws {
        let (bookmark, timetable) = try saveOfflineFixtures(forRoute: "72", regionID: pugetSoundRegionIdentifier)
        #expect(bookmark.tripHeadsign == "University District")

        let result = await BookmarkArrivalsLoader(savedArrivals: store)
            .departuresByBookmarkKeepingSaved(for: [bookmark], using: offlineService())

        let expected = timetable.filter { $0.routeID == bookmark.routeID && $0.minutes >= 0 }
        #expect(expected.isEmpty == false)
        #expect(try #require(result.scheduledDepartures[bookmark.id]).map(\.tripID) == expected.map(\.tripID))
    }

    @Test
    func `Offline, the watch gets the next timetable trip for a route with the stop's own headsign`() async throws {
        let (bookmark, timetable) = try saveOfflineFixtures(forRoute: "72", regionID: pugetSoundRegionIdentifier)
        let watchBookmark = WatchBookmark(bookmark: bookmark)

        var result = [UUID: WatchBookmarkDeparture]()
        for await departures in BookmarkArrivalsLoader(savedArrivals: store)
            .nextDeparturesByWatchBookmark(for: [watchBookmark], using: offlineService()) {
            result = departures
        }

        let expected = try #require(timetable.first { $0.routeID == bookmark.routeID && $0.date > Date() })
        let departure = try #require(result[watchBookmark.id])
        #expect(departure.arrival == nil)
        #expect(departure.scheduledDeparture?.tripID == expected.tripID)
    }

    @Test
    func `Offline, the watch keeps the timetable headsign link after saved arrivals expire`() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let (bookmark, timetable) = try saveOfflineFixtures(
            forRoute: "72",
            regionID: pugetSoundRegionIdentifier,
            now: now,
            arrivalsAge: 5 * 3600,
            lastDepartureOffset: 3600
        )
        let watchBookmark = WatchBookmark(bookmark: bookmark)
        let loader = BookmarkArrivalsLoader(
            savedArrivals: store,
            maxSavedArrivalsAge: SavedArrivalsStore.defaultMaxArrivalsAge,
            maxSavedScheduleAge: SavedArrivalsStore.defaultMaxScheduleAge,
            now: { now }
        )
        let expected = try #require(timetable.first { $0.routeID == bookmark.routeID && $0.date > now })
        #expect(expected.tripHeadsign != bookmark.tripHeadsign)
        let saved = try #require(store.load(stopID: bookmark.stopID, regionID: pugetSoundRegionIdentifier))
        let visits = try buildRESTService().decodeKeptBody(StopArrivals.self, from: saved.body).entry.arrivalsAndDepartures
        #expect(visits.contains { $0.routeID == bookmark.routeID && $0.tripHeadsign == bookmark.tripHeadsign && $0.arrivalDepartureDate > now })
        var result = [UUID: WatchBookmarkDeparture]()
        for await departures in loader.nextDeparturesByWatchBookmark(for: [watchBookmark], using: offlineService(), now: now) {
            result = departures
        }
        let departure = try #require(result[watchBookmark.id])
        #expect(departure.arrival == nil)
        #expect(departure.savedAt == now)
        #expect(departure.scheduledDeparture?.tripID == expected.tripID)
    }
}

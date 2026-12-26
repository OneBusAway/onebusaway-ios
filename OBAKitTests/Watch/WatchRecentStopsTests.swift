//
//  WatchRecentStopsTests.swift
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

@MainActor
@Suite(.serialized)
final class WatchRecentStopsTests: OBATestCase {
    private let puget = 1
    private let tampa = 0

    private let loaded = StopArrivalsModel.Phase.loaded([], updatedAt: Date(timeIntervalSince1970: 1_800_000_000), stale: false)
    private let empty = StopArrivalsModel.Phase.empty(updatedAt: Date(timeIntervalSince1970: 1_800_000_000))

    // MARK: - Recording

    @Test func `a stop is recorded once the server answers, newest first`() {
        let store = makeStore()

        #expect(record(store, makeStop("1_1120"), after: loaded))
        #expect(record(store, makeStop("1_1121"), after: empty))
        #expect(ids(store.stops(in: puget, hiding: [])) == ["1_1121", "1_1120"])

        record(store, makeStop("1_1120"), after: loaded)
        #expect(ids(store.stops(in: puget, hiding: [])) == ["1_1120", "1_1121"])
    }

    @Test func `Recent stops retain wheelchair boarding after reopening the watch app`() throws {
        let stop = Stop(id: "1_42", name: "Station", regionIdentifier: puget, wheelchairBoarding: .notAccessible)
        #expect(record(makeStore(), stop, after: loaded))

        let reopened = try #require(makeStore().stops(in: puget, hiding: []).first)
        #expect(reopened.stop.wheelchairBoarding == .notAccessible)
    }

    @Test func `loading, offline and failed screens record nothing`() {
        let store = makeStore()

        for phase in [StopArrivalsModel.Phase.loading, .offline, .failed("Not found")] {
            #expect(!record(store, makeStop("1_1120"), after: phase))
        }
        #expect(store.recentStops.isEmpty)
        #expect(userDefaults.data(forKey: WatchRecentStopsStore.defaultsKey) == nil)
    }

    @Test func `a screen opened in a region that is no longer current records nothing`() {
        let store = makeStore()

        #expect(!store.record(makeStop("1_1120"), after: loaded, openedInRegion: puget, currentRegion: tampa, bookmarks: []))
        #expect(!store.record(makeStop("1_1120"), after: loaded, openedInRegion: nil, currentRegion: nil, bookmarks: []))
        #expect(store.recentStops.isEmpty)
    }

    @Test func `Search lists a region's five newest stops, and the store keeps ten`() {
        let store = makeStore()
        record(store, makeStop("0_9"), region: tampa)
        for number in 1...12 {
            record(store, makeStop("1_\(number)"))
        }

        #expect(WatchRecentStopsStore.maxStopsPerRegion == 5)
        #expect(ids(store.stops(in: puget, hiding: [])) == ["1_12", "1_11", "1_10", "1_9", "1_8"])
        #expect(store.recentStops.filter { $0.regionIdentifier == puget }.count == 10)
        #expect(ids(store.stops(in: tampa, hiding: [])) == ["0_9"])
    }

    @Test func `a newer name wins but an empty code keeps the known one`() {
        let store = makeStore()

        record(store, makeStop("1_1120", name: "Pine St & 4th Ave", code: "1120"))
        record(store, makeStop("1_1120", name: "Pine St & 4th Ave (renamed)", code: ""))
        let kept = store.stops(in: puget, hiding: []).first
        #expect(kept?.name == "Pine St & 4th Ave (renamed)")
        #expect(kept?.code == "1120")

        record(store, makeStop("1_1120", code: "11200"))
        #expect(store.stops(in: puget, hiding: []).first?.code == "11200")
    }

    // MARK: - Regions

    @Test func `regions keep separate lists, and no region has none`() {
        let store = makeStore()
        record(store, makeStop("1_1120"))
        record(store, makeStop("0_5"), region: tampa)

        #expect(ids(store.stops(in: puget, hiding: [])) == ["1_1120"])
        #expect(ids(store.stops(in: tampa, hiding: [])) == ["0_5"])
        #expect(store.stops(in: nil, hiding: []).isEmpty)
    }

    /// A screen opened in Puget Sound got its only list from Tampa's server
    /// while the rider was in Tampa. Back in Puget Sound, the first poll
    /// fails and the list stays, marked stale: it is still Tampa's answer.
    @Test func `a list kept from another region's answer records nothing once it goes stale`() throws {
        let store = makeStore()
        let stop = makeStop("1_1120")
        let model = StopArrivalsModel(stop: stop, apiService: nil)

        model.apply(.success([try makeArrival()]))
        #expect(!store.record(stop, after: model.phase, openedInRegion: puget, currentRegion: tampa, bookmarks: []))

        model.apply(.failure(NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)))
        #expect(!store.record(stop, after: model.phase, openedInRegion: puget, currentRegion: puget, bookmarks: []))
        #expect(store.recentStops.isEmpty)

        model.apply(.success([try makeArrival()]))
        #expect(store.record(stop, after: model.phase, openedInRegion: puget, currentRegion: puget, bookmarks: []))
        #expect(ids(store.stops(in: puget, hiding: [])) == ["1_1120"])
    }

    @Test func `remove and clear change only their region`() {
        let store = makeStore()
        record(store, makeStop("1_1120"))
        record(store, makeStop("1_1121"))
        record(store, makeStop("1_1120"), region: tampa)

        store.remove(stopID: "1_1120", regionID: puget)
        #expect(ids(store.stops(in: puget, hiding: [])) == ["1_1121"])
        #expect(ids(store.stops(in: tampa, hiding: [])) == ["1_1120"])

        store.clear(regionID: puget)
        #expect(store.stops(in: puget, hiding: []).isEmpty)
        #expect(ids(store.stops(in: tampa, hiding: [])) == ["1_1120"])

        store.clear(regionID: tampa)
        #expect(userDefaults.data(forKey: WatchRecentStopsStore.defaultsKey) == nil)
    }

    // MARK: - Bookmarks

    @Test func `a stop bookmarked as a stop is neither recorded nor listed`() {
        let store = makeStore()
        let bookmarks = [makeBookmark("1_1120", region: puget)]

        #expect(store.record(makeStop("1_1120"), after: loaded, openedInRegion: puget, currentRegion: puget, bookmarks: bookmarks))
        #expect(store.recentStops.isEmpty)

        // Bookmarked after it was recorded: kept, but not listed while bookmarked.
        record(store, makeStop("1_1121"))
        let later = [makeBookmark("1_1121", region: puget)]
        #expect(store.stops(in: puget, hiding: later).isEmpty)
        #expect(ids(store.stops(in: puget, hiding: [])) == ["1_1121"])
    }

    /// Bookmarked stops are left out before the list is cut to five, so a
    /// stop bookmarked after it was recorded doesn't leave Search a place short.
    @Test func `a stop bookmarked after it was recorded doesn't take a listed place`() {
        let store = makeStore()
        for number in 1...6 {
            record(store, makeStop("1_\(number)"))
        }
        let bookmarks = [makeBookmark("1_6", region: puget)]

        #expect(ids(store.stops(in: puget, hiding: bookmarks)) == ["1_5", "1_4", "1_3", "1_2", "1_1"])
    }

    @Test func `trip bookmarks and other regions' bookmarks don't hide a stop`() {
        let store = makeStore()
        let bookmarks = [
            makeBookmark("1_1120", region: puget, routeID: "1_100447"),
            makeBookmark("1_1121", region: tampa)
        ]

        #expect(store.record(makeStop("1_1120"), after: loaded, openedInRegion: puget, currentRegion: puget, bookmarks: bookmarks))
        #expect(store.record(makeStop("1_1121"), after: loaded, openedInRegion: puget, currentRegion: puget, bookmarks: bookmarks))
        #expect(ids(store.stops(in: puget, hiding: bookmarks)) == ["1_1121", "1_1120"])
    }

    // MARK: - Storage

    @Test func `a new store reads the same stops in the same order`() {
        let store = makeStore()
        record(store, makeStop("1_1120"))
        record(store, makeStop("1_1121"))
        record(store, makeStop("0_5"), region: tampa)

        let reread = makeStore()
        #expect(reread.recentStops == store.recentStops)
        #expect(ids(reread.stops(in: puget, hiding: [])) == ["1_1121", "1_1120"])
    }

    @Test func `unreadable data reads as none and is replaced on the next record`() {
        userDefaults.set(Data("not json".utf8), forKey: WatchRecentStopsStore.defaultsKey)

        let store = makeStore()
        #expect(store.recentStops.isEmpty)

        record(store, makeStop("1_1120"))
        #expect(ids(makeStore().stops(in: puget, hiding: [])) == ["1_1120"])
    }

    @Test func `a recent stop opens as the stop it recorded`() throws {
        let store = makeStore()
        record(store, makeStop("1_1120", name: "Pine St & 4th Ave", code: "1120", direction: "E"))

        let stop = try #require(store.stops(in: puget, hiding: []).first).stop
        #expect(stop.id == "1_1120")
        #expect(stop.name == "Pine St & 4th Ave")
        #expect(stop.code == "1120")
        #expect(stop.direction == .e)
        #expect(stop.location.coordinate.latitude == 47.61)
        #expect(stop.location.coordinate.longitude == -122.34)
        #expect(stop.regionIdentifier == puget)
    }

    // MARK: - Helpers

    private func makeStore() -> WatchRecentStopsStore {
        WatchRecentStopsStore(userDefaults: userDefaults)
    }

    @discardableResult
    private func record(_ store: WatchRecentStopsStore, _ stop: Stop, after phase: StopArrivalsModel.Phase? = nil, region: Int? = nil) -> Bool {
        let region = region ?? puget
        return store.record(stop, after: phase ?? loaded, openedInRegion: region, currentRegion: region, bookmarks: [])
    }

    private func makeStop(_ id: StopID, name: String = "Stop", code: String = "1", direction: String? = "N") -> Stop {
        Stop(id: id, name: name, code: code, direction: direction, location: CLLocation(latitude: 47.61, longitude: -122.34))
    }

    private func makeArrival() throws -> ArrivalDeparture {
        try Fixtures.loadRESTAPIPayload(type: ArrivalDeparture.self, fileName: "arrival-and-departure-for-stop-1_11420.json")
    }

    private func makeBookmark(_ stopID: StopID, region: Int, routeID: RouteID? = nil) -> WatchBookmark {
        WatchBookmark(
            id: UUID(),
            name: "Bookmark",
            regionIdentifier: Int32(region),
            stopID: stopID,
            stopName: "Stop",
            latitude: 47.61,
            longitude: -122.34,
            isFavorite: false,
            routeID: routeID,
            routeShortName: routeID == nil ? nil : "10",
            tripHeadsign: routeID == nil ? nil : "Capitol Hill"
        )
    }

    private func ids(_ stops: [WatchRecentStop]) -> [StopID] {
        stops.map(\.stopID)
    }
}

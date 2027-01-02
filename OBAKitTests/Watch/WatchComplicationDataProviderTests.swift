//
//  WatchComplicationDataProviderTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

@Suite("Watch Complication Data Provider Tests")
final class WatchComplicationDataProviderTests: OBATestCase {
    private let arrivalsPath = "/api/where/arrivals-and-departures-for-stop"
    private let schedulePath = "/api/where/schedule-for-stop"
    private let fixtureFile = "arrivals-and-departures-for-stop-1_75414.json"
    private let scheduleFixture = "schedule-for-stop_1_75403.json"

    private func makeBookmark(
        name: String,
        groupID: UUID? = nil,
        stopID: StopID = "1_75414",
        regionIdentifier: Int32 = 1,
        isFavorite: Bool = true,
        routeID: RouteID? = "1_100269",
        routeShortName: String? = "75",
        tripHeadsign: String? = "Northgate Lake City"
    ) -> WatchBookmark {
        WatchBookmark(
            id: UUID(),
            groupID: groupID,
            name: name,
            regionIdentifier: regionIdentifier,
            stopID: stopID,
            stopName: "Stop \(name)",
            latitude: 47.6,
            longitude: -122.3,
            isFavorite: isFavorite,
            routeID: routeID,
            routeShortName: routeShortName,
            tripHeadsign: tripHeadsign
        )
    }

    private func arrivalsBody(departingInMinutes minutesFromNow: [Double], referenceNow: Date) throws -> Data {
        var root = try #require(JSONSerialization.jsonObject(with: Fixtures.loadData(file: fixtureFile)) as? [String: Any])
        var data = try #require(root["data"] as? [String: Any])
        var entry = try #require(data["entry"] as? [String: Any])
        let template = try #require((entry["arrivalsAndDepartures"] as? [[String: Any]])?.first)
        let nowMS = referenceNow.timeIntervalSince1970 * 1000
        let baseSequence = template["stopSequence"] as? Int ?? 0
        entry["arrivalsAndDepartures"] = minutesFromNow.enumerated().map { index, minutes in
            var departure = template
            departure["stopSequence"] = baseSequence + index
            departure["tripId"] = "trip_\(index)"
            let departureMS = Int64(nowMS + minutes * 60 * 1000)
            departure["scheduledArrivalTime"] = departureMS
            departure["predictedArrivalTime"] = departureMS
            departure["scheduledDepartureTime"] = departureMS
            departure["predictedDepartureTime"] = departureMS
            return departure
        }
        data["entry"] = entry
        root["currentTime"] = Int64(nowMS)
        root["data"] = data
        return try JSONSerialization.data(withJSONObject: root)
    }

    @Test func `Top favorite selection orders groups by sortOrder and falls back cleanly`() {
        let workGroupID = UUID()
        let homeGroupID = UUID()
        let groups = [
            WatchBookmarkGroup(id: homeGroupID, name: "Home"),
            WatchBookmarkGroup(id: workGroupID, name: "Work"),
        ]

        let otherRegion = makeBookmark(name: "Other Region", regionIdentifier: 2, isFavorite: true)
        let ungroupedFav = makeBookmark(name: "Ungrouped", groupID: nil, regionIdentifier: 1, isFavorite: true)
        let workFav = makeBookmark(name: "Work Fav", groupID: workGroupID, regionIdentifier: 1, isFavorite: true)
        let homeRegular = makeBookmark(name: "Home Regular", groupID: homeGroupID, regionIdentifier: 1, isFavorite: false)
        let homeFav = makeBookmark(name: "Home Fav", groupID: homeGroupID, regionIdentifier: 1, isFavorite: true)

        let selected = WatchComplicationDataProvider.topFavoriteBookmark(
            from: [otherRegion, ungroupedFav, workFav, homeRegular, homeFav],
            groups: groups,
            regionIdentifier: 1
        )
        #expect(selected?.id == homeFav.id)

        let nonFavoriteFallback = WatchComplicationDataProvider.topFavoriteBookmark(
            from: [otherRegion, homeRegular],
            groups: groups,
            regionIdentifier: 1
        )
        #expect(nonFavoriteFallback?.id == homeRegular.id)
    }

    @Test func `loadTimeline builds departure boundary entries without CoreApplication`() async throws {
        let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
        let region = Fixtures.pugetSoundRegion
        let savedArrivals = SavedArrivalsStore(directory: savedArrivalsDirectory)
        let store = WatchBookmarkStore(userDefaults: userDefaults)

        let firstFavorite = makeBookmark(
            name: "75 Favorite",
            stopID: "1_75414",
            regionIdentifier: Int32(region.regionIdentifier),
            isFavorite: true
        )
        let payload = try WatchSyncPayload(
            bookmarks: [firstFavorite],
            groups: [],
            region: region
        )
        #expect(store.update(payload: payload))

        let dataLoader = MockDataLoader(testName: name)
        let body = try arrivalsBody(departingInMinutes: [6, 18], referenceNow: fixedNow)
        dataLoader.mock(data: body) { [arrivalsPath] request in
            request.url?.path.contains(arrivalsPath) ?? false
        }
        dataLoader.mock(data: Fixtures.loadData(file: scheduleFixture)) { [schedulePath] request in
            request.url?.path.contains(schedulePath) ?? false
        }

        let provider = WatchComplicationDataProvider(
            userDefaults: userDefaults,
            bundledRegionsFilePath: nil,
            restServerAPIKey: "TEST",
            appVersion: "26.5.0",
            dataLoader: dataLoader,
            savedArrivals: savedArrivals,
            now: { fixedNow }
        )

        let local = provider.localSnapshot()
        #expect(local.bookmark?.id == firstFavorite.id)
        #expect(local.entries.count == 1)
        #expect(local.entries.first?.nextDepartureDate == nil)

        let snapshot = await provider.loadTimeline()
        #expect(snapshot.region?.regionIdentifier == region.regionIdentifier)
        #expect(snapshot.bookmark?.id == firstFavorite.id)
        #expect(snapshot.reloadDate == fixedNow.addingTimeInterval(30 * 60))

        let firstBoundary = fixedNow.addingTimeInterval(6 * 60)
        let secondBoundary = fixedNow.addingTimeInterval(18 * 60)

        #expect(snapshot.entries.first?.date == fixedNow)
        #expect(snapshot.entries.first?.minutesUntilDeparture() == 6)
        #expect(snapshot.entries.first?.routeShortName == "75")
        #expect(snapshot.entries.first?.isRealTime == true)

        let entryAtFirstBoundary = try #require(snapshot.entries.first { $0.date == firstBoundary })
        #expect(entryAtFirstBoundary.minutesUntilDeparture() == 12)

        let entryAtSecondBoundary = try #require(snapshot.entries.first { $0.date == secondBoundary })
        #expect(entryAtSecondBoundary.nextDepartureDate == nil)
    }

    @Test func `loadTimeline advances immediately at closely spaced departure boundaries`() async throws {
        let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
        let region = Fixtures.pugetSoundRegion
        let store = WatchBookmarkStore(userDefaults: userDefaults)

        let favorite = makeBookmark(
            name: "75 Favorite",
            stopID: "1_75414",
            regionIdentifier: Int32(region.regionIdentifier),
            isFavorite: true
        )
        #expect(try store.update(payload: WatchSyncPayload(
            bookmarks: [favorite],
            groups: [],
            region: region
        )))

        let dataLoader = MockDataLoader(testName: name)
        let body = try arrivalsBody(departingInMinutes: [1, 10], referenceNow: fixedNow)
        dataLoader.mock(data: body) { [arrivalsPath] request in
            request.url?.path.contains(arrivalsPath) ?? false
        }
        dataLoader.mock(data: Fixtures.loadData(file: scheduleFixture)) { [schedulePath] request in
            request.url?.path.contains(schedulePath) ?? false
        }

        let provider = WatchComplicationDataProvider(
            userDefaults: userDefaults,
            bundledRegionsFilePath: nil,
            restServerAPIKey: "TEST",
            appVersion: "26.5.0",
            dataLoader: dataLoader,
            savedArrivals: nil,
            now: { fixedNow }
        )

        let snapshot = await provider.loadTimeline()
        let firstBoundary = fixedNow.addingTimeInterval(60)
        let boundaryEntry = try #require(snapshot.entries.first { $0.date == firstBoundary })
        #expect(boundaryEntry.minutesUntilDeparture() == 9)
    }

    @Test func `loadTimeline uses saved arrivals fallback when network is offline`() async throws {
        let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
        let region = Fixtures.pugetSoundRegion
        let savedArrivals = SavedArrivalsStore(directory: savedArrivalsDirectory)
        let store = WatchBookmarkStore(userDefaults: userDefaults)

        let favorite = makeBookmark(
            name: "75 Favorite",
            stopID: "1_75414",
            regionIdentifier: Int32(region.regionIdentifier),
            isFavorite: true
        )
        #expect(try store.update(payload: WatchSyncPayload(
            bookmarks: [favorite],
            groups: [],
            region: region
        )))

        let cachedBody = try arrivalsBody(departingInMinutes: [10], referenceNow: fixedNow)
        savedArrivals.save(cachedBody, stopID: "1_75414", regionID: region.regionIdentifier)

        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: URLError(.notConnectedToInternet)) { _ in true })

        let provider = WatchComplicationDataProvider(
            userDefaults: userDefaults,
            bundledRegionsFilePath: nil,
            restServerAPIKey: "TEST",
            appVersion: "26.5.0",
            dataLoader: dataLoader,
            savedArrivals: savedArrivals,
            now: { fixedNow }
        )

        let snapshot = await provider.loadTimeline()
        let boundaryDate = fixedNow.addingTimeInterval(10 * 60)
        #expect(snapshot.entries.first?.date == fixedNow)
        #expect(snapshot.entries.first?.minutesUntilDeparture() == 10)
        #expect(snapshot.entries.first?.isSavedFallback == true)
        #expect(snapshot.entries.first?.isRealTime == false)
        let clearedEntry = try #require(snapshot.entries.first { $0.date == boundaryDate })
        #expect(clearedEntry.nextDepartureDate == nil)
    }

    @Test func `Missing region produces empty complication snapshot cleanly`() async {
        let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
        let provider = WatchComplicationDataProvider(
            userDefaults: userDefaults,
            bundledRegionsFilePath: nil,
            restServerAPIKey: "TEST",
            appVersion: "26.5.0",
            dataLoader: MockDataLoader(testName: name),
            savedArrivals: nil,
            now: { fixedNow }
        )

        let snapshot = await provider.loadTimeline()
        #expect(snapshot.region == nil)
        #expect(snapshot.bookmark == nil)
        #expect(snapshot.entries.count == 1)
        #expect(snapshot.reloadDate == fixedNow.addingTimeInterval(60 * 60))
    }

    @Test func `Retired region is rejected by complication provider without querying network`() async throws {
        let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
        let region = Fixtures.pugetSoundRegion
        let store = WatchBookmarkStore(userDefaults: userDefaults)
        let favorite = makeBookmark(
            name: "75 Favorite",
            stopID: "1_75414",
            regionIdentifier: Int32(region.regionIdentifier),
            isFavorite: true
        )
        #expect(try store.update(payload: WatchSyncPayload(
            bookmarks: [favorite],
            groups: [],
            region: region
        )))

        RegionsService.recordDroppedRegionIdentifier(region.regionIdentifier, userDefaults: userDefaults)

        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: URLError(.cannotFindHost)) { request in
            Issue.record("Unexpected request for retired region: \(request.url?.absoluteString ?? "")")
            return true
        })

        let provider = WatchComplicationDataProvider(
            userDefaults: userDefaults,
            bundledRegionsFilePath: nil,
            restServerAPIKey: "TEST",
            appVersion: "26.5.0",
            dataLoader: dataLoader,
            savedArrivals: nil,
            now: { fixedNow }
        )

        #expect(provider.localSnapshot().region == nil)
        let snapshot = await provider.loadTimeline()
        #expect(snapshot.region == nil)
        #expect(snapshot.bookmark == nil)
    }

    @Test func `Complication provider reads corrupt payload without quarantining WatchApp data`() {
        let rawCorrupted = Data([0xDE, 0xAD, 0xBE, 0xEF])
        userDefaults.set(rawCorrupted, forKey: WatchBookmarkStore.payloadKey)

        let provider = WatchComplicationDataProvider(
            userDefaults: userDefaults,
            bundledRegionsFilePath: nil,
            restServerAPIKey: "TEST",
            appVersion: "26.5.0",
            dataLoader: MockDataLoader(testName: name),
            savedArrivals: nil
        )

        let local = provider.localSnapshot()
        #expect(local.bookmark == nil)
        #expect(userDefaults.data(forKey: WatchBookmarkStore.payloadKey) == rawCorrupted)
        #expect(userDefaults.data(forKey: WatchBookmarkStore.quarantinedPayloadKey) == nil)
        #expect(!WatchComplicationDataProvider.WatchComplicationStrings.displayName.isEmpty)
        #expect(!WatchComplicationDataProvider.WatchComplicationStrings.description.isEmpty)
        #expect(!WatchComplicationDataProvider.WatchComplicationStrings.placeholderStopName.isEmpty)
    }

    @Test func `fromMainBundle reads offline saved arrivals written to shared App Group container`() async throws {
        let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
        let region = Fixtures.pugetSoundRegion
        let appGroupIdentifier = "group.org.onebusaway.watch-complication-test.\(UUID().uuidString)"
        let containerURL = temporaryDirectory.appendingPathComponent("AppGroupContainer", isDirectory: true)
        try FileManager.default.createDirectory(at: containerURL, withIntermediateDirectories: true)

        // Match WatchAppHost's SavedArrivalsStore construction using the same App Group container.
        let maybeWriterStore = SavedArrivalsStore.appGroup(identifier: appGroupIdentifier) { identifier in
            identifier == appGroupIdentifier ? containerURL : nil
        }
        let writerStore = try #require(maybeWriterStore)
        let cachedBody = try arrivalsBody(departingInMinutes: [10], referenceNow: fixedNow)
        writerStore.save(cachedBody, stopID: "1_75414", regionID: region.regionIdentifier)

        let suiteDefaults = try #require(UserDefaults(suiteName: appGroupIdentifier))
        defer { suiteDefaults.removePersistentDomain(forName: appGroupIdentifier) }

        let bookmarkStore = WatchBookmarkStore(userDefaults: suiteDefaults)
        let favorite = makeBookmark(
            name: "75 Favorite",
            stopID: "1_75414",
            regionIdentifier: Int32(region.regionIdentifier),
            isFavorite: true
        )
        #expect(try bookmarkStore.update(payload: WatchSyncPayload(
            bookmarks: [favorite],
            groups: [],
            region: region
        )))

        // Build a lightweight widget bundle carrying OBAKitConfig.AppGroup and RESTServerAPIKey.
        let bundleURL = temporaryDirectory.appendingPathComponent("TestWatchWidget.bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: bundleURL, withIntermediateDirectories: true)
        let infoPlist: [String: Any] = [
            "CFBundleIdentifier": "org.onebusaway.watch-complication-test",
            "CFBundleShortVersionString": "26.5.0",
            "OBAKitConfig": [
                "AppGroup": appGroupIdentifier,
                "RESTServerAPIKey": "TEST"
            ]
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: infoPlist, format: .xml, options: 0)
        try plistData.write(to: bundleURL.appendingPathComponent("Info.plist"))
        let testBundle = try #require(Bundle(url: bundleURL))

        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: URLError(.notConnectedToInternet)) { _ in true })

        let maybeProvider = WatchComplicationDataProvider.fromMainBundle(
            bundle: testBundle,
            dataLoader: dataLoader,
            containerURL: { identifier in
                identifier == appGroupIdentifier ? containerURL : nil
            },
            now: { fixedNow }
        )
        let provider = try #require(maybeProvider)

        let snapshot = await provider.loadTimeline()
        #expect(snapshot.entries.count == 3)
        #expect(snapshot.entries[0].minutesUntilDeparture() == 10)
        #expect(snapshot.entries[0].isSavedFallback == true)
        #expect(snapshot.entries[0].isRealTime == false)
        #expect(snapshot.entries[1].date == fixedNow.addingTimeInterval(5 * 60))
        #expect(snapshot.entries[1].minutesUntilDeparture() == 5)
        #expect(snapshot.entries[1].isSavedFallback == true)
        #expect(snapshot.entries[2].date == fixedNow.addingTimeInterval(10 * 60))
        #expect(snapshot.entries[2].nextDepartureDate == nil)
    }

    @Test func `defaultSavedArrivalsStore uses App Group container when available and falls back to appDefault`() {
        let containerURL = temporaryDirectory.appendingPathComponent("GroupContainer", isDirectory: true)
        let resolved = WatchComplicationDataProvider.defaultSavedArrivalsStore(
            appGroupIdentifier: "group.org.onebusaway.test",
            containerURL: { _ in containerURL }
        )
        #expect(resolved.directory == containerURL.appending(path: "Library/Caches/SavedArrivals", directoryHint: .isDirectory))

        let missingContainerFallback = WatchComplicationDataProvider.defaultSavedArrivalsStore(
            appGroupIdentifier: "group.org.onebusaway.test",
            containerURL: { _ in nil }
        )
        #expect(missingContainerFallback.directory == SavedArrivalsStore.appDefault.directory)

        let nilGroupFallback = WatchComplicationDataProvider.defaultSavedArrivalsStore(
            appGroupIdentifier: nil,
            containerURL: { _ in containerURL }
        )
        #expect(nilGroupFallback.directory == SavedArrivalsStore.appDefault.directory)
    }
}

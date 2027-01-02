//
//  WatchComplicationDataProviderTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Synchronization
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
        #expect(try store.update(payload: WatchSyncPayload(bookmarks: [firstFavorite], groups: [], region: region)))

        let dataLoader = MockDataLoader(testName: name)
        let body = try arrivalsBody(departingInMinutes: [6, 18], referenceNow: fixedNow)
        dataLoader.mock(data: body) { [arrivalsPath] in $0.url?.path.contains(arrivalsPath) ?? false }
        dataLoader.mock(data: Fixtures.loadData(file: scheduleFixture)) { [schedulePath] in $0.url?.path.contains(schedulePath) ?? false }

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

        let relevanceThreshold = fixedNow.addingTimeInterval(13 * 60)
        let entryAtThreshold = try #require(snapshot.entries.first { $0.date == relevanceThreshold })
        #expect(entryAtThreshold.minutesUntilDeparture() == 5)

        let entryAtSecondBoundary = try #require(snapshot.entries.first { $0.date == secondBoundary })
        #expect(entryAtSecondBoundary.nextDepartureDate == nil)
    }

    @Test func `loadTimeline returns snapshot without waiting for timetable save`() async throws {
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
        #expect(try store.update(payload: WatchSyncPayload(bookmarks: [favorite], groups: [], region: region)))

        let dataLoader = MockDataLoader(testName: name)
        let body = try arrivalsBody(departingInMinutes: [6], referenceNow: fixedNow)
        dataLoader.mock(data: body) { [arrivalsPath] in $0.url?.path.contains(arrivalsPath) ?? false }
        dataLoader.mock(
            response: MockDataResponse(
                data: nil,
                urlResponse: nil,
                error: nil,
                matcher: { [schedulePath] in $0.url?.path.contains(schedulePath) ?? false },
                hangs: true
            )
        )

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
        #expect(snapshot.entries.first?.minutesUntilDeparture() == 6)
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

    @Test func `Per-bookmark override resolves distinct slots and caches independently`() async throws {
        let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
        let region = Fixtures.pugetSoundRegion
        let store = WatchBookmarkStore(userDefaults: userDefaults)
        let home = makeBookmark(name: "Home", stopID: "1_75414", regionIdentifier: Int32(region.regionIdentifier), isFavorite: true)
        let office = makeBookmark(
            name: "Office",
            stopID: "1_75414",
            regionIdentifier: Int32(region.regionIdentifier),
            isFavorite: false,
            routeID: "1_100269",
            routeShortName: "44",
            tripHeadsign: "Ballard"
        )
        let retiredRegionOther = makeBookmark(name: "Old Trip", stopID: "2_100", regionIdentifier: 99, isFavorite: true)
        #expect(try store.update(payload: WatchSyncPayload(sequenceNumber: 1, bookmarks: [home, office, retiredRegionOther], groups: [], region: region)))

        let arrivalsCalls = Mutex(0)
        let dataLoader = MockDataLoader(testName: name)
        let body = try arrivalsBody(departingInMinutes: [6], referenceNow: fixedNow)
        dataLoader.mock(data: body) { [arrivalsPath] request in
            guard request.url?.path.contains(arrivalsPath) == true else { return false }
            arrivalsCalls.withLock { $0 += 1 }
            return true
        }
        dataLoader.mock(data: Fixtures.loadData(file: scheduleFixture)) { [schedulePath] in $0.url?.path.contains(schedulePath) ?? false }

        let currentNow = Mutex(fixedNow)
        let provider = WatchComplicationDataProvider(
            userDefaults: userDefaults, bundledRegionsFilePath: nil, restServerAPIKey: "TEST",
            appVersion: "26.5.0", dataLoader: dataLoader, savedArrivals: nil, slotCacheTTL: 45,
            now: { currentNow.withLock { $0 } }
        )

        #expect(provider.availableBookmarks().map(\.id) == [home.id, office.id])
        #expect(provider.bookmarks(withIDs: [office.id, retiredRegionOther.id]).map(\.id) == [office.id])

        let officeSnapshot = await provider.loadTimeline(bookmarkID: office.id)
        #expect(officeSnapshot.bookmark?.id == office.id)
        #expect(officeSnapshot.entries.first?.routeShortName == "44")

        let homeSnapshot = await provider.loadTimeline(bookmarkID: home.id)
        #expect(homeSnapshot.bookmark?.id == home.id)
        #expect(homeSnapshot.entries.first?.routeShortName == "75")
        #expect(provider.cachedSlotCount == 2)
        #expect(arrivalsCalls.withLock { $0 } == 2)

        #expect(await provider.loadTimeline(bookmarkID: office.id).bookmark?.id == office.id)
        #expect(arrivalsCalls.withLock { $0 } == 2)

        currentNow.withLock { $0 = fixedNow.addingTimeInterval(60) }
        _ = await provider.loadTimeline(bookmarkID: office.id)
        #expect(arrivalsCalls.withLock { $0 } == 3)
    }

    @Test func `Deleted or retired bookmark override falls back to top favorite`() async throws {
        let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
        let region = Fixtures.pugetSoundRegion
        let store = WatchBookmarkStore(userDefaults: userDefaults)
        let home = makeBookmark(name: "Home", stopID: "1_75414", regionIdentifier: Int32(region.regionIdentifier), isFavorite: true)
        let deletedID = UUID()
        let retired = makeBookmark(name: "Old", stopID: "2_100", regionIdentifier: 99, isFavorite: true)
        #expect(try store.update(payload: WatchSyncPayload(sequenceNumber: 2, bookmarks: [home, retired], groups: [], region: region)))

        let dataLoader = MockDataLoader(testName: name)
        let body = try arrivalsBody(departingInMinutes: [6], referenceNow: fixedNow)
        dataLoader.mock(data: body) { [arrivalsPath] in $0.url?.path.contains(arrivalsPath) ?? false }
        dataLoader.mock(data: Fixtures.loadData(file: scheduleFixture)) { [schedulePath] in $0.url?.path.contains(schedulePath) ?? false }

        let provider = WatchComplicationDataProvider(
            userDefaults: userDefaults, bundledRegionsFilePath: nil, restServerAPIKey: "TEST",
            appVersion: "26.5.0", dataLoader: dataLoader, savedArrivals: nil, now: { fixedNow }
        )

        #expect(await provider.loadTimeline(bookmarkID: deletedID).bookmark?.id == home.id)
        #expect(await provider.loadTimeline(bookmarkID: retired.id).bookmark?.id == home.id)
    }

    @Test func `Transient network failure is not cached so next load retries immediately`() async throws {
        let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
        let region = Fixtures.pugetSoundRegion
        let store = WatchBookmarkStore(userDefaults: userDefaults)
        let home = makeBookmark(name: "Home", stopID: "1_75414", regionIdentifier: Int32(region.regionIdentifier), isFavorite: true)
        #expect(try store.update(payload: WatchSyncPayload(sequenceNumber: 1, bookmarks: [home], groups: [], region: region)))

        let shouldFail = Mutex(true)
        let dataLoader = MockDataLoader(testName: name)
        let body = try arrivalsBody(departingInMinutes: [6], referenceNow: fixedNow)
        dataLoader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: URLError(.timedOut)) { [arrivalsPath] request in
            shouldFail.withLock { $0 } && (request.url?.path.contains(arrivalsPath) ?? false)
        })
        dataLoader.mock(data: body) { [arrivalsPath] request in
            !shouldFail.withLock { $0 } && (request.url?.path.contains(arrivalsPath) ?? false)
        }
        dataLoader.mock(data: Fixtures.loadData(file: scheduleFixture)) { [schedulePath] in $0.url?.path.contains(schedulePath) ?? false }

        let provider = WatchComplicationDataProvider(
            userDefaults: userDefaults, bundledRegionsFilePath: nil, restServerAPIKey: "TEST",
            appVersion: "26.5.0", dataLoader: dataLoader, savedArrivals: nil, slotCacheTTL: 45,
            now: { fixedNow }
        )

        let failed = await provider.loadTimeline(bookmarkID: home.id)
        #expect(failed.entries.first?.nextDepartureDate == nil)
        #expect(provider.cachedSlotCount == 0)

        shouldFail.withLock { $0 = false }
        let recovered = await provider.loadTimeline(bookmarkID: home.id)
        #expect(recovered.entries.first?.minutesUntilDeparture() == 6)
        #expect(provider.cachedSlotCount == 1)
    }

    @Test func `Watch complication configuration strings exist across all 13 locales`() throws {
        let locales = ["ar", "en", "es", "fil", "fr", "it", "ko", "pl", "pt-BR", "ru", "vi", "zh-Hans", "zh-Hant"]
        let coreKeys = [
            "watch_complication.display_name",
            "watch_complication.description",
            "watch_complication.placeholder.stop_name"
        ]
        let appIntentKeys = [
            "watch_complication.intent.title",
            "watch_complication.intent.description",
            "watch_complication.intent.bookmark_parameter",
            "watch_complication.entity.type_name"
        ]
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        for locale in locales {
            let corePath = repoRoot.appendingPathComponent("OBAKitCore/Strings/\(locale).lproj/Localizable.strings")
            let coreDict = try #require(NSDictionary(contentsOf: corePath) as? [String: String])
            for key in coreKeys {
                let value = coreDict[key]
                #expect(value != nil && !(value?.isEmpty ?? true), "Missing \(key) in OBAKitCore \(locale)")
            }

            let intentPath = repoRoot.appendingPathComponent("WatchApp/OBAWatchWidget/Strings/\(locale).lproj/AppIntents.strings")
            let intentDict = try #require(NSDictionary(contentsOf: intentPath) as? [String: String])
            for key in appIntentKeys {
                let value = intentDict[key]
                #expect(value != nil && !(value?.isEmpty ?? true), "Missing \(key) in OBAWatchWidget \(locale)")
            }
        }
    }

    @Test func `loadTimeline reads saved arrivals written through app-group SavedArrivalsStore`() async throws {
        let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
        let region = Fixtures.pugetSoundRegion
        let appGroupID = "group.org.onebusaway.watch.test"
        let fakeAppGroupContainer = temporaryDirectory.appending(path: "AppGroupContainer", directoryHint: .isDirectory)

        let writerStore = try #require(
            SavedArrivalsStore.appGroup(identifier: appGroupID) { identifier in
                #expect(identifier == appGroupID)
                return fakeAppGroupContainer
            }
        )
        let readerStore = WatchComplicationDataProvider.resolvedSavedArrivalsStore(
            appGroupIdentifier: appGroupID
        ) { identifier in
            #expect(identifier == appGroupID)
            return fakeAppGroupContainer
        }

        // Nil or unavailable container falls back cleanly to .appDefault.
        _ = WatchComplicationDataProvider.resolvedSavedArrivalsStore(appGroupIdentifier: appGroupID) { _ in nil }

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
        writerStore.save(cachedBody, stopID: "1_75414", regionID: region.regionIdentifier)

        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: URLError(.notConnectedToInternet)) { _ in true })

        let provider = WatchComplicationDataProvider(
            userDefaults: userDefaults,
            bundledRegionsFilePath: nil,
            restServerAPIKey: "TEST",
            appVersion: "26.5.0",
            dataLoader: dataLoader,
            savedArrivals: readerStore,
            now: { fixedNow }
        )

        let snapshot = await provider.loadTimeline()
        #expect(snapshot.entries.first?.minutesUntilDeparture() == 10)
        #expect(snapshot.entries.first?.isSavedFallback == true)
        #expect(snapshot.entries.first?.isRealTime == false)
    }

    @Test func `fromMainBundle reads offline saved arrivals written to shared App Group container`() async throws {
        let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
        let region = Fixtures.pugetSoundRegion
        let appGroupIdentifier = "group.org.onebusaway.watch-complication-test.\(UUID().uuidString)"
        let containerURL = temporaryDirectory.appendingPathComponent("AppGroupContainer", isDirectory: true)
        try FileManager.default.createDirectory(at: containerURL, withIntermediateDirectories: true)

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
    }

    @Test func `Watch complication English description describes configurable bookmark selection`() {
        let description = WatchComplicationDataProvider.WatchComplicationStrings.description
        #expect(description == "Shows the next departure for a selected bookmark.")
        #expect(!description.localizedCaseInsensitiveContains("top favorite"))
    }
}

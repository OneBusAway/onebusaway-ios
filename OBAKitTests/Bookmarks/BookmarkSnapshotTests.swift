//
//  BookmarkSnapshotTests.swift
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

@MainActor
@Suite(.serialized)
final class BookmarkSnapshotTests: OBATestCase {
    private let regionID = Fixtures.pugetSoundRegion.regionIdentifier

    private final class RecordingDelegate: NSObject, BookmarkDataDelegate {
        var updateCount = 0
        func dataLoaderDidUpdate(_ dataLoader: BookmarkDataLoader) { updateCount += 1 }
    }

    private func makeStopBookmark(name: String, isFavorite: Bool = false, regionIdentifier: Int? = nil) throws -> Bookmark {
        let stops = try Fixtures.loadSomeStops()
        let stop = try #require(stops.first)
        let bookmark = Bookmark(name: name, regionIdentifier: regionIdentifier ?? regionID, stop: stop)
        bookmark.isFavorite = isFavorite
        return bookmark
    }

    private func makeTripBookmark(name: String, withDestination: Bool = false) throws -> Bookmark {
        let stops = try Fixtures.loadSomeStops()
        let stop = try #require(stops.first)
        let destination = withDestination ? stops.dropFirst().first : nil
        let arrivals = try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: "arrivals-and-departures-for-stop-1_10914.json")
        let arrivalDeparture = try #require(arrivals.arrivalsAndDepartures.first)
        return try #require(Bookmark(
            name: name,
            regionIdentifier: regionID,
            arrivalDeparture: arrivalDeparture,
            destinationStop: destination,
            dateCreated: TestData.frozenDate
        ))
    }

    // MARK: - Snapshot Equivalence & Immutability

    @Test func `BookmarkSnapshot captures all bookmark fields and stays immutable after source mutation`() throws {
        let stops = try Fixtures.loadSomeStops()
        let secondStop = try #require(stops.dropFirst().first)
        let group = BookmarkGroup(name: "Commute", sortOrder: 2)

        let bookmark = try makeTripBookmark(name: "Morning 49", withDestination: true)
        bookmark.groupID = group.id
        bookmark.isFavorite = true
        bookmark.isPinned = true
        bookmark.sortOrder = 4

        let snapshot = bookmark.snapshot
        let groupSnapshot = group.snapshot

        #expect(snapshot.id == bookmark.id)
        #expect(snapshot.groupID == group.id)
        #expect(snapshot.name == "Morning 49")
        #expect(snapshot.regionIdentifier == regionID)
        #expect(snapshot.stopID == bookmark.stopID)
        #expect(snapshot.stopName == bookmark.stop.name)
        #expect(snapshot.isFavorite)
        #expect(snapshot.isPinned)
        #expect(snapshot.sortOrder == 4)
        #expect(snapshot.dateCreated == TestData.frozenDate)
        #expect(snapshot.routeShortName == bookmark.routeShortName)
        #expect(snapshot.tripHeadsign == bookmark.tripHeadsign)
        #expect(snapshot.routeID == bookmark.routeID)
        #expect(snapshot.destinationStopID == bookmark.destinationStopID)
        #expect(snapshot.destinationStopName == bookmark.destinationStopName)
        #expect(snapshot.isTripBookmark)
        #expect(snapshot.hasDestination)

        #expect(groupSnapshot.id == group.id)
        #expect(groupSnapshot.name == "Commute")
        #expect(groupSnapshot.sortOrder == 2)

        // Mutate the reference models after snapshotting; snapshots must not change.
        bookmark.name = "Renamed Later"
        bookmark.groupID = nil
        bookmark.isFavorite = false
        bookmark.isPinned = false
        bookmark.sortOrder = 99
        bookmark.stop = secondStop
        group.name = "Renamed Group"

        #expect(snapshot.name == "Morning 49")
        #expect(snapshot.groupID == group.id)
        #expect(snapshot.isFavorite)
        #expect(snapshot.isPinned)
        #expect(snapshot.sortOrder == 4)
        #expect(groupSnapshot.name == "Commute")
        #expect(snapshot != bookmark.snapshot)
    }

    @Test func `Snapshot equivalence, Codable round-trip, and key/URL equivalence`() throws {
        let bookmark = try makeTripBookmark(name: "49 Downtown", withDestination: true)
        let snapshot = BookmarkSnapshot(bookmark)
        let groupSnapshot = BookmarkGroupSnapshot(BookmarkGroup(name: "Work", sortOrder: 1))

        let encodedBookmark = try JSONEncoder().encode(snapshot)
        let decodedBookmark = try JSONDecoder().decode(BookmarkSnapshot.self, from: encodedBookmark)
        #expect(decodedBookmark == snapshot)
        #expect(decodedBookmark.hashValue == snapshot.hashValue)

        let encodedGroup = try JSONEncoder().encode(groupSnapshot)
        let decodedGroup = try JSONDecoder().decode(BookmarkGroupSnapshot.self, from: encodedGroup)
        #expect(decodedGroup == groupSnapshot)

        let differentDateCopy = BookmarkSnapshot(
            id: UUID(),
            groupID: UUID(),
            name: snapshot.name,
            regionIdentifier: snapshot.regionIdentifier,
            stopID: snapshot.stopID,
            stopName: snapshot.stopName,
            isFavorite: !snapshot.isFavorite,
            isPinned: !snapshot.isPinned,
            sortOrder: 42,
            dateCreated: .distantFuture,
            routeShortName: snapshot.routeShortName,
            tripHeadsign: snapshot.tripHeadsign,
            routeID: snapshot.routeID,
            destinationStopID: snapshot.destinationStopID,
            destinationStopName: snapshot.destinationStopName
        )
        #expect(snapshot.isEqualish(differentDateCopy))

        let router = URLSchemeRouter(scheme: "onebusaway")
        #expect(router.encodeViewBookmark(snapshot) == router.encodeViewBookmark(bookmark))
        #expect(TripBookmarkKey(bookmark: snapshot) == TripBookmarkKey(bookmark: bookmark))

        let snapshotKeys = TripAttributes.StaticData.bookmarkKeys(for: snapshot)
        let modelKeys = TripAttributes.StaticData.bookmarkKeys(for: bookmark)
        #expect(snapshotKeys.routeShortName == modelKeys.routeShortName)
        #expect(snapshotKeys.routeHeadsign == modelKeys.routeHeadsign)

        let store = UserDefaultsStore(userDefaults: userDefaults)
        let group = BookmarkGroup(name: "Saved Group", sortOrder: 0)
        store.upsert(bookmarkGroup: group)
        store.add(bookmark, to: group)
        #expect(store.bookmarkSnapshots.map(\.id) == store.bookmarks.map(\.id))
        #expect(store.bookmarkGroupSnapshots == [group.snapshot])
    }

    // MARK: - Concurrent Reads

    @Test func `Concurrent off-actor reads of snapshots stay isolated from main-actor model mutations`() async throws {
        let group = BookmarkGroup(name: "Morning", sortOrder: 0)
        let fav = try makeStopBookmark(name: "Home Stop", isFavorite: true)
        fav.groupID = group.id
        fav.sortOrder = 0
        let other = try makeTripBookmark(name: "Evening 49")
        other.groupID = group.id
        other.sortOrder = 1
        other.isFavorite = true

        let snapshots = [fav.snapshot, other.snapshot]
        let groupSnapshots = [group.snapshot]
        let expectedPrimaryID = fav.id
        let expectedStopName = fav.stop.name
        let activeRegionID = regionID

        // Mutate the original reference objects on the main actor while background
        // tasks concurrently query catalogs and resolvers on the captured snapshots.
        async let concurrentQueries: Void = withTaskGroup(of: Void.self) { taskGroup in
            for _ in 0..<25 {
                taskGroup.addTask {
                    let catalogResult = BookmarkControlCatalog.bookmarks(matching: expectedStopName, from: snapshots, regionIdentifier: activeRegionID)
                    #expect(catalogResult.contains(where: { $0.id == expectedPrimaryID }))

                    let resolved = NextBusControlResolver.resolve(
                        bookmarks: snapshots,
                        groups: groupSnapshots,
                        regionIdentifier: activeRegionID,
                        emptyTitle: "Empty",
                        emptySubtitle: "None"
                    )
                    #expect(resolved.bookmarkID == expectedPrimaryID)
                    #expect(resolved.title == "Home Stop")
                    #expect(resolved.subtitle == expectedStopName)

                    let selection = WidgetBookmarkGroupCatalog.favorites(
                        inGroup: nil,
                        bookmarks: snapshots,
                        groups: groupSnapshots,
                        regionIdentifier: activeRegionID
                    )
                    #expect(selection == .bookmarks(snapshots))
                }
            }
        }

        fav.name = "Mutated On Main Actor"
        fav.isFavorite = false
        group.name = "Mutated Group"

        await concurrentQueries
    }

    @Test func `BookmarkDataLoader accepts snapshotProvider and snapshots before background arrival fetch`() async throws {
        let stopBookmark = try makeStopBookmark(name: "Stop 1", isFavorite: true)
        let snapshot = stopBookmark.snapshot

        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(
            URLString: "https://api.pugetsound.onebusaway.org/api/where/arrivals-and-departures-for-stop/\(snapshot.stopID).json",
            with: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_10914.json")
        )

        let application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
        let delegate = RecordingDelegate()
        let loader = BookmarkDataLoader(
            application: application,
            delegate: delegate,
            snapshotProvider: { [snapshot] },
            autoRefreshes: false
        )

        await loader.loadDataAndWait()

        #expect(delegate.updateCount == 1)
        #expect(loader.hasFetchedData(forStopID: snapshot.stopID))
        #expect(!loader.departures(forStopID: snapshot.stopID).isEmpty)
    }

    // MARK: - Widget & Control Resolution

    @Test func `Widget and control resolution use BookmarkSnapshot and BookmarkGroupSnapshot end-to-end`() async throws {
        let groupA = BookmarkGroupSnapshot(name: "Morning", sortOrder: 0)
        let groupB = BookmarkGroupSnapshot(name: "Evening", sortOrder: 1)

        let tripSnapshot = BookmarkSnapshot(
            groupID: groupA.id,
            name: "49 to U District",
            regionIdentifier: regionID,
            stopID: "1_75414",
            stopName: "15th Ave E & E Galer St",
            isFavorite: true,
            sortOrder: 0,
            routeShortName: "49",
            tripHeadsign: "U District",
            routeID: "1_100228"
        )
        let stopSnapshot = BookmarkSnapshot(
            groupID: groupB.id,
            name: "Local Stop",
            regionIdentifier: regionID,
            stopID: "1_10914",
            stopName: "3rd Ave & Pine St",
            isFavorite: false,
            sortOrder: 0
        )

        // Widget group filtering
        let groupSelection = WidgetBookmarkGroupCatalog.favorites(
            inGroup: groupA.id,
            bookmarks: [stopSnapshot, tripSnapshot],
            groups: [groupB, groupA],
            regionIdentifier: regionID
        )
        #expect(groupSelection == .bookmarks([tripSnapshot]))

        // NextBus control resolution
        let controlState = NextBusControlResolver.resolve(
            bookmarks: [stopSnapshot, tripSnapshot],
            groups: [groupB, groupA],
            regionIdentifier: regionID,
            emptyTitle: "Empty",
            emptySubtitle: "Add bookmark"
        )
        #expect(controlState == NextBusControlState(
            bookmarkID: tripSnapshot.id,
            title: "49 to U District",
            subtitle: "49 · U District"
        ))

        // TrackTrip control resolution
        let trackState = TrackTripControlResolver.resolve(
            bookmarks: [stopSnapshot, tripSnapshot],
            groups: [groupB, groupA],
            regionIdentifier: regionID,
            runningActivities: [],
            emptyTitle: "No Trips",
            trackingSubtitle: "Tracking",
            idleSubtitle: "Not Tracking"
        )
        #expect(trackState.bookmarkID == tripSnapshot.id)
        #expect(!trackState.isTracking)

        // Widget arrivals fetch using snapshots
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(
            URLString: "https://www.example.com/api/where/arrivals-and-departures-for-stop/\(stopSnapshot.stopID).json",
            with: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_10914.json")
        )
        dataLoader.mock(
            URLString: "https://www.example.com/api/where/schedule-for-stop/\(stopSnapshot.stopID).json",
            with: Fixtures.loadData(file: "schedule-for-stop_1_75403.json")
        )
        let service = buildRESTService(dataLoader: dataLoader)
        let savedArrivals = makeSavedArrivalsStore()
        let departures = await BookmarkArrivalsLoader(savedArrivals: savedArrivals)
            .departuresByBookmarkKeepingSaved(for: [stopSnapshot], using: service)
        #expect(departures.departures[stopSnapshot.id] != nil)
        #expect(departures.savedAt == nil)
    }
}

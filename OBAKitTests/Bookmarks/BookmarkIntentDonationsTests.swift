//
//  BookmarkIntentDonationsTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import MapKit
import Testing
@testable import OBAKit
@testable import OBAKitCore

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
final class BookmarkIntentDonationsTests {
    private let suiteName = "BookmarkIntentDonationsTests.\(UUID().uuidString)"
    private let defaults: UserDefaults
    private let store: UserDefaultsStore
    private let donor = FakeIntentDonor()
    private var regionID: Int? = 1
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suiteName))
        store = UserDefaultsStore(userDefaults: defaults)
    }

    isolated deinit {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func trip() throws -> Bookmark {
        let arrivals = try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: "arrivals-and-departures-for-stop-1_10914.json")
        let arrival = try #require(arrivals.arrivalsAndDepartures.first)
        let bookmark = try #require(Bookmark(name: "Library", regionIdentifier: 1, arrivalDeparture: arrival, dateCreated: now))
        store.add(bookmark, to: nil)
        return bookmark
    }

    private func service() -> BookmarkIntentDonations {
        BookmarkIntentDonations(
            store: store, userDefaults: defaults,
            regionID: { [weak self] in self?.regionID },
            donor: { [weak self] in self?.donor }
        )
    }

    @Test func `Each explicit open donates an intent without loading departures`() throws {
        let bookmark = try trip()
        let service = service()

        service.opened(bookmark.id)
        #expect(donor.nextDepartures.count == 1)
        #expect(donor.nextDepartures.first?.id == bookmark.id)
        #expect(donor.nextDepartures.first?.name == bookmark.name)

        service.opened(bookmark.id)
        #expect(donor.nextDepartures.count == 2)
    }

    @Test func `An explicit open donates the current bookmark name`() throws {
        let bookmark = try trip()
        let service = service()
        bookmark.name = "Morning commute"
        store.update(bookmark)
        service.opened(bookmark.id)

        let donation = try #require(donor.nextDepartures.first)
        #expect(donation.name == "Morning commute")
    }

    @Test func `Only a stored trip bookmark in the current region can be opened`() throws {
        let trip = try trip()
        let stop = Bookmark(name: "Stop", regionIdentifier: 1, stop: trip.stop, dateCreated: now)
        store.add(stop, to: nil)
        let service = service()
        service.opened(stop.id)
        service.opened(UUID())
        #expect(donor.nextDepartures.isEmpty)
        regionID = 2
        service.opened(trip.id)
        #expect(donor.nextDepartures.isEmpty)
    }

    @Test func `A plain stop link never infers a bookmark from a matching stop`() throws {
        let bookmark = try trip()
        let service = service()
        #expect(service.bookmarkID(for: StopURLData(stopID: bookmark.stopID, regionID: 1)) == nil)
        #expect(service.bookmarkID(for: StopURLData(stopID: bookmark.stopID, regionID: 1, bookmarkID: bookmark.id)) == bookmark.id)
        #expect(service.bookmarkID(for: StopURLData(stopID: "another-stop", regionID: 1, bookmarkID: bookmark.id)) == nil)
        #expect(service.bookmarkID(for: StopURLData(stopID: bookmark.stopID, regionID: 2, bookmarkID: bookmark.id)) == nil)
    }

    @Test func `Shortcut replay associates the activity without donating Track again`() throws {
        let bookmark = try trip()
        let service = service()
        service.tracked(bookmark, activityID: "promoted-stop-activity", donate: false)
        #expect(donor.trackedBookmarks.isEmpty)
        #expect(service.bookmarkID(for: StopURLData(stopID: bookmark.stopID, regionID: 1, activityID: "promoted-stop-activity")) == bookmark.id)

        service.tracked(bookmark, activityID: "new-bookmark-activity", donate: true)
        #expect(donor.trackedBookmarks.map(\.id) == [bookmark.id])
    }

    @Test func `Deletion clears only removed trip bookmarks and their activity associations`() throws {
        let first = try trip()
        let second = try trip()
        let service = service()
        service.tracked(first, activityID: "first", donate: true)
        service.tracked(second, activityID: "second", donate: true)

        first.name = "Renamed"
        store.update(first)
        store.setPinned(true, for: first)
        store.add(first, to: nil, index: 0)
        service.bookmarksChanged()
        #expect(donor.deletedBookmarks.isEmpty)

        store.delete(bookmark: first)
        service.bookmarksChanged()
        #expect(donor.deletedBookmarks == [[first.id]])
        #expect(service.bookmarkID(for: "first") == nil)
        #expect(service.bookmarkID(for: "second") == second.id)
        service.bookmarksChanged()
        #expect(donor.deletedBookmarks.count == 1)
    }

    @Test func `A bookmark tracked and deleted before notifications run is still cleaned up`() throws {
        let service = service()
        let bookmark = try trip()
        service.tracked(bookmark, activityID: "quick-track", donate: true)
        store.delete(bookmark: bookmark)
        service.bookmarksChanged()
        #expect(donor.deletedBookmarks == [[bookmark.id]])
        #expect(service.bookmarkID(for: "quick-track") == nil)
    }

    @Test(arguments: [(false, false), (true, false), (false, true)])
    func `Deleting a custom region cleans only its trip donations after persistence succeeds`(
        deletionFails: Bool, unreadableCatalog: Bool
    ) async throws {
        let retainedRegion = Fixtures.pugetSoundRegion
        let template = Fixtures.customMinneapolisRegion
        func customRegion(id: Int) -> Region {
            Region(
                name: "Custom \(id)", OBABaseURL: template.OBABaseURL,
                coordinateRegion: MKCoordinateRegion(center: template.centerCoordinate, latitudinalMeters: 1000, longitudinalMeters: 1000),
                contactEmail: "contact@example.com", regionIdentifier: id
            )
        }
        let removedRegion = customRegion(id: 1001)
        let otherCustomRegion = customRegion(id: 1002)
        let files = MockRegionsFileStorage(defaultRegions: [retainedRegion])
        files.storedCustomRegions = [removedRegion, otherCustomRegion]
        let location = LocationService(userDefaults: defaults, locationManager: LocationManagerMock())
        let regions = RegionsService(
            apiService: nil, locationService: location, userDefaults: defaults,
            bundledRegionsFilePath: "/unused", apiPath: nil, fileStorage: files
        )
        let arrivals = try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: "arrivals-and-departures-for-stop-1_10914.json")
        let arrival = try #require(arrivals.arrivalsAndDepartures.first)
        func addTrip(in region: Region) throws -> Bookmark {
            let bookmark = try #require(Bookmark(name: "Library", regionIdentifier: region.regionIdentifier, arrivalDeparture: arrival))
            store.add(bookmark, to: nil)
            return bookmark
        }
        let first = try addTrip(in: removedRegion)
        let second = try addTrip(in: removedRegion)
        let retained = try addTrip(in: otherCustomRegion)
        let service = BookmarkIntentDonations(
            store: store, userDefaults: defaults,
            regionID: { regions.currentRegion?.regionIdentifier }, donor: { [donor] in donor },
            regionsService: regions
        )
        regions.currentRegion = removedRegion
        service.tracked(first, activityID: "first", donate: true)
        service.tracked(second, activityID: "second", donate: true)
        regions.currentRegion = otherCustomRegion
        service.tracked(retained, activityID: "retained", donate: true)
        #expect(donor.trackedBookmarks.count == 3)
        regions.currentRegion = retainedRegion

        if deletionFails { files.deleteCustomRegionError = CocoaError(.fileWriteNoPermission) }
        if unreadableCatalog { files.loadCustomRegionsError = CocoaError(.fileReadUnknown) }
        do {
            try await regions.delete(customRegionIdentifier: removedRegion.regionIdentifier)
            #expect(!deletionFails)
        } catch {
            #expect(deletionFails)
            #expect((error as? CocoaError)?.code == .fileWriteNoPermission)
        }

        #expect(donor.deletedBookmarks == (deletionFails ? [] : [[first.id, second.id]]))
        #expect(service.bookmarkID(for: "first") == (deletionFails ? first.id : nil))
        #expect(service.bookmarkID(for: "second") == (deletionFails ? second.id : nil))
        #expect(service.bookmarkID(for: "retained") == retained.id)
        #expect(Set(store.bookmarks.map(\.id)) == [first.id, second.id, retained.id])
        #expect(files.storedCustomRegions.contains { $0.regionIdentifier == removedRegion.regionIdentifier } == deletionFails)
        withExtendedLifetime(service) {}
    }

    @Test(.timeLimit(.minutes(1)))
    func `A successful store deletion notifies the donation service`() async throws {
        let bookmark = try trip()
        let service = service()
        service.tracked(bookmark, activityID: "tracked", donate: false)
        let deleted = AsyncStream<Set<UUID>>.makeStream()
        donor.onDelete = { deleted.continuation.yield($0) }

        store.delete(bookmark: bookmark)
        var iterator = deleted.stream.makeAsyncIterator()
        #expect(await iterator.next() == [bookmark.id])
        #expect(service.bookmarkID(for: "tracked") == nil)
        deleted.continuation.finish()
    }

    @Test func `Deletion waits for an in-flight donation to finish`() async {
        let queue = IntentDonationQueue()
        let gate = DepartureLoadGate()
        var events: [String] = []
        queue.enqueue {
            events.append("donation started")
            _ = await gate.load()
            events.append("donation finished")
        }
        await gate.waitUntilStarted()
        queue.enqueue { events.append("deletion") }
        #expect(events == ["donation started"])
        gate.finish(.noRegion)
        await queue.waitForPendingOperations()
        #expect(events == ["donation started", "donation finished", "deletion"])
    }

    @Test(.timeLimit(.minutes(1)))
    func `A batch removal sends all removed trip IDs in one cleanup request`() async throws {
        let first = try trip()
        let second = try trip()
        let retained = try trip()
        let service = service()
        let deleted = AsyncStream<Set<UUID>>.makeStream()
        donor.onDelete = { deleted.continuation.yield($0) }

        store.bookmarks = [retained]
        NotificationCenter.default.post(name: .bookmarksDidChange, object: store)
        var iterator = deleted.stream.makeAsyncIterator()
        #expect(await iterator.next() == [first.id, second.id])
        #expect(donor.deletedBookmarks.count == 1)
        withExtendedLifetime(service) {}
        deleted.continuation.finish()
    }

    #if DEBUG
    @Test func `Failed bookmark persistence preserves the donation and activity association`() throws {
        let bookmark = try trip()
        let service = service()
        service.tracked(bookmark, activityID: "tracked", donate: false)
        store.simulatedPersistenceError = NSError(domain: "test.persistence", code: 500)

        store.delete(bookmark: bookmark)
        service.bookmarksChanged()

        #expect(store.findBookmark(id: bookmark.id) != nil)
        #expect(donor.deletedBookmarks.isEmpty)
        #expect(service.bookmarkID(for: "tracked") == bookmark.id)
    }
    #endif
}

/// A buffered signal makes the race tests independent of task scheduling and
/// avoids sleeps. Once released, subsequent loads return the same outcome.
@MainActor
private final class DepartureLoadGate {
    private let started = AsyncStream<Void>.makeStream()
    private let response = AsyncStream<NextDeparturesSummary.Outcome>.makeStream()
    private var outcome: NextDeparturesSummary.Outcome?

    func load() async -> NextDeparturesSummary.Outcome {
        if let outcome { return outcome }
        started.continuation.yield(())
        var iterator = response.stream.makeAsyncIterator()
        return await iterator.next() ?? .noRegion
    }

    func waitUntilStarted() async {
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()
    }

    func finish(_ outcome: NextDeparturesSummary.Outcome) {
        self.outcome = outcome
        response.continuation.yield(outcome)
        response.continuation.finish()
    }
}

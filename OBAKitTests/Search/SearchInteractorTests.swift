//
//  SearchInteractorTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import MapKit
import Synchronization
import Testing
@testable import OBAKit
@testable import OBAKitCore

/// What the search list offers for a given query.
@Suite(.serialized)
final class SearchInteractorTests: OBATestCase {

    private var queue: OperationQueue!

    /// `SearchInteractor` holds its delegate weakly, so the suite keeps it alive.
    private var delegate: StubDelegate!

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    @MainActor
    private final class StubDelegate: NSObject, SearchDelegate {
        var shownStops: [Stop] = []
        func performSearch(request: SearchRequest) { }
        func showMapItem(_ mapItem: MKMapItem) { }
        func searchInteractor(_ searchInteractor: SearchInteractor, showStop stop: Stop) {
            shownStops.append(stop)
        }
        func searchInteractor(_ searchInteractor: SearchInteractor, showRoute destination: RouteDestination) { }
        func searchInteractorClearRecentSearches(_ searchInteractor: SearchInteractor) { }
        func searchInteractorClearRecentRoutes(_ searchInteractor: SearchInteractor) { }
        var isVehicleSearchAvailable: Bool { false }
        var offersSearchScopes: Bool { true }
    }

    @MainActor
    private func makeInteractor() -> (SearchInteractor, Application) {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let stub = StubDelegate()
        delegate = stub
        return (SearchInteractor(application: application, delegate: stub), application)
    }

    /// The fixture's stops, tagged with Puget Sound as the API tags them. Recent
    /// stops show only in their own region, and a fixture stop has none.
    private func pugetSoundStops() throws -> [Stop] {
        try stops(regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier)
    }

    private func stops(regionIdentifier: Int) throws -> [Stop] {
        let data = Fixtures.loadData(file: "stops_for_location_seattle.json")
        return try JSONDecoder.RESTDecoder(regionIdentifier: regionIdentifier)
            .decode(RESTAPIResponse<[Stop]>.self, from: data)
            .list
    }

    // MARK: - Empty query

    /// The empty query offers recent *searches* and nothing else — matching the UIKit
    /// panel, which has never surfaced recent stops here.
    @Test @MainActor
    func `An empty query shows recent searches only`() throws {
        let (interactor, application) = makeInteractor()

        let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3)))
        item.name = "Pike Place Market"
        application.userDataStore.addRecentMapItem(item)

        // Present, and deliberately not offered on an empty query.
        let stop = try #require(try pugetSoundStops().first)
        application.userDataStore.addRecentStop(stop, region: Fixtures.pugetSoundRegion)

        interactor.searchModeObjects(text: "")

        #expect(interactor.sections.map(\.id) == [.recentMapItems])
    }

    /// No recent searches means no sections at all, so the view falls through to its
    /// empty state. Recent stops are *not* used as a stand-in.
    @Test @MainActor
    func `An empty query with no recent searches shows nothing`() throws {
        let (interactor, application) = makeInteractor()
        application.userDataStore.deleteAllRecentMapItems()

        let stop = try #require(try pugetSoundStops().first)
        application.userDataStore.addRecentStop(stop, region: Fixtures.pugetSoundRegion)

        interactor.searchModeObjects(text: "")

        #expect(interactor.sections.isEmpty)
    }

    // MARK: - Recent stops

    /// Recent stops are matched against a typed query, which is the only place they
    /// appear.
    @Test @MainActor
    func `A query matches recent stops by name`() throws {
        let (interactor, application) = makeInteractor()
        let stop = try #require(try pugetSoundStops().first)
        application.userDataStore.addRecentStop(stop, region: Fixtures.pugetSoundRegion)

        interactor.searchModeObjects(text: stop.name)

        let section = try #require(interactor.sections.first { $0.id == .recentStops })
        #expect(section.content.map(\.title) == [stop.name])
    }

    /// Recent-stop rows render in a `ForEach`, and stop names repeat across the two
    /// directions of a corner — the row id has to come from the stop, not the title,
    /// or a query matching both drops one of them.
    @Test @MainActor
    func `Recent stops sharing a name get distinct row ids`() throws {
        let (interactor, application) = makeInteractor()

        let stops = try pugetSoundStops()
        let sharedName = try #require(
            Dictionary(grouping: stops, by: \.name).first { $0.value.count > 1 }?.value,
            "Fixture no longer contains two stops sharing a name; pick another fixture."
        )
        for stop in sharedName {
            application.userDataStore.addRecentStop(stop, region: Fixtures.pugetSoundRegion)
        }

        interactor.searchModeObjects(text: try #require(sharedName.first).name)

        let section = try #require(interactor.sections.first { $0.id == .recentStops })
        #expect(section.content.count == sharedName.count)
        #expect(Set(section.content.map(\.id)).count == section.content.count)
    }

    /// Recents and bookmarks are kept for every region the rider has used; only
    /// the current region's show, typed or not.
    @Test(arguments: [false, true]) @MainActor
    func `Stops scope shows only the current region's recent stops and bookmarks`(typed: Bool) throws {
        let (interactor, application) = makeInteractor()
        let region = try #require(application.currentRegion)
        let otherRegionID = region.regionIdentifier + 1000
        let sameNameStops = try #require(
            Dictionary(grouping: try pugetSoundStops(), by: \.name).first { $0.value.count > 1 }?.value,
            "Fixture no longer contains two stops sharing a name; pick another fixture."
        )
        let here = sameNameStops[0]
        let elsewhere = try #require(try stops(regionIdentifier: otherRegionID).first { $0.id == sameNameStops[1].id })

        let store = application.userDataStore
        store.addRecentStop(elsewhere, region: region)
        store.addRecentStop(here, region: region)
        store.add(Bookmark(name: "Elsewhere", regionIdentifier: otherRegionID, stop: elsewhere), to: nil)
        store.add(Bookmark(name: "Here", regionIdentifier: region.regionIdentifier, stop: here), to: nil)

        interactor.searchModeObjects(text: typed ? here.name : "", scope: .stops)

        let recents = try #require(interactor.sections.first { $0.id == .recentStops })
        let bookmarks = try #require(interactor.sections.first { $0.id == .bookmarks })
        #expect(recents.content.map(\.kind.stableIdentifier) == ["recentStop-\(here.id)"])
        #expect(bookmarks.content.map(\.title) == ["Here"])
    }

    // MARK: - Scoping tags

    @Test @MainActor
    func `Stops scope filters quick search to stop number and shows recent stops and bookmarks`() throws {
        let (interactor, application) = makeInteractor()
        let stop = try #require(try pugetSoundStops().first)
        application.userDataStore.addRecentStop(stop, region: Fixtures.pugetSoundRegion)
        let bookmark = Bookmark(name: stop.name, regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop)
        application.userDataStore.add(bookmark, to: nil)

        interactor.searchModeObjects(text: stop.name, scope: .stops)

        let sectionIDs = interactor.sections.map(\.id)
        #expect(sectionIDs.contains(.quickSearch))
        #expect(sectionIDs.contains(.recentStops))
        #expect(sectionIDs.contains(.bookmarks))
        #expect(!sectionIDs.contains(.placemarks))

        let quickSearch = try #require(interactor.sections.first { $0.id == .quickSearch })
        #expect(quickSearch.content.map(\.kind.stableIdentifier) == ["quickSearch-\(SearchType.stopNumber.rawValue)"])
    }

    @Test @MainActor
    func `Stops scope with empty query surfaces recent stops and bookmarks without recent map items`() throws {
        let (interactor, application) = makeInteractor()
        let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3)))
        item.name = "Pike Place Market"
        application.userDataStore.addRecentMapItem(item)

        let stop = try #require(try pugetSoundStops().first)
        application.userDataStore.addRecentStop(stop, region: Fixtures.pugetSoundRegion)

        interactor.searchModeObjects(text: "", scope: .stops)

        #expect(interactor.sections.map(\.id) == [.recentStops])
    }

    @Test @MainActor
    func `Routes scope filters quick search to route and excludes stops, bookmarks, and placemarks`() throws {
        let (interactor, application) = makeInteractor()
        let stop = try #require(try pugetSoundStops().first)
        application.userDataStore.addRecentStop(stop, region: Fixtures.pugetSoundRegion)
        application.mapRegionManager.lastVisibleMapRect = MKMapRect.world

        interactor.searchModeObjects(text: stop.name, scope: .routes)

        #expect(interactor.sections.map(\.id) == [.quickSearch])
        let quickSearch = try #require(interactor.sections.first { $0.id == .quickSearch })
        #expect(quickSearch.content.map(\.kind.stableIdentifier) == ["quickSearch-\(SearchType.route.rawValue)"])
    }

    @Test @MainActor
    func `Places scope filters quick search to address and excludes recent stops and bookmarks`() throws {
        let (interactor, application) = makeInteractor()
        let stop = try #require(try pugetSoundStops().first)
        application.userDataStore.addRecentStop(stop, region: Fixtures.pugetSoundRegion)

        interactor.searchModeObjects(text: stop.name, scope: .places)

        let sectionIDs = interactor.sections.map(\.id)
        #expect(!sectionIDs.contains(.recentStops))
        #expect(!sectionIDs.contains(.bookmarks))
        let quickSearch = try #require(interactor.sections.first { $0.id == .quickSearch })
        #expect(quickSearch.content.map(\.kind.stableIdentifier) == ["quickSearch-\(SearchType.address.rawValue)"])
    }

    @Test @MainActor
    func `Places scope with empty query shows recent map items`() {
        let (interactor, application) = makeInteractor()
        let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3)))
        item.name = "Pike Place Market"
        application.userDataStore.addRecentMapItem(item)

        interactor.searchModeObjects(text: "", scope: .places)

        #expect(interactor.sections.map(\.id) == [.recentMapItems])
    }

    @Test @MainActor
    func `Shortening a place query cancels its pending search`() async throws {
        let (interactor, application) = makeInteractor()
        application.mapRegionManager.lastVisibleMapRect = MKMapRect.world

        interactor.searchModeObjects(text: "ab", scope: .places)
        interactor.searchModeObjects(text: "a", scope: .places)

        try await Task.sleep(for: .milliseconds(500))

        #expect(!interactor.sections.contains { $0.id == .placemarks })
    }

    @Test @MainActor
    func `Routes scope with empty query shows no sections`() {
        let (interactor, application) = makeInteractor()
        let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3)))
        item.name = "Pike Place Market"
        application.userDataStore.addRecentMapItem(item)

        interactor.searchModeObjects(text: "", scope: .routes)

        #expect(interactor.sections.isEmpty)
    }

    // MARK: - Row Icons

    private func systemImageName(_ icon: SearchListRow.Icon?) -> String? {
        guard case .system(let name) = icon else { return nil }
        return name
    }

    @Test @MainActor
    func `Recent stops rows include the recent leading icon`() throws {
        let (interactor, application) = makeInteractor()
        let stop = try #require(try pugetSoundStops().first)
        application.userDataStore.addRecentStop(stop, region: Fixtures.pugetSoundRegion)

        interactor.searchModeObjects(text: stop.name)
        let typedSection = try #require(interactor.sections.first { $0.id == .recentStops })
        #expect(typedSection.content.map { systemImageName($0.icon) } == [Icons.recentTabSymbolName])

        interactor.searchModeObjects(text: "", scope: .stops)
        let emptySection = try #require(interactor.sections.first { $0.id == .recentStops })
        #expect(emptySection.content.map { systemImageName($0.icon) } == [Icons.recentTabSymbolName])
    }

    @Test @MainActor
    func `Bookmark rows include the bookmark leading icon`() throws {
        let (interactor, application) = makeInteractor()
        let stop = try #require(try pugetSoundStops().first)
        let bookmark = Bookmark(name: "Work", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop)
        application.userDataStore.add(bookmark, to: nil)

        interactor.searchModeObjects(text: "Work")
        let typedSection = try #require(interactor.sections.first { $0.id == .bookmarks })
        #expect(typedSection.content.map { systemImageName($0.icon) } == [Icons.bookmarksTabSymbolName])

        interactor.searchModeObjects(text: "", scope: .stops)
        let emptySection = try #require(interactor.sections.first { $0.id == .bookmarks })
        #expect(emptySection.content.map { systemImageName($0.icon) } == [Icons.bookmarksTabSymbolName])
    }

    // MARK: - Cached Stop Code Suggestions

    @MainActor
    private func waitForCachedStopsSection(in interactor: SearchInteractor) async -> SearchListSection? {
        for _ in 0..<100 {
            if let section = interactor.sections.first(where: { $0.id == .cachedStops }) {
                return section
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }

    @Test @MainActor
    func `Typing a stop code prefix surfaces cached stops asynchronously and scopes them out of routes and places`() async throws {
        let (interactor, application) = makeInteractor()
        let stops = try Fixtures.loadSomeStops()
        let region = try #require(application.currentRegion)
        let targetStop = try #require(stops.first { $0.code.count >= 2 })
        let prefix = String(targetStop.code.prefix(3))
        try #require(prefix.count >= 2)

        application.stopCacheRepository?.saveStops(stops, regionId: region.regionIdentifier)

        interactor.searchModeObjects(text: prefix, scope: .stops)
        let cachedSection = try #require(await waitForCachedStopsSection(in: interactor))
        let matchingRow = try #require(cachedSection.content.first { $0.kind.stableIdentifier == "searchResult-\(targetStop.id)" })
        matchingRow.action?()
        #expect(delegate.shownStops.map(\.id) == [targetStop.id])

        interactor.searchModeObjects(text: prefix, scope: .routes)
        #expect(!interactor.sections.contains { $0.id == .cachedStops })

        interactor.searchModeObjects(text: prefix, scope: .places)
        #expect(!interactor.sections.contains { $0.id == .cachedStops })
    }

    @Test @MainActor
    func `Single-character query does not surface cached stop suggestions`() async throws {
        let (interactor, application) = makeInteractor()
        let stops = try Fixtures.loadSomeStops()
        let region = try #require(application.currentRegion)
        let targetStop = try #require(stops.first { !$0.code.isEmpty })
        let oneChar = String(targetStop.code.prefix(1))

        application.stopCacheRepository?.saveStops(stops, regionId: region.regionIdentifier)

        interactor.searchModeObjects(text: oneChar, scope: .stops)
        try await Task.sleep(for: .milliseconds(100))

        #expect(!interactor.sections.contains { $0.id == .cachedStops })
    }

    @Test @MainActor
    func `Rapid query changes ignore stale cached stop lookup results`() async throws {
        let (interactor, application) = makeInteractor()
        let stops = try Fixtures.loadSomeStops()
        let region = try #require(application.currentRegion)
        let targetStop = try #require(stops.first { $0.code.count >= 2 })
        let prefix = String(targetStop.code.prefix(2))

        application.stopCacheRepository?.saveStops(stops, regionId: region.regionIdentifier)

        // Hold the first lookup until the second has started, so the first
        // finishes stale and only the stale-result guard keeps it out.
        let gate = LookupGate(holding: prefix)
        // Frees the held lookup if the test exits before releasing it below.
        defer { gate.release() }
        interactor.cachedStopLookup = { repository, query, regionID, referenceLocation, limit in
            gate.record(query)
            gate.waitIfHeld(query)
            return SearchInteractor.searchCachedStops(
                in: repository,
                query: query,
                regionID: regionID,
                near: referenceLocation,
                limit: limit
            )
        }

        interactor.searchModeObjects(text: prefix, scope: .stops)
        while gate.lookups.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        interactor.searchModeObjects(text: "999999", scope: .stops)
        while gate.lookups.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        gate.release()
        try await Task.sleep(for: .milliseconds(200))

        #expect(!interactor.sections.contains { $0.id == .cachedStops })
        // A stale result that got through would re-run the lookup for the current query.
        #expect(gate.lookups == [prefix, "999999"])
    }

    /// Blocks the lookup for one prefix until released, and records every lookup.
    private nonisolated final class LookupGate: @unchecked Sendable {
        private let held: String
        private let semaphore = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var recorded: [String] = []
        private var released = false

        init(holding held: String) { self.held = held }

        var lookups: [String] { lock.withLock { recorded } }
        func record(_ prefix: String) { lock.withLock { recorded.append(prefix) } }
        func waitIfHeld(_ prefix: String) { if prefix == held { semaphore.wait() } }

        /// Lets the held lookup go. Only the first call signals, so a `defer` can
        /// call it again safely.
        func release() {
            let isFirstRelease = lock.withLock {
                defer { released = true }
                return !released
            }
            if isFirstRelease { semaphore.signal() }
        }
    }

    /// "29" matches seven stops in the fixture and "292" four of them.
    @Test @MainActor
    func `Typing on keeps the cached stop rows until the new lookup replaces them`() async throws {
        let (interactor, application) = makeInteractor()
        let stops = try Fixtures.loadSomeStops()
        let region = try #require(application.currentRegion)
        let stopCache = try #require(application.stopCacheRepository)
        stopCache.saveStops(stops, regionId: region.regionIdentifier)
        let rowIDs = { (prefix: String) in
            stopCache.stops(codePrefix: prefix, regionId: region.regionIdentifier, limit: 20).map { "searchResult-\($0.id)" }
        }
        let shortPrefixRows = rowIDs("29")
        let longPrefixRows = rowIDs("292")
        try #require(shortPrefixRows.count == 7)
        try #require(longPrefixRows.count == 4)

        interactor.searchModeObjects(text: "29", scope: .stops)
        let shortSection = try #require(await waitForCachedStopsSection(in: interactor))
        #expect(shortSection.content.map(\.kind.stableIdentifier) == shortPrefixRows)

        interactor.searchModeObjects(text: "292", scope: .stops)
        let keptSection = try #require(interactor.sections.first { $0.id == .cachedStops })
        #expect(keptSection.content.map(\.kind.stableIdentifier) == shortPrefixRows)

        let cachedRowIDs = { interactor.sections.first { $0.id == .cachedStops }?.content.map(\.kind.stableIdentifier) }
        await poll(until: { cachedRowIDs() == longPrefixRows })
    }

    @Test @MainActor
    func `Typing a stop name surfaces diacritic-folded cached stop suggestions off the main actor`() async throws {
        let (interactor, application) = makeInteractor()
        let region = try #require(application.currentRegion)
        let stopCache = try #require(application.stopCacheRepository)

        let cafeStop = Stop(
            id: "1_cafe_stop",
            name: "Cafe\u{0301} Plaza",
            code: "88001",
            location: CLLocation(latitude: 47.610, longitude: -122.330),
            regionIdentifier: region.regionIdentifier
        )
        let otherStop = Stop(
            id: "1_other_stop",
            name: "Broadway Station",
            code: "88002",
            location: CLLocation(latitude: 47.620, longitude: -122.320),
            regionIdentifier: region.regionIdentifier
        )
        stopCache.saveStops([cafeStop, otherStop], regionId: region.regionIdentifier)

        let ranOffMain = Mutex<[Bool]>([])
        interactor.cachedStopLookup = { repository, query, regionID, referenceLocation, limit in
            ranOffMain.withLock { $0.append(!Thread.isMainThread) }
            return SearchInteractor.searchCachedStops(
                in: repository,
                query: query,
                regionID: regionID,
                near: referenceLocation,
                limit: limit
            )
        }

        interactor.searchModeObjects(text: "cafe", scope: .stops)
        let cachedSection = try #require(await waitForCachedStopsSection(in: interactor))
        #expect(ranOffMain.withLock { $0 } == [true])
        #expect(cachedSection.content.map(\.kind.stableIdentifier) == ["searchResult-\(cafeStop.id)"])

        cachedSection.content.first?.action?()
        #expect(delegate.shownStops.map(\.id) == [cafeStop.id])
    }

    @Test @MainActor
    func `Rapid typing debounces cached stop lookup so intermediate keystrokes do not query`() async throws {
        let (interactor, application) = makeInteractor()
        let region = try #require(application.currentRegion)
        let stopCache = try #require(application.stopCacheRepository)

        let targetStop = Stop(
            id: "1_montlake",
            name: "Montlake Station",
            code: "77001",
            location: CLLocation(latitude: 47.649, longitude: -122.304),
            regionIdentifier: region.regionIdentifier
        )
        stopCache.saveStops([targetStop], regionId: region.regionIdentifier)

        let queries = Mutex<[String]>([])
        interactor.cachedStopLookup = { repository, query, regionID, referenceLocation, limit in
            queries.withLock { $0.append(query) }
            return SearchInteractor.searchCachedStops(
                in: repository,
                query: query,
                regionID: regionID,
                near: referenceLocation,
                limit: limit
            )
        }

        interactor.searchModeObjects(text: "mo", scope: .stops)
        interactor.searchModeObjects(text: "mon", scope: .stops)
        interactor.searchModeObjects(text: "montlake", scope: .stops)

        let cachedSection = try #require(await waitForCachedStopsSection(in: interactor))
        #expect(cachedSection.content.map(\.kind.stableIdentifier) == ["searchResult-\(targetStop.id)"])
        #expect(queries.withLock { $0 } == ["montlake"])
    }

    @Test @MainActor
    func `searchCachedStops merges code prefix and name matches without duplicates and respects limit`() throws {
        let (_, application) = makeInteractor()
        let region = try #require(application.currentRegion)
        let stopCache = try #require(application.stopCacheRepository)

        let codeAndNameStop = Stop(
            id: "1_both",
            name: "Pine St & 3rd Ave",
            code: "pine1",
            location: CLLocation(latitude: 47.611, longitude: -122.337),
            regionIdentifier: region.regionIdentifier
        )
        let nameOnlyStop = Stop(
            id: "1_name",
            name: "Pinehurst Way",
            code: "99001",
            location: CLLocation(latitude: 47.712, longitude: -122.318),
            regionIdentifier: region.regionIdentifier
        )
        stopCache.saveStops([codeAndNameStop, nameOnlyStop], regionId: region.regionIdentifier)

        let merged = SearchInteractor.searchCachedStops(
            in: stopCache,
            query: "pine",
            regionID: region.regionIdentifier,
            near: nil,
            limit: 10
        )
        #expect(merged.map(\.id) == [codeAndNameStop.id, nameOnlyStop.id])

        let capped = SearchInteractor.searchCachedStops(
            in: stopCache,
            query: "pine",
            regionID: region.regionIdentifier,
            near: nil,
            limit: 1
        )
        #expect(capped.map(\.id) == [codeAndNameStop.id])
    }

    /// The tests run inside the OneBusAway app, so `Bundle.main` has its real `OBAKitConfig`.
    /// Checked by the app's identity, not by whether it has acronyms, so that losing
    /// them from the config still fails here.
    @Test(.enabled(if: Bundle.main.bundleIdentifier == "org.onebusaway.iphone", "This app sets no acronyms")) @MainActor
    func `The app's own acronyms find Seattle stops in Puget Sound and nowhere else`() throws {
        let application = buildApplication(
            queue: queue,
            dataLoader: MockDataLoader(testName: name),
            stopSearchAcronyms: Bundle.main.stopSearchAcronyms
        )
        let stub = StubDelegate()
        delegate = stub
        let interactor = SearchInteractor(application: application, delegate: stub)
        let stopCache = try #require(application.stopCacheRepository)

        let pugetSound = Fixtures.pugetSoundRegion.regionIdentifier
        let tampa = 0
        for regionID in [pugetSound, tampa] {
            let stop = Stop(
                id: "\(regionID)_uw",
                name: "University of Washington Station",
                code: "99001",
                location: CLLocation(latitude: 47.65, longitude: -122.30),
                regionIdentifier: regionID
            )
            stopCache.saveStops([stop], regionId: regionID)
        }

        #expect(interactor.cachedStopLookup(stopCache, "UW", pugetSound, nil, 10).map(\.id) == ["\(pugetSound)_uw"])
        #expect(interactor.cachedStopLookup(stopCache, "UW", tampa, nil, 10).isEmpty)
        // The Tampa stop is there to be found: only the acronym isn't known.
        #expect(interactor.cachedStopLookup(stopCache, "Washington", tampa, nil, 10).map(\.id) == ["\(tampa)_uw"])
    }

    // MARK: - Empty region bounds fallback

    @Test @MainActor
    func `Placemark search region falls back to viewport mapRect when currentRegion has empty bounds`() throws {
        let emptyRegion = try Fixtures.makeEmptyBoundsRegion(baseURL: Fixtures.pugetSoundRegion.OBABaseURL.absoluteString)
        try #require(emptyRegion.serviceRect.isNull)

        let seattleViewport = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321),
            latitudinalMeters: 2_000,
            longitudinalMeters: 2_000
        )
        let fallbackRegion = SearchInteractor.placemarkSearchRegion(
            currentRegion: emptyRegion,
            mapRect: MKMapRect(seattleViewport)
        )
        #expect(abs(fallbackRegion.center.latitude - 47.6062) < 0.05)
        #expect(abs(fallbackRegion.center.longitude - (-122.3321)) < 0.05)
        #expect(fallbackRegion.span.latitudeDelta > 0 && fallbackRegion.span.latitudeDelta < 1.0)

        let worldFallback = SearchInteractor.placemarkSearchRegion(currentRegion: emptyRegion, mapRect: .null)
        #expect(CLLocationCoordinate2DIsValid(worldFallback.center))
        #expect(worldFallback.span.latitudeDelta.isFinite && worldFallback.span.latitudeDelta > 0)
        #expect(worldFallback.span.longitudeDelta.isFinite && worldFallback.span.longitudeDelta > 0)

        let pugetRegion = SearchInteractor.placemarkSearchRegion(
            currentRegion: Fixtures.pugetSoundRegion,
            mapRect: MKMapRect(seattleViewport)
        )
        let expectedPuget = MKCoordinateRegion(Fixtures.pugetSoundRegion.serviceRect)
        #expect(abs(pugetRegion.center.latitude - expectedPuget.center.latitude) < 0.001)
        #expect(abs(pugetRegion.span.latitudeDelta - expectedPuget.span.latitudeDelta) < 0.001)
    }

    @Test @MainActor
    func `Placemark filter preserves results when currentRegion has empty bounds`() throws {
        let emptyRegion = try Fixtures.makeEmptyBoundsRegion(baseURL: Fixtures.pugetSoundRegion.OBABaseURL.absoluteString)
        let seattleItem = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)))
        let tokyoItem = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 35.6762, longitude: 139.6503)))

        let unfiltered = SearchInteractor.filterPlacemarks([seattleItem, tokyoItem], in: emptyRegion)
        #expect(unfiltered.count == 2)

        let bounded = SearchInteractor.filterPlacemarks([seattleItem, tokyoItem], in: Fixtures.pugetSoundRegion)
        #expect(bounded.count == 1)
    }
}

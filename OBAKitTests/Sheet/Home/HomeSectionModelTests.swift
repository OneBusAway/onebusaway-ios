//
//  HomeSectionModelTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Combine
import Foundation
import MapKit
import Testing
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
final class HomeSectionModelTests: OBATestCase {

    private var queue: OperationQueue!

    override init() async throws {
        try await super.init()

        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    // MARK: - Helpers

    private func buildApplicationWithRegion(queue: OperationQueue, dataLoader: MockDataLoader) -> Application {
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)

        let locManager = MockAuthorizedLocationManager(
            updateLocation: TestData.mockSeattleLocation,
            updateHeading: TestData.mockHeading
        )
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        locationService.startUpdates()

        let config = makeAppConfig(
            regionsBaseURL: regionsURL,
            apiKey: apiKey,
            appVersion: appVersion,
            userDefaults: userDefaults,
            analytics: AnalyticsMock(),
            queue: queue,
            locationService: locationService,
            bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"),
            regionsAPIPath: regionsAPIPath,
            dataLoader: dataLoader,
            fixedRegionName: Fixtures.pugetSoundRegion.name
        )

        return Application(config: config)
    }

    // MARK: - Nearby

    /// The section caps at its limit and orders by the observer's viewport center.
    @Test @MainActor
    func `Nearby section publishes the nearest stops up to the limit`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)

        dataLoader.mock(data: Fixtures.loadData(file: "stops_for_location_seattle.json")) { request in
            request.url?.path.contains("/api/where/stops-for-location.json") ?? false
        }

        let observer = MapStopsObserver(application: application)
        let region = MKCoordinateRegion(
            center: TestData.mockSeattleLocation.coordinate,
            latitudinalMeters: 5000,
            longitudinalMeters: 5000
        )
        await application.mapRegionManager.requestStops(in: region)
        observer.updateViewport(region)

        let model = HomeNearbyStopsSectionModel(observer: observer, limit: 4)

        #expect(model.stops.count == 4)
        let expected = Stop.nearest(observer.stops, to: region.center, limit: 4).map(\.id)
        #expect(model.stops.map(\.id) == expected)
    }

    /// Zooming out resets the observer, and the section empties with it.
    @Test @MainActor
    func `Nearby section empties when the observer resets`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)

        dataLoader.mock(data: Fixtures.loadData(file: "stops_for_location_seattle.json")) { request in
            request.url?.path.contains("/api/where/stops-for-location.json") ?? false
        }

        let observer = MapStopsObserver(application: application)
        let region = MKCoordinateRegion(
            center: TestData.mockSeattleLocation.coordinate,
            latitudinalMeters: 5000,
            longitudinalMeters: 5000
        )
        await application.mapRegionManager.requestStops(in: region)
        observer.updateViewport(region)

        let model = HomeNearbyStopsSectionModel(observer: observer, limit: 4)
        #expect(!model.stops.isEmpty)

        observer.reset()

        await poll(until: { model.stops.isEmpty }, "the section kept its stops after the reset")
    }

    /// A settle prunes the stops and moves the center in one turn, and the section
    /// picks its rows once, from both.
    @Test @MainActor
    func `One settle picks the nearest stops once`() async throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let observer = MapStopsObserver(application: application)
        let model = HomeNearbyStopsSectionModel(observer: observer, limit: 2)
        var published: [[StopID]] = []
        let subscription = model.$stops.dropFirst().sink { published.append($0.map(\.id)) }
        defer { subscription.cancel() }

        let stops = try Fixtures.loadSomeStops()
        let last = try #require(stops.last)
        observer.mapRegionManager(application.mapRegionManager, stopsUpdated: stops)
        observer.updateViewport(settledRegion(at: last.coordinate))

        let expected = Stop.nearest(stops, to: last.coordinate, limit: 2).map(\.id)
        let unsettled = observer.stops.prefix(2).map(\.id)
        try #require(expected != unsettled, "Precondition: the center must decide which stops are picked")
        await poll(until: { !published.isEmpty }, "the settle never reached the section")
        #expect(published == [expected])
    }

    /// Every pan reaches the section, but the home sheet hears only of new rows.
    @Test @MainActor
    func `A settle that keeps the same nearest stops publishes nothing`() async throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let observer = MapStopsObserver(application: application)
        let stops = try Fixtures.loadSomeStops()
        let (first, last) = (try #require(stops.first), try #require(stops.last))
        observer.mapRegionManager(application.mapRegionManager, stopsUpdated: stops)
        observer.updateViewport(settledRegion(at: first.coordinate))
        let model = HomeNearbyStopsSectionModel(observer: observer, limit: 1)
        var published: [[StopID]] = []
        let subscription = model.$stops.dropFirst().sink { published.append($0.map(\.id)) }
        defer { subscription.cancel() }

        // Started after the model's own observation, so it hears of the nudge after it.
        var heardNudge = false
        let nudge = observeTracking(
            appliesInitial: false,
            track: { _ = observer.viewportCenter },
            apply: { heardNudge = true }
        )
        defer { nudge.cancel() }
        let nudged = CLLocationCoordinate2D(latitude: first.coordinate.latitude + 1e-7, longitude: first.coordinate.longitude)
        observer.updateViewport(settledRegion(at: nudged))
        await poll(until: { heardNudge }, "the nudge was never observed")

        observer.updateViewport(settledRegion(at: last.coordinate))
        await poll(until: { model.stops.map(\.id) == [last.id] }, "the section never followed the map")
        #expect(published == [[last.id]])
    }

    /// The observation holds the observer, and must end with the section.
    @Test @MainActor
    func `The nearby section and its observer are freed together`() async {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        weak var weakObserver: MapStopsObserver?
        weak var weakModel: HomeNearbyStopsSectionModel?

        do {
            let observer = MapStopsObserver(application: application)
            let model = HomeNearbyStopsSectionModel(observer: observer)
            weakObserver = observer
            weakModel = model
            // Once more round the observation, past the value it starts with.
            observer.updateViewport(settledRegion(at: TestData.mockSeattleLocation.coordinate))
            await poll(until: { model.hasSettled }, "the settle never reached the section")
        }

        await poll(until: { weakModel == nil }, "the observation kept the section alive")
        await poll(until: { weakObserver == nil }, "the observation kept the stops observer alive")
    }

    private func settledRegion(at center: CLLocationCoordinate2D) -> MKCoordinateRegion {
        MKCoordinateRegion(center: center, latitudinalMeters: 50_000, longitudinalMeters: 50_000)
    }

    /// Before the first settle there is no center to sort by, so the section
    /// shows the observer's own ordering rather than nothing at all.
    @Test @MainActor
    func `Nearby section falls back to observer order before the first settle`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)

        dataLoader.mock(data: Fixtures.loadData(file: "stops_for_location_seattle.json")) { request in
            request.url?.path.contains("/api/where/stops-for-location.json") ?? false
        }

        let observer = MapStopsObserver(application: application)
        let region = MKCoordinateRegion(
            center: TestData.mockSeattleLocation.coordinate,
            latitudinalMeters: 5000,
            longitudinalMeters: 5000
        )
        await application.mapRegionManager.requestStops(in: region)
        // Deliberately no updateViewport — viewportCenter stays nil.

        let model = HomeNearbyStopsSectionModel(observer: observer, limit: 4)

        #expect(model.stops.map(\.id) == observer.stops.prefix(4).map(\.id))
    }

    // MARK: - Recent

    /// The section caps at its limit and preserves the store's MRU ordering.
    @Test @MainActor
    func `Recent section caps at the limit in most recently used order`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplicationWithRegion(queue: queue, dataLoader: dataLoader)
        let stops = try Fixtures.loadSomeStops()

        // Added oldest-first; the store inserts each at index 0, so the last
        // one added is the first one out.
        for stop in stops.prefix(6) {
            // Production stops receive regionIdentifier from RESTAPIResponse.loadReferences;
            // fixture stops bypass that path, so we assign it here to match production state.
            stop.regionIdentifier = Fixtures.pugetSoundRegion.regionIdentifier
            application.userDataStore.addRecentStop(stop, region: Fixtures.pugetSoundRegion)
        }

        try #require(application.currentRegion != nil)
        try #require(!application.userDataStore.recentStops(in: application.currentRegion).isEmpty)
        let model = HomeRecentStopsSectionModel(application: application, limit: 4)

        #expect(model.stops.count == 4)
        let expected = application.userDataStore
            .recentStops(in: application.currentRegion)
            .prefix(4)
            .map(\.id)
        #expect(model.stops.map(\.id) == Array(expected))
    }

    /// `reload()` picks up a stop added after construction.
    @Test @MainActor
    func `Recent section reload picks up newly added stops`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplicationWithRegion(queue: queue, dataLoader: dataLoader)
        let stops = try Fixtures.loadSomeStops()

        try #require(application.currentRegion != nil)
        let model = HomeRecentStopsSectionModel(application: application, limit: 4)
        #expect(model.stops.isEmpty)

        let stop = try #require(stops.first)
        // Production stops receive regionIdentifier from RESTAPIResponse.loadReferences;
        // fixture stops bypass that path, so we assign it here to match production state.
        stop.regionIdentifier = Fixtures.pugetSoundRegion.regionIdentifier
        application.userDataStore.addRecentStop(stop, region: Fixtures.pugetSoundRegion)
        try #require(!application.userDataStore.recentStops(in: application.currentRegion).isEmpty)
        model.reload()

        #expect(model.stops.map(\.id) == [stop.id])
    }

    // MARK: - Bookmarks

    /// A fixed clock for creation dates. Bookmarks seeded later get later dates,
    /// so "newest" is a property of the test rather than of how fast it runs —
    /// `Date()` inside a loop can land several bookmarks on the same instant.
    private static let seedEpoch = Date(timeIntervalSince1970: 1_700_000_000)

    @MainActor
    private func seedBookmarks(count: Int, application: Application, startingAt offset: Int = 0) throws -> [Bookmark] {
        let stops = try Fixtures.loadSomeStops()
        return (0..<count).map { index in
            let bookmark = Bookmark(
                name: "Bookmark \(offset + index)",
                regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier,
                stop: stops[(offset + index) % stops.count],
                // One minute apart, ascending: the last one seeded is the newest.
                dateCreated: Self.seedEpoch.addingTimeInterval(Double(offset + index) * 60)
            )
            // Deliberately the inverse of creation order, so a test that passes
            // can't be passing because the two happen to agree.
            bookmark.sortOrder = count - index
            application.userDataStore.add(bookmark, to: nil)
            return bookmark
        }
    }

    /// Saved stops fetch too, and an unmocked request is fatal: an old
    /// response, whose one departure has left.
    private func mockStopArrivals(_ dataLoader: MockDataLoader) {
        dataLoader.mock(data: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_75414.json")) { $0.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false }
    }

    /// Thread-safe counter — `MockDataLoader` matches requests off the main actor.
    private final class RequestCounter {
        private let lock = NSLock()
        nonisolated(unsafe) private(set) var count: Int = 0

        nonisolated func increment() {
            lock.lock()
            defer { lock.unlock() }
            count += 1
        }
    }

    /// Real *trip* bookmarks, which fetch their stop's departures the way the
    /// stop bookmarks `seedBookmarks` builds do, and also count down.
    ///
    /// Each bookmark gets its **own stop**, the way `seedBookmarks` does. The
    /// loader fetches a stop once however many bookmarks share it, so bookmarks
    /// at a single stop would collapse into one request and the request counts
    /// below would stop measuring which bookmarks were fetched.
    @MainActor
    private func makeTripBookmarks(count: Int, application: Application, startingAt offset: Int = 0) throws -> [Bookmark] {
        let stopArrivals = try Fixtures.loadRESTAPIPayload(
            type: StopArrivals.self,
            fileName: "arrivals-and-departures-for-stop-1_10914.json"
        )
        let arrivalDeparture = try #require(stopArrivals.arrivalsAndDepartures.first)
        let stops = try Fixtures.loadSomeStops()

        return (0..<count).map { index in
            let bookmark = Bookmark(
                name: "Trip Bookmark \(offset + index)",
                regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier,
                arrivalDeparture: arrivalDeparture,
                stop: stops[(offset + index) % stops.count],
                dateCreated: Self.seedEpoch.addingTimeInterval(Double(offset + index) * 60)
            )
            bookmark.sortOrder = offset + index
            application.userDataStore.add(bookmark, to: nil)
            return bookmark
        }
    }

    /// The preview shows the `limit` most recently created bookmarks, newest
    /// first — not the first `limit` of the user's manual order.
    ///
    /// `seedBookmarks` assigns `sortOrder` as the inverse of creation order, so
    /// this can't pass by the two agreeing.
    @Test @MainActor
    func `Bookmarks section shows the most recently created first`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplicationWithRegion(queue: queue, dataLoader: dataLoader)
        let seeded = try seedBookmarks(count: 6, application: application)

        try #require(application.currentRegion != nil)
        let model = HomeBookmarksSectionModel(application: application, limit: 4)

        #expect(model.rows.count == 4)
        // Bookmarks 5, 4, 3, 2 — the four newest, newest first.
        let expected = seeded.suffix(4).reversed().map(\.id)
        #expect(model.rows.map(\.bookmark.id) == Array(expected))
    }

    /// The whole point of the change: a bookmark created *after* the preview is
    /// already full still shows up, because it's newest — under the old
    /// `sortOrder` ascending rule it was appended last and fell past the cut.
    @Test @MainActor
    func `A newly created bookmark enters an already full preview`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplicationWithRegion(queue: queue, dataLoader: dataLoader)
        mockStopArrivals(dataLoader)
        _ = try seedBookmarks(count: 4, application: application)

        try #require(application.currentRegion != nil)
        let model = HomeBookmarksSectionModel(application: application, limit: 4)
        try #require(model.rows.count == 4)

        let newest = try #require(try seedBookmarks(count: 1, application: application, startingAt: 9).first)
        model.refreshSelection()

        #expect(model.rows.first?.bookmark.id == newest.id)
        #expect(model.rows.count == 4)
    }

    /// Pinned bookmarks lead, then the newest unpinned fill up to the limit.
    @Test @MainActor
    func `Pinned bookmarks come first and unpinned fill the rest`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplicationWithRegion(queue: queue, dataLoader: dataLoader)
        let seeded = try seedBookmarks(count: 6, application: application)

        // Pin the two *oldest*, which newest-first would otherwise never show.
        let pinned = Array(seeded.prefix(2))
        for bookmark in pinned {
            application.userDataStore.setPinned(true, for: bookmark)
        }

        try #require(application.currentRegion != nil)
        let model = HomeBookmarksSectionModel(application: application, limit: 4)

        #expect(model.rows.count == 4)
        // Pins first, newest pin first among them.
        #expect(model.rows.prefix(2).map(\.bookmark.id) == pinned.reversed().map(\.id))
        #expect(model.rows.prefix(2).map(\.isPinned) == [true, true])
        // Then the two newest unpinned.
        #expect(model.rows.dropFirst(2).map(\.bookmark.id) == seeded.suffix(2).reversed().map(\.id))
    }

    /// `limit` is a floor, not a cap: pin more than it and every pin still shows.
    @Test @MainActor
    func `More pinned than the limit shows all of them`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplicationWithRegion(queue: queue, dataLoader: dataLoader)
        let seeded = try seedBookmarks(count: 8, application: application)

        let pinned = Array(seeded.prefix(6))
        for bookmark in pinned {
            application.userDataStore.setPinned(true, for: bookmark)
        }

        try #require(application.currentRegion != nil)
        let model = HomeBookmarksSectionModel(application: application, limit: 4)

        // All six pins, and no unpinned — the limit is already exceeded.
        #expect(model.rows.count == 6)
        #expect(model.rows.map(\.isPinned) == Array(repeating: true, count: 6))
        #expect(Set(model.rows.map(\.bookmark.id)) == Set(pinned.map(\.id)))
    }

    /// Pinning from the row reorders the section without anyone calling reload —
    /// the store posts `.bookmarksDidChange` and the model is already listening.
    @Test @MainActor
    func `Toggling a pin reorders the section through the notification`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplicationWithRegion(queue: queue, dataLoader: dataLoader)
        mockStopArrivals(dataLoader)
        let seeded = try seedBookmarks(count: 6, application: application)

        try #require(application.currentRegion != nil)
        let model = HomeBookmarksSectionModel(application: application, limit: 4)
        // The oldest starts out below the cut.
        let oldest = try #require(seeded.first)
        try #require(!model.rows.contains { $0.bookmark.id == oldest.id })

        model.togglePin(oldest)

        await poll(
            until: { model.rows.first?.bookmark.id == oldest.id },
            "Pinning did not move the bookmark to the top of the section"
        )
        #expect(model.rows.first?.isPinned == true)
    }

    /// Bookmarks stored before `dateCreated` existed all decode as `.distantPast`.
    /// Among those the user's manual order is the only signal left, so the tie
    /// break is `sortOrder` ascending — not reversed along with the dates.
    @Test @MainActor
    func `Legacy bookmarks without a creation date keep their manual order`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplicationWithRegion(queue: queue, dataLoader: dataLoader)
        let stops = try Fixtures.loadSomeStops()

        // `.distantPast` for every one, as a pre-`dateCreated` decode produces.
        let legacy = (0..<3).map { index -> Bookmark in
            let bookmark = Bookmark(
                name: "Legacy \(index)",
                regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier,
                stop: stops[index % stops.count],
                dateCreated: .distantPast
            )
            application.userDataStore.add(bookmark, to: nil)
            return bookmark
        }

        try #require(application.currentRegion != nil)
        let model = HomeBookmarksSectionModel(application: application, limit: 4)

        let sortOrders = model.rows.map(\.bookmark.sortOrder)
        #expect(sortOrders == sortOrders.sorted(), "Same-date bookmarks must stay in manual order")
        #expect(model.rows.map(\.bookmark.id) == legacy.map(\.id))
    }

    /// A second activation inside the staleness window does not re-fetch.
    @Test @MainActor
    func `Bookmarks section skips a repeat load inside the staleness window`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplicationWithRegion(queue: queue, dataLoader: dataLoader)
        mockStopArrivals(dataLoader)
        _ = try seedBookmarks(count: 2, application: application)

        try #require(application.currentRegion != nil)
        let model = HomeBookmarksSectionModel(application: application, limit: 4)
        let start = Date()

        #expect(model.loadIfNeeded(now: start, staleAfter: 30))
        #expect(model.loadIfNeeded(now: start.addingTimeInterval(5), staleAfter: 30) == false)
    }

    /// Once the window lapses, the next activation re-fetches.
    @Test @MainActor
    func `Bookmarks section reloads after the staleness window lapses`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplicationWithRegion(queue: queue, dataLoader: dataLoader)
        mockStopArrivals(dataLoader)
        _ = try seedBookmarks(count: 2, application: application)

        try #require(application.currentRegion != nil)
        let model = HomeBookmarksSectionModel(application: application, limit: 4)
        let start = Date()

        #expect(model.loadIfNeeded(now: start, staleAfter: 30))
        #expect(model.loadIfNeeded(now: start.addingTimeInterval(31), staleAfter: 30))
    }

    /// A failed batch reopens the staleness gate after a short backoff, so a
    /// later activation retries but one straight after the failure doesn't.
    ///
    /// `loadIfNeeded()` has to stamp `lastFetchDate` before the batch resolves —
    /// otherwise two activations in the same run loop would both fetch. That
    /// stamp is only meaningful if the batch succeeded: without the failure
    /// path, a failed fetch left the rows stuck in "Loading…" for the rest of
    /// the 30-second window, and this section has neither the polling timer nor
    /// the pull-to-refresh that rescue the Bookmarks tab.
    @Test @MainActor
    func `Bookmarks section retries a failed batch after a short backoff inside the staleness window`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplicationWithRegion(queue: queue, dataLoader: dataLoader)
        _ = try makeTripBookmarks(count: 1, application: application)

        dataLoader.mock(data: Data(), statusCode: 500) { request in
            request.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false
        }

        try #require(application.currentRegion != nil)
        let start = Date()
        var clock = start
        let model = HomeBookmarksSectionModel(application: application, limit: 4, currentDate: { clock })
        try #require(model.loadIfNeeded(now: start, staleAfter: 30))

        // The batch takes ten seconds to fail, as a slow server's would, so the
        // backoff has to count from the failure, not from when the batch began.
        clock = start.addingTimeInterval(10)
        await model.loader.loadDataAndWait()
        try #require(model.loader.lastBatchHadError, "Precondition: the batch must have failed")

        #expect(
            model.loadIfNeeded(now: start.addingTimeInterval(11), staleAfter: 30) == false,
            "A retry straight after a failed batch must wait out the backoff"
        )
        #expect(
            model.loadIfNeeded(now: start.addingTimeInterval(16), staleAfter: 30),
            "A failed batch must not gate out an activation after the backoff"
        )
    }

    /// The control for the test above: a *successful* batch leaves the gate shut,
    /// so the failure path can't be passing because the gate stopped working.
    @Test @MainActor
    func `Bookmarks section keeps the staleness gate shut after a successful batch`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplicationWithRegion(queue: queue, dataLoader: dataLoader)
        _ = try makeTripBookmarks(count: 1, application: application)

        dataLoader.mock(data: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_75414.json")) { request in
            request.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false
        }

        try #require(application.currentRegion != nil)
        let model = HomeBookmarksSectionModel(application: application, limit: 4)
        let start = Date()
        try #require(model.loadIfNeeded(now: start, staleAfter: 30))

        await model.loader.loadDataAndWait()
        try #require(model.loader.lastBatchHadError == false, "Precondition: the batch must have succeeded")

        #expect(model.loadIfNeeded(now: start.addingTimeInterval(1), staleAfter: 30) == false)
    }

    /// A repeat reload with an unchanged store publishes nothing.
    ///
    /// `activate()` runs on every sheet re-appearance, and the view model
    /// forwards each section's `objectWillChange` as its own — so an
    /// unconditional assignment here would cost a full home-sheet body
    /// evaluation every time the user returned from a stacked sheet.
    @Test @MainActor
    func `Recent section does not republish when the store is unchanged`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let stops = try Fixtures.loadSomeStops()
        let stop = try #require(stops.first)
        stop.regionIdentifier = Fixtures.pugetSoundRegion.regionIdentifier
        application.userDataStore.addRecentStop(stop, region: Fixtures.pugetSoundRegion)

        let model = HomeRecentStopsSectionModel(application: application)
        try #require(model.stops.isEmpty == false)

        let counter = ChangeCounter()
        let cancellable = model.objectWillChange.sink { _ in counter.increment() }
        defer { cancellable.cancel() }

        model.reload()
        model.reload()
        #expect(counter.count == 0, "An unchanged reload must not invalidate observers")

        // A real change still publishes.
        let second = try #require(stops.dropFirst().first)
        second.regionIdentifier = Fixtures.pugetSoundRegion.regionIdentifier
        application.userDataStore.addRecentStop(second, region: Fixtures.pugetSoundRegion)
        model.reload()
        #expect(counter.count == 1, "A changed store must still publish")
    }

    /// The bookmarks counterpart of the test above: rebuilding identical rows
    /// publishes nothing. This runs on every activation *and* on every loader
    /// update, so it's the hotter of the two.
    @Test @MainActor
    func `Bookmarks section does not republish when the rows are unchanged`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplicationWithRegion(queue: queue, dataLoader: dataLoader)
        mockStopArrivals(dataLoader)
        _ = try seedBookmarks(count: 2, application: application)

        try #require(application.currentRegion != nil)
        let model = HomeBookmarksSectionModel(application: application, limit: 4)
        try #require(model.rows.count == 2)

        let counter = ChangeCounter()
        let cancellable = model.objectWillChange.sink { _ in counter.increment() }
        defer { cancellable.cancel() }

        model.refreshSelection()
        model.refreshSelection()
        #expect(counter.count == 0, "An unchanged rebuild must not invalidate observers")

        _ = try seedBookmarks(count: 1, application: application, startingAt: 2)
        model.refreshSelection()
        #expect(counter.count == 1, "A changed selection must still publish")
    }

    /// Thread-safe counter — `objectWillChange` delivery isn't actor-isolated.
    private final class ChangeCounter {
        private let lock = NSLock()
        nonisolated(unsafe) private(set) var count: Int = 0

        nonisolated func increment() {
            lock.lock()
            defer { lock.unlock() }
            count += 1
        }
    }

    /// A changed selection re-fetches even inside the staleness window —
    /// otherwise a newly added bookmark would show blank until the window lapsed.
    @Test @MainActor
    func `Bookmarks section reloads when the selection changes`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplicationWithRegion(queue: queue, dataLoader: dataLoader)
        mockStopArrivals(dataLoader)
        _ = try seedBookmarks(count: 2, application: application)

        try #require(application.currentRegion != nil)
        let model = HomeBookmarksSectionModel(application: application, limit: 4)
        let start = Date()
        #expect(model.loadIfNeeded(now: start, staleAfter: 30))

        _ = try seedBookmarks(count: 1, application: application)

        #expect(model.loadIfNeeded(now: start.addingTimeInterval(1), staleAfter: 30))
    }

    /// A newly added bookmark reaches the section without anyone re-activating
    /// the sheet.
    ///
    /// `UserDefaultsStore.add(_:to:)` posts `.bookmarksDidChange` itself, so
    /// seeding is the trigger — the test doesn't synthesize the notification.
    /// That matters now that the model observes `object: application.userDataStore`
    /// rather than `object: nil`: a hand-rolled global post wouldn't reach it, and
    /// wouldn't be exercising the real path either. Delivery hops to the main
    /// actor, so poll rather than assert immediately.
    @Test @MainActor
    func `Bookmarks section updates when bookmarks did change notification is posted`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplicationWithRegion(queue: queue, dataLoader: dataLoader)
        mockStopArrivals(dataLoader)
        _ = try seedBookmarks(count: 2, application: application)

        try #require(application.currentRegion != nil)
        let model = HomeBookmarksSectionModel(application: application, limit: 4)
        let initialRowCount = model.rows.count
        #expect(initialRowCount == 2)

        _ = try seedBookmarks(count: 1, application: application, startingAt: 2)

        await poll(until: {
            model.rows.count == initialRowCount + 1
        }, "Bookmarks section did not pick up the newly added bookmark after notification")

        #expect(model.rows.count == 3)
    }

    /// Bookmarking a stop while the home sheet is open has to *fetch arrivals*
    /// for the new bookmark, not just add a blank row.
    ///
    /// Regression test. `bookmarksDidChange()` used to call `refreshSelection()`
    /// before `loadIfNeeded()`, which advanced `selection` ahead of the snapshot
    /// `loadIfNeeded()` compares against — so `selectionChanged` was always false
    /// on this path and a bookmark added inside the 30-second staleness window
    /// never got a fetch. Counting requests is what pins it: the row count test
    /// above passes either way, because `refreshSelection()` rebuilds rows on its
    /// own.
    @Test @MainActor
    func `Bookmarks section fetches arrivals for a bookmark added while active`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplicationWithRegion(queue: queue, dataLoader: dataLoader)

        let requestCounter = RequestCounter()
        dataLoader.mock(data: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_75414.json")) { request in
            let matches = request.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false
            if matches { requestCounter.increment() }
            return matches
        }

        _ = try makeTripBookmarks(count: 2, application: application)

        try #require(application.currentRegion != nil)
        let model = HomeBookmarksSectionModel(application: application, limit: 4)
        #expect(model.loadIfNeeded())
        await poll(until: { requestCounter.count == 2 }, "Initial activation did not fetch both bookmarks")

        // A third bookmark arrives while the sheet is up and well inside the
        // staleness window. `add(_:to:)` posts `.bookmarksDidChange`.
        _ = try makeTripBookmarks(count: 1, application: application, startingAt: 2)

        await poll(
            until: { requestCounter.count > 2 },
            "Adding a bookmark did not fetch arrivals — the notification path lost the selection change"
        )
    }

    /// A region switch re-fetches even inside the staleness window.
    ///
    /// Seeded with no bookmarks on purpose: with bookmarks present, moving region
    /// also empties the selection, so `selectionChanged` would carry the test and
    /// the region branch would never be the thing under test.
    @Test @MainActor
    func `Bookmarks section reloads when the region changes`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplicationWithRegion(queue: queue, dataLoader: dataLoader)
        // Selecting a region re-resolves agencies against the new server, and an
        // unstubbed request is a fatal error in `MockDataLoader`.
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.tampaRegion.OBABaseURL)

        try #require(application.currentRegion != nil)
        let model = HomeBookmarksSectionModel(application: application, limit: 4)
        let start = Date()

        #expect(model.loadIfNeeded(now: start, staleAfter: 30))
        #expect(model.selection.isEmpty)
        // Nothing changed, still fresh.
        #expect(model.loadIfNeeded(now: start.addingTimeInterval(1), staleAfter: 30) == false)

        application.regionsService.currentRegion = Fixtures.tampaRegion

        // Selection is still empty, so only the region branch can carry this.
        #expect(model.selection.isEmpty)
        #expect(model.loadIfNeeded(now: start.addingTimeInterval(2), staleAfter: 30))
    }

    /// Home only fetches the bookmarks it shows. A Live Activity for another
    /// bookmark must be left alone rather than told it has no departures.
    @Test @MainActor
    func `Bookmarks section has no arrivals to give for a bookmark it hasn't loaded`() throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let stop = try #require(try Fixtures.loadSomeStops().first)
        let bookmark = Bookmark(name: "Bookmark", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop)

        let model = HomeBookmarksSectionModel(application: application)

        #expect(model.loadedArrivals(for: bookmark) == nil)
    }

    /// Fresh arrivals delivered to the home bookmarks section reload widget timelines
    /// through the production default reload path.
    @Test @MainActor
    func `Home bookmarks section arrivals refresh widget timelines`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplicationWithRegion(queue: queue, dataLoader: dataLoader)
        _ = try makeTripBookmarks(count: 1, application: application)
        await drainMainActor()

        let originalReload = BookmarkWidgetRefresher.defaultReloadKind
        defer { BookmarkWidgetRefresher.defaultReloadKind = originalReload }

        var reloadedKinds: [String] = []
        BookmarkWidgetRefresher.defaultReloadKind = { reloadedKinds.append($0) }

        dataLoader.mock(data: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_75414.json")) { request in
            request.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false
        }

        try #require(application.currentRegion != nil)

        let model = HomeBookmarksSectionModel(application: application, limit: 4)

        let start = Date()
        try #require(model.loadIfNeeded(now: start, staleAfter: 30))

        await model.loader.loadDataAndWait()
        try #require(model.loader.lastBatchHadError == false, "Precondition: the batch must have succeeded")

        #expect(reloadedKinds == WidgetKinds.timelineKinds)
    }

    /// When a batch fails or delivers no arrivals, widget timelines must not be reloaded.
    @Test @MainActor
    func `Home bookmarks section failed batch does not reload widgets`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplicationWithRegion(queue: queue, dataLoader: dataLoader)
        _ = try makeTripBookmarks(count: 1, application: application)
        await drainMainActor()

        let originalReload = BookmarkWidgetRefresher.defaultReloadKind
        defer { BookmarkWidgetRefresher.defaultReloadKind = originalReload }

        var reloadedCount = 0
        BookmarkWidgetRefresher.defaultReloadKind = { _ in reloadedCount += 1 }

        dataLoader.mock(data: Data(), statusCode: 500) { request in
            request.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false
        }

        try #require(application.currentRegion != nil)

        let model = HomeBookmarksSectionModel(application: application, limit: 4)

        let start = Date()
        try #require(model.loadIfNeeded(now: start, staleAfter: 30))

        await model.loader.loadDataAndWait()
        try #require(model.loader.lastBatchHadError, "Precondition: the batch must have failed")

        #expect(reloadedCount == 0)
    }
}

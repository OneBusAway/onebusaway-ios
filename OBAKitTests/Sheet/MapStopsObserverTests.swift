//
//  MapStopsObserverTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import MapKit
import Combine
import Testing
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
final class MapStopsObserverTests: OBATestCase {

    private var queue: OperationQueue!

    override init() async throws {
        try await super.init()

        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    @Test func `Observer publishes stops when the manager loads`() async {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)

        dataLoader.mock(data: Fixtures.loadData(file: "stops_for_location_seattle.json")) { request in
            request.url?.path.contains("/api/where/stops-for-location.json") ?? false
        }

        let observer = MapStopsObserver(application: application)
        #expect(observer.stops.isEmpty)

        let region = MKCoordinateRegion(
            center: TestData.mockSeattleLocation.coordinate,
            latitudinalMeters: 5000,
            longitudinalMeters: 5000
        )
        await application.mapRegionManager.requestStops(in: region)

        #expect(!observer.stops.isEmpty)
    }

    @Test func `Observer skips republish when the stop set is unchanged`() async {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)

        dataLoader.mock(data: Fixtures.loadData(file: "stops_for_location_seattle.json")) { request in
            request.url?.path.contains("/api/where/stops-for-location.json") ?? false
        }

        let observer = MapStopsObserver(application: application)

        let changes = ObservedChangeCounter { _ = observer.stops }

        let region = MKCoordinateRegion(
            center: TestData.mockSeattleLocation.coordinate,
            latitudinalMeters: 5000,
            longitudinalMeters: 5000
        )

        // First load populates the stops (one publish).
        await application.mapRegionManager.requestStops(in: region)
        let firstStops = observer.stops
        #expect(!firstStops.isEmpty)
        #expect(changes.count == 1)

        // Re-loading the same region returns the same stop set; the observer must
        // not republish, so the SwiftUI map doesn't tear down and re-add pins.
        await application.mapRegionManager.requestStops(in: region)
        #expect(changes.count == 1)
        // Stop instances are preserved (identity stable), not swapped for new decodes.
        #expect(observer.stops.first === firstStops.first)
    }

    @Test func `Observer accumulates across regions without a viewport`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let observer = MapStopsObserver(application: application)

        let allStops = try Fixtures.loadSomeStops()
        try #require(allStops.count >= 4, "Need at least 4 fixture stops")
        let regionA = Array(allStops.prefix(2))
        let regionB = Array(allStops.dropFirst(2).prefix(2))

        // No updateViewport → no prune reference → the accumulator only grows.
        observer.mapRegionManager(application.mapRegionManager, stopsUpdated: regionA)
        #expect(Set(observer.stops.map(\.id)) == Set(regionA.map(\.id)))

        observer.mapRegionManager(application.mapRegionManager, stopsUpdated: regionB)
        #expect(Set(observer.stops.map(\.id)) == Set((regionA + regionB).map(\.id)))
    }

    /// The panel lays stop labels out again whenever this moves.
    @Test func `The render version moves when stops arrive and not when they repeat`() async {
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
        let initial = observer.renderVersion

        await application.mapRegionManager.requestStops(in: region)
        let loaded = observer.renderVersion
        #expect(loaded != initial)

        await application.mapRegionManager.requestStops(in: region)
        #expect(observer.renderVersion == loaded)
    }

    /// A stop can keep its ID but gain a route, which widens its pill.
    @Test func `The render version moves when a stop changes under the same ID`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let observer = MapStopsObserver(application: application)
        func stop(routeIDs: [String]) throws -> Stop {
            let stop = try Fixtures.dictionaryToModel(type: Stop.self, dictionary: [
                "id": "1_version", "code": "1", "name": "Pine St", "lat": 47.61, "lon": -122.33,
                "direction": "N", "locationType": 0, "routeIds": routeIDs
            ])
            // Loading references fills `routes`, which the pill label reads.
            stop.routes = try routeIDs.map {
                try Fixtures.dictionaryToModel(type: Route.self, dictionary: [
                    "agencyId": "1", "id": $0, "shortName": $0, "type": Route.RouteType.bus.rawValue
                ])
            }
            return stop
        }

        observer.mapRegionManager(application.mapRegionManager, stopsUpdated: [try stop(routeIDs: ["1_100"])])
        let before = observer.renderVersion
        observer.mapRegionManager(application.mapRegionManager, stopsUpdated: [try stop(routeIDs: ["1_100", "1_200"])])

        #expect(observer.renderVersion != before)
    }

    @Test func `The render version moves when the bookmarks change`() async {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let center = NotificationCenter()
        let observer = MapStopsObserver(application: application, notificationCenter: center)
        let before = observer.renderVersion

        center.post(name: .bookmarksDidChange, object: nil)

        await poll(until: { observer.renderVersion != before }, "a bookmark change never moved the render version")
    }

    @Test func `Observer preserves the instance for a retained ID`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let observer = MapStopsObserver(application: application)

        let allStops = try Fixtures.loadSomeStops()
        try #require(allStops.count >= 3, "Need at least 3 fixture stops")
        let first = Array(allStops.prefix(2))

        observer.mapRegionManager(application.mapRegionManager, stopsUpdated: first)
        let retained = observer.stops.first { $0.id == first[0].id }

        // Feed an overlapping set (first[0] again + a new stop). The retained
        // stop keeps its instance so its on-screen pin isn't rebuilt.
        let overlapping = [first[0], allStops[2]]
        observer.mapRegionManager(application.mapRegionManager, stopsUpdated: overlapping)
        #expect(observer.stops.first { $0.id == first[0].id } === retained)
    }

    @Test func `Reset clears stops`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let observer = MapStopsObserver(application: application)

        let stops = try Fixtures.loadSomeStops()
        try #require(!stops.isEmpty, "Need fixture stops")
        observer.mapRegionManager(application.mapRegionManager, stopsUpdated: stops)
        #expect(!observer.stops.isEmpty)

        observer.reset()
        #expect(observer.stops.isEmpty)
    }

    @Test func `Observer evicts stops beyond the prune radius`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let observer = MapStopsObserver(application: application)

        let allStops = try Fixtures.loadSomeStops()
        try #require(allStops.count >= 3, "Need fixture stops")
        let anchor = try #require(allStops.first)
        let farStop = try #require(
            allStops.max {
                Stop.squaredDistance($0, to: anchor.coordinate) < Stop.squaredDistance($1, to: anchor.coordinate)
            }
        )
        try #require(farStop.id != anchor.id, "Need two fixture stops at distinct coordinates")

        // A tiny viewport at the anchor → 4× band is far smaller than the
        // fixture's spread, so the farthest stop is outside it.
        let tiny = 0.0005
        observer.updateViewport(
            MKCoordinateRegion(
                center: anchor.coordinate,
                span: MKCoordinateSpan(latitudeDelta: tiny, longitudeDelta: tiny)
            )
        )
        observer.mapRegionManager(application.mapRegionManager, stopsUpdated: allStops)

        #expect(observer.stops.map(\.id).contains(anchor.id))
        #expect(!observer.stops.map(\.id).contains(farStop.id))
        #expect(observer.stops.count < allStops.count)
    }

    @Test func `Observer evicts the farthest stops beyond the render cap`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        // Cap of 3 so the fixture set (26) exceeds it.
        let observer = MapStopsObserver(application: application, renderCap: 3)

        let allStops = try Fixtures.loadSomeStops()
        try #require(allStops.count > 3, "Need more fixture stops than the cap")
        let anchor = try #require(allStops.first)

        // A wide viewport so the distance band keeps everything — only the cap
        // evicts, dropping the farthest from the anchor.
        observer.updateViewport(
            MKCoordinateRegion(
                center: anchor.coordinate,
                span: MKCoordinateSpan(latitudeDelta: 1.0, longitudeDelta: 1.0)
            )
        )
        observer.mapRegionManager(application.mapRegionManager, stopsUpdated: allStops)

        #expect(observer.stops.count == 3)
        // The three nearest to the anchor survive (anchor itself is nearest).
        #expect(observer.stops.map(\.id).contains(anchor.id))
        let nearest3 = allStops
            .sorted {
                Stop.squaredDistance($0, to: anchor.coordinate) < Stop.squaredDistance($1, to: anchor.coordinate)
            }
            .prefix(3)
            .map(\.id)
        #expect(Set(observer.stops.map(\.id)) == Set(nearest3))
    }

    /// Panning to a far area emits no `stopsUpdated` (the manager publishes no
    /// empty set), so pruning must run on the viewport change alone — otherwise
    /// the previous area's pins linger outside the bound.
    @Test func `Update viewport prunes far stops without a new stops update`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let observer = MapStopsObserver(application: application)

        let allStops = try Fixtures.loadSomeStops()
        try #require(!allStops.isEmpty, "Need fixture stops")
        let anchor = try #require(allStops.first)

        // Accumulate the fixtures under a viewport that contains them.
        observer.updateViewport(
            MKCoordinateRegion(
                center: anchor.coordinate,
                span: MKCoordinateSpan(latitudeDelta: 1.0, longitudeDelta: 1.0)
            )
        )
        observer.mapRegionManager(application.mapRegionManager, stopsUpdated: allStops)
        #expect(!observer.stops.isEmpty)

        // Pan ~10° away with a tight viewport and NO new stopsUpdated. The
        // prune must run on the viewport change and evict the now-far pins.
        let farCenter = CLLocationCoordinate2D(
            latitude: anchor.coordinate.latitude + 10,
            longitude: anchor.coordinate.longitude + 10
        )
        observer.updateViewport(
            MKCoordinateRegion(
                center: farCenter,
                span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)
            )
        )
        #expect(observer.stops.isEmpty)
    }

    // MARK: - Bookmarks

    @Test func `Observer publishes bookmarks and reloads on change`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)

        let stops = try Fixtures.loadSomeStops()
        try #require(stops.count >= 2, "Need at least 2 fixture stops")
        let regionID = try #require(application.currentRegion?.regionIdentifier)

        // A bookmark saved before the observer exists is seeded at init.
        let seeded = Bookmark(name: "Seeded", regionIdentifier: regionID, stop: stops[0])
        application.userDataStore.add(seeded, to: nil)

        let observer = MapStopsObserver(application: application)
        #expect(observer.bookmarks.map(\.stopID) == [stops[0].id])
        #expect(observer.bookmarkedStopIDs == [stops[0].id])

        // Adding a bookmark posts `.bookmarksDidChange`, delivered on an
        // unspecified queue, and the observer reloads through a main-actor hop.
        // Poll rather than yielding a fixed number of times — the latter is a
        // timing assumption, not a synchronization point.
        let added = Bookmark(name: "Added", regionIdentifier: regionID, stop: stops[1])
        application.userDataStore.add(added, to: nil)
        await poll(
            until: { observer.bookmarkedStopIDs == [stops[0].id, stops[1].id] },
            "the added bookmark never reached bookmarkedStopIDs"
        )
        #expect(observer.bookmarkedStopIDs == [stops[0].id, stops[1].id])

        // Deleting one removes it from the published set.
        application.userDataStore.delete(bookmark: added)
        await poll(
            until: { observer.bookmarkedStopIDs == [stops[0].id] },
            "the deleted bookmark was never removed from bookmarkedStopIDs"
        )
        #expect(observer.bookmarkedStopIDs == [stops[0].id])
    }

    @Test func `Observer delivers each notification once through its stream`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let center = NotificationCenter()
        let observer = MapStopsObserver(application: application, notificationCenter: center)
        // Moves once per reload, even one that finds the same bookmarks.
        let versionBefore = observer.renderVersion

        center.post(name: .bookmarksDidChange, object: nil)
        await poll(until: { observer.renderVersion == versionBefore + 1 }, "the first bookmark notification was not delivered")

        center.post(name: .bookmarksDidChange, object: nil)
        await poll(until: { observer.renderVersion == versionBefore + 2 }, "the second bookmark notification was not delivered")

        #expect(observer.renderVersion == versionBefore + 2)
    }

    @Test func `Observer task does not retain observer after deallocation`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let center = NotificationCenter()
        weak var weakObserver: MapStopsObserver?

        do {
            let observer = MapStopsObserver(application: application, notificationCenter: center)
            weakObserver = observer
        }

        #expect(weakObserver == nil)
    }

    @Test func `Observer dedupes bookmarks by stop`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)

        let stops = try Fixtures.loadSomeStops()
        try #require(!stops.isEmpty, "Need fixture stops")
        let regionID = try #require(application.currentRegion?.regionIdentifier)

        // Two bookmarks for the same stop must yield one annotation; the last
        // one wins, matching the UIKit path's `bookmarksHash`.
        application.userDataStore.add(Bookmark(name: "First", regionIdentifier: regionID, stop: stops[0]), to: nil)
        application.userDataStore.add(Bookmark(name: "Second", regionIdentifier: regionID, stop: stops[0]), to: nil)

        let observer = MapStopsObserver(application: application)
        #expect(observer.bookmarks.count == 1)
        #expect(observer.bookmarks.first?.name == "Second")
    }

    /// The settled viewport's center is published so consumers can sort by it.
    @Test @MainActor
    func `Update viewport publishes its center`() async {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)

        let observer = MapStopsObserver(application: application)
        #expect(observer.viewportCenter == nil)

        let region = MKCoordinateRegion(
            center: TestData.mockSeattleLocation.coordinate,
            latitudinalMeters: 5000,
            longitudinalMeters: 5000
        )
        observer.updateViewport(region)

        #expect(observer.viewportCenter?.latitude == region.center.latitude)
        #expect(observer.viewportCenter?.longitude == region.center.longitude)
    }

    /// Zooming out clears the center along with the stops, so a stale center
    /// can't outlive the render set it was ordering.
    @Test @MainActor
    func `Reset clears the viewport center`() async {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)

        let observer = MapStopsObserver(application: application)
        observer.updateViewport(MKCoordinateRegion(
            center: TestData.mockSeattleLocation.coordinate,
            latitudinalMeters: 5000,
            longitudinalMeters: 5000
        ))
        #expect(observer.viewportCenter != nil)

        observer.reset()

        #expect(observer.viewportCenter == nil)
    }

    /// A re-fired settle at the same center publishes nothing.
    ///
    /// `CLLocationCoordinate2D` isn't `Equatable`, so `@Observable` won't drop a
    /// same-value write on its own — without the explicit guard in
    /// `updateViewport`, every settle would have the nearby section sort its stops
    /// again. The map re-serves the same region often enough that the rest of this
    /// class is built around not republishing on a no-op.
    @Test @MainActor
    func `Repeat settle at the same center does not republish`() async {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)

        let observer = MapStopsObserver(application: application)
        let region = MKCoordinateRegion(
            center: TestData.mockSeattleLocation.coordinate,
            latitudinalMeters: 5000,
            longitudinalMeters: 5000
        )
        observer.updateViewport(region)

        let counter = changeCounter(for: observer)

        observer.updateViewport(region)
        #expect(counter.count == 0, "A same-center settle must not invalidate observers")

        // A real move still publishes.
        observer.updateViewport(MKCoordinateRegion(
            center: CLLocationCoordinate2D(
                latitude: region.center.latitude + 0.1,
                longitude: region.center.longitude
            ),
            latitudinalMeters: 5000,
            longitudinalMeters: 5000
        ))
        #expect(counter.count == 1, "A moved center must still publish")
    }

    /// A repeated `reset()` publishes nothing.
    ///
    /// `MapPanelRootView.onMapCameraChange(frequency: .onEnd)` calls `reset()` on
    /// the zoomed-out branch of *every* settle, not only on the zoom-out
    /// transition. `CLLocationCoordinate2D` isn't `Equatable`, so without the
    /// explicit nil guard each pan while zoomed out would reach
    /// `HomeNearbyStopsSectionModel`. This is the `reset()` counterpart of
    /// `Repeat settle at the same center does not republish`.
    @Test @MainActor
    func `Repeat reset does not republish`() async {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)

        let observer = MapStopsObserver(application: application)
        observer.updateViewport(MKCoordinateRegion(
            center: TestData.mockSeattleLocation.coordinate,
            latitudinalMeters: 5000,
            longitudinalMeters: 5000
        ))
        observer.reset()
        #expect(observer.viewportCenter == nil)

        let counter = changeCounter(for: observer)

        observer.reset()
        observer.reset()
        #expect(counter.count == 0, "A repeated reset must not invalidate observers")
    }

    /// Counts changes to anything the panel or the home sheet can observe.
    private func changeCounter(for observer: MapStopsObserver) -> ObservedChangeCounter {
        ObservedChangeCounter {
            _ = observer.stops
            _ = observer.renderStops
            _ = observer.renderVersion
            _ = observer.bookmarks
            _ = observer.viewportCenter
            _ = observer.hasSettledOnce
        }
    }

    /// A settle after `reset()` changes the center, the flag or both, and the home
    /// sheet's Nearby index reads the center without following it.
    @Test func `The unobserved center matches the observed one without following it`() {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let observer = MapStopsObserver(application: application)
        let counter = ObservedChangeCounter { _ = observer.unobservedViewportCenter }

        observer.updateViewport(MKCoordinateRegion(
            center: TestData.mockSeattleLocation.coordinate,
            latitudinalMeters: 5000,
            longitudinalMeters: 5000
        ))
        #expect(observer.unobservedViewportCenter?.latitude == observer.viewportCenter?.latitude)
        #expect(observer.unobservedViewportCenter?.longitude == observer.viewportCenter?.longitude)

        observer.reset()
        #expect(observer.unobservedViewportCenter == nil)
        #expect(counter.count == 0)
    }

    /// The panel's map moves on this. Before it, picking a region in More left
    /// the map, and the stops request, on the old city.
    @Test func `Changing region tells the panel which region it is now`() {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let observer = MapStopsObserver(application: application)
        var received: [Region] = []
        let subscription = observer.regionChanged.sink { received.append($0) }
        defer { subscription.cancel() }

        // Called as `RegionsService` calls it: setting `currentRegion` for real
        // would rebuild the API service and fetch from the new region.
        observer.regionsService(application.regionsService, updatedRegion: Fixtures.pugetSoundRegion)

        #expect(received.map(\.regionIdentifier) == [Fixtures.pugetSoundRegion.regionIdentifier])

        // An event, not state: a later subscriber hears nothing until the next change.
        var late: [Region] = []
        let lateSubscription = observer.regionChanged.sink { late.append($0) }
        defer { lateSubscription.cancel() }
        #expect(late.isEmpty)
    }

    @Test func `Observer priority cap preserves high-frequency stops and does not charge bookmarked stops against renderCap`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let regionID = try #require(application.currentRegion?.regionIdentifier)

        let center = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)
        let nearLowFreqA = Stop(
            id: "near_low_a",
            name: "Near Low A",
            location: CLLocation(latitude: center.latitude, longitude: center.longitude),
            routeIDs: ["r1"]
        )
        let nearLowFreqB = Stop(
            id: "near_low_b",
            name: "Near Low B",
            location: CLLocation(latitude: center.latitude + 0.005, longitude: center.longitude + 0.005),
            routeIDs: ["r1"]
        )
        let midHighFreq = Stop(
            id: "mid_high",
            name: "Mid High",
            location: CLLocation(latitude: center.latitude + 0.01, longitude: center.longitude + 0.01),
            routeIDs: ["r1", "r2", "r3", "r4"]
        )
        let edgeBookmarked = Stop(
            id: "edge_bm",
            name: "Edge Bookmark",
            location: CLLocation(latitude: center.latitude + 0.04, longitude: center.longitude + 0.04),
            routeIDs: ["r1"]
        )

        application.userDataStore.add(Bookmark(name: "BM", regionIdentifier: regionID, stop: edgeBookmarked), to: nil)

        // renderCap of 2 applies to non-bookmarked rendered stops: midHighFreq + nearLowFreqA
        // fill the 2 renderStops slots while edgeBookmarked is kept in stops/bookmarks without
        // stealing a slot from renderStops.
        let observer = MapStopsObserver(application: application, renderCap: 2)
        observer.updateViewport(MKCoordinateRegion(
            center: center,
            span: MKCoordinateSpan(latitudeDelta: 0.2, longitudeDelta: 0.2)
        ))
        observer.mapRegionManager(
            application.mapRegionManager,
            stopsUpdated: [nearLowFreqA, nearLowFreqB, midHighFreq, edgeBookmarked]
        )

        #expect(Set(observer.renderStops.map(\.id)) == ["mid_high", "near_low_a"])
        #expect(Set(observer.stops.map(\.id)) == ["edge_bm", "mid_high", "near_low_a"])
        #expect(observer.bookmarks.contains { $0.stopID == edgeBookmarked.id })
    }

    @Test func `Observer keeps on-screen standard stops at viewport center when off-screen high-frequency stops exceed renderCap`() {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)

        let center = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)
        let viewport = MKCoordinateRegion(
            center: center,
            span: MKCoordinateSpan(latitudeDelta: 0.04, longitudeDelta: 0.04)
        )

        // 10 standard (<4 routes) stops right at viewport center (inside 1.0x viewport).
        var centerStandardIDs: Set<StopID> = []
        var stops: [Stop] = []
        for i in 0..<10 {
            let id = "center_std_\(i)"
            centerStandardIDs.insert(id)
            stops.append(Stop(
                id: id,
                name: "Center Standard \(i)",
                location: CLLocation(
                    latitude: center.latitude + Double(i) * 0.0005,
                    longitude: center.longitude
                ),
                routeIDs: ["r1", "r2"]
            ))
        }

        // 450 high-frequency (>=4 routes) stops outside the 1.0x viewport
        // (half-span 0.02) but inside the default 4.0x prune band (half-span 0.08).
        for i in 0..<450 {
            let latOffset = 0.025 + (Double(i) / 450.0) * 0.05
            stops.append(Stop(
                id: "offscreen_hf_\(i)",
                name: "Offscreen HF \(i)",
                location: CLLocation(latitude: center.latitude + latOffset, longitude: center.longitude),
                routeIDs: ["r1", "r2", "r3", "r4"]
            ))
        }

        let observer = MapStopsObserver(application: application)
        observer.updateViewport(viewport)
        observer.mapRegionManager(application.mapRegionManager, stopsUpdated: stops)

        let renderedIDs = Set(observer.renderStops.map(\.id))
        #expect(observer.renderStops.count == 400)
        #expect(centerStandardIDs.isSubset(of: renderedIDs))
        #expect(centerStandardIDs.isSubset(of: Set(observer.stops.map(\.id))))
    }

    @Test func `Observer culls 15,000 synthetic stops to renderCap without dropping bookmarked stops`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let regionID = try #require(application.currentRegion?.regionIdentifier)

        let center = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)
        let cols = 123
        let span = 0.5
        let step = span / Double(cols - 1)
        var stops: [Stop] = []
        stops.reserveCapacity(15_000)
        for i in 0..<15_000 {
            let row = i / cols
            let col = i % cols
            let lat = (center.latitude - span * 0.5) + Double(row) * step
            let lon = (center.longitude - span * 0.5) + Double(col) * step
            stops.append(Stop(
                id: "s_\(i)",
                name: "Stop \(i)",
                location: CLLocation(latitude: lat, longitude: lon),
                routeIDs: i % 40 == 0 ? ["r1", "r2", "r3", "r4"] : ["r1"]
            ))
        }

        let bookmarkedStop = stops[0]
        application.userDataStore.add(Bookmark(name: "Saved Edge", regionIdentifier: regionID, stop: bookmarkedStop), to: nil)

        let observer = MapStopsObserver(application: application, renderCap: 400)
        observer.updateViewport(MKCoordinateRegion(
            center: center,
            span: MKCoordinateSpan(latitudeDelta: 0.6, longitudeDelta: 0.6)
        ))
        observer.mapRegionManager(application.mapRegionManager, stopsUpdated: stops)

        #expect(observer.renderStops.count == 400)
        #expect(!observer.renderStops.contains { $0.id == bookmarkedStop.id })
        #expect(observer.stops.contains { $0.id == bookmarkedStop.id })
        #expect(observer.bookmarks.contains { $0.stopID == bookmarkedStop.id })
    }
}

//
//  MapRegionManagerTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Combine
import Foundation
import MapKit
import CoreLocation
@testable import OBAKit
@testable import OBAKitCore
import Testing

// swiftlintXdisable force_try

@Suite(.serialized)
final class MapRegionManagerTests: OBATestCase {
    var queue: OperationQueue!
    private var window: UIWindow?

    @MainActor
    private final class PrepareForReuseCountingStopAnnotationView: StopAnnotationView {
        var prepareForReuseCount = 0

        override func prepareForReuse() {
            prepareForReuseCount += 1
            super.prepareForReuse()
        }
    }

    override init() async throws {
        try await super.init()

        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
        // A key window left visible stays alive after the test, and keeps the map
        // and the manager it hosts alive with it.
        window?.isHidden = true
    }

    private var regionsFilePath: String { Bundle.main.path(forResource: "regions", ofType: "json")! }

    private func makeConfig(locationService: LocationService, bundledRegionsPath: String, dataLoader: MockDataLoader) -> AppConfig {
        makeAppConfig(
            regionsBaseURL: regionsURL,
            apiKey: apiKey,
            appVersion: appVersion,
            userDefaults: userDefaults,
            analytics: AnalyticsMock(),
            queue: queue,
            locationService: locationService,
            bundledRegionsFilePath: bundledRegionsPath,
            regionsAPIPath: regionsPath,
            dataLoader: dataLoader,
            stopCacheDatabase: makeStopCacheDatabase()
        )
    }

    @Test func initialization() {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)

        let agencyAlertsData = Fixtures.loadData(file: "puget_sound_alerts.pb")
        dataLoader.mock(data: agencyAlertsData) { (request) -> Bool in
            request.url!.absoluteString.contains("api/gtfs_realtime/alerts-for-agency")
        }

        let locManager = AuthorizableLocationManagerMock(updateLocation: TestData.mockSeattleLocation, updateHeading: TestData.mockHeading)
        let locationService = LocationService(userDefaults: UserDefaults(), locationManager: locManager)

        let config = makeConfig(locationService: locationService, bundledRegionsPath: regionsFilePath, dataLoader: dataLoader)

        let application = Application(config: config)
        let mgr = MapRegionManager(application: application)

        #expect(mgr.mapView.showsScale)

        // Disable traffic in the Simulator to work around a bug in Xcode 11 and 12
        // where the console spews hundreds of error messages that read:
        // "Compiler error: Invalid library file"
        //
        // https://stackoverflow.com/a/63176707
        #if targetEnvironment(simulator)
        #expect(!mgr.mapView.showsTraffic)
        #else
        #expect(mgr.mapView.showsTraffic)
        #endif
    }

    /// When `currentRegion` is nil, `visibleMapRect` also returns `nil`.
    @Test func `Visible map rect nil region`() {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)

        let locManager = AuthorizableLocationManagerMock(updateLocation: TestData.mockSeattleLocation, updateHeading: TestData.mockHeading)
        let locationService = LocationService(userDefaults: UserDefaults(), locationManager: locManager)

        dataLoader.mock(data: Fixtures.loadData(file: "puget_sound_alerts.pb")) { (request) -> Bool in
            request.url!.absoluteString.contains("api/gtfs_realtime/alerts-for-agency")
        }

        let config = makeConfig(locationService: locationService, bundledRegionsPath: regionsFilePath, dataLoader: dataLoader)

        let application = Application(config: config)
        let mgr = MapRegionManager(application: application)
        #expect(application.currentRegion == nil)
        #expect(mgr.lastVisibleMapRect == nil)
    }

    // MARK: - Zoom-In Warning Threshold

    /// The shared zoom-in-warning predicate (used by both the UIKit map's
    /// `zoomInStatus` and the SwiftUI `MapPanelRootView`) shows the warning only
    /// when the visible map rect is taller than the stop-loading threshold.
    @Test func `Should show zoom in warning threshold behavior`() {
        // Comfortably above the 40,000-point threshold → warn.
        #expect(MapRegionManager.shouldShowZoomInWarning(forVisibleMapRectHeight: 100_000) == true)
        // Comfortably below → no warning.
        #expect(MapRegionManager.shouldShowZoomInWarning(forVisibleMapRectHeight: 10_000) == false)
        // Exactly at the threshold is not "too far out".
        #expect(MapRegionManager.shouldShowZoomInWarning(forVisibleMapRectHeight: 40_000) == false)
    }

    // MARK: - Zoom-In Warning Delivery

    /// Records what the map told its delegates about the zoom warning.
    @MainActor
    private final class ZoomStatusRecorder: NSObject, MapRegionDelegate {
        var statuses: [Bool] = []
        func mapRegionManagerShowZoomInStatus(_ manager: MapRegionManager, showStatus: Bool) {
            statuses.append(showStatus)
        }
    }

    /// A manager whose map is a real size — `visibleMapRect` is meaningless on a
    /// zero-frame map view.
    private func makeSizedManager() -> MapRegionManager {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)

        let locManager = AuthorizableLocationManagerMock(
            updateLocation: TestData.mockSeattleLocation,
            updateHeading: TestData.mockHeading
        )
        let locationService = LocationService(userDefaults: UserDefaults(), locationManager: locManager)
        let config = makeConfig(locationService: locationService, bundledRegionsPath: regionsFilePath, dataLoader: dataLoader)

        let manager = MapRegionManager(application: Application(config: config))
        manager.mapView.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
        return manager
    }

    /// Puts the manager into the state a route search leaves it in: exactly one
    /// result, which suppresses stop reloading. A bare object rather than a real
    /// `StopsForRoute` — every concrete result type either moves the camera or
    /// clears `searchResponse` on the next run loop, and neither is what this
    /// test is about. The `results.count == 1` shape is the whole trigger.
    private func displaySingleSearchResult(on manager: MapRegionManager) {
        manager.searchResponse = SearchResponse(
            request: SearchRequest(query: "10", type: .route),
            results: [NSObject()],
            boundingRegion: nil,
            error: nil
        )
    }

    /// The pill states something about the current zoom, so it has to be
    /// re-derived on every camera settle — including while a search result is
    /// displayed.
    ///
    /// A route search suppresses stop reloading and never clears
    /// `searchResponse` on its own (unlike the stop and map-item cases, which
    /// clear it on the next run loop). So a warning updated *after* that
    /// suppression guard freezes at whatever it was when the search began, and
    /// "Zoom in for stops" sits over a fully zoomed-in map showing the route's
    /// own stops. The SwiftUI map already orders this correctly; see
    /// `MapPanelRootView.onMapCameraChange`.
    @MainActor
    @Test func `A camera settle updates the zoom warning even while a search result is displayed`() {
        let manager = makeSizedManager()
        let recorder = ZoomStatusRecorder()
        manager.addDelegate(recorder)
        displaySingleSearchResult(on: manager)

        // Zoomed in far enough that stops load: the warning must come down.
        manager.mapView.visibleMapRect = MKMapRect(
            origin: MKMapPoint(TestData.mockSeattleLocation.coordinate),
            size: MKMapSize(width: 10_000, height: 10_000)
        )
        manager.mapView(manager.mapView, regionDidChangeAnimated: false)

        #expect(recorder.statuses.last == false)
    }

    /// The same ordering in the other direction: panning out to region scale
    /// while a search result is up must still raise the warning.
    @MainActor
    @Test func `A settle past the threshold raises the zoom warning while a search result is displayed`() {
        let manager = makeSizedManager()
        let recorder = ZoomStatusRecorder()
        manager.addDelegate(recorder)
        displaySingleSearchResult(on: manager)

        manager.mapView.visibleMapRect = MKMapRect(
            origin: MKMapPoint(TestData.mockSeattleLocation.coordinate),
            size: MKMapSize(width: 500_000, height: 500_000)
        )
        manager.mapView(manager.mapView, regionDidChangeAnimated: false)

        #expect(recorder.statuses.last == true)
    }

    // MARK: - Explicit-region stop loading

    @Test func `Request stops in region populates stops`() async {
        let dataLoader = MockDataLoader(testName: name)
        let application = makeSeattleApplication(dataLoader: dataLoader)
        let mgr = MapRegionManager(application: application)
        let region = MKCoordinateRegion(
            center: TestData.mockSeattleLocation.coordinate,
            latitudinalMeters: 5000,
            longitudinalMeters: 5000
        )

        await mgr.requestStops(in: region)

        #expect(!mgr.stops.isEmpty)
    }

    /// The Map sheet's Routes on Map list reads `stops` through `MapSheetModel`,
    /// which must re-render when they land — not only when the zoom gate flips,
    /// or an open list keeps showing whatever was in memory before.
    @Test func `Map sheet model refreshes Routes on Map when stops arrive`() async {
        let dataLoader = MockDataLoader(testName: name)
        let application = makeSeattleApplication(dataLoader: dataLoader)
        let mgr = MapRegionManager(application: application)
        let model = MapSheetModel(mapRegionManager: mgr, mapViewModel: MapViewModel(application: application)) { _ in }
        #expect(model.routeFilterContent == .noRoutes)

        var changeCount = 0
        let subscription = model.objectWillChange.sink { changeCount += 1 }
        defer { subscription.cancel() }

        await mgr.requestStops(in: MKCoordinateRegion(
            center: TestData.mockSeattleLocation.coordinate,
            latitudinalMeters: 5000,
            longitudinalMeters: 5000
        ))

        #expect(changeCount > 0)
        guard case .routes(let routes) = model.routeFilterContent else {
            Issue.record("Expected routes once stops loaded, got \(model.routeFilterContent)")
            return
        }
        #expect(!routes.isEmpty)
    }

    @Test func `Schedule stops request debounced load populates stops`() async {
        let dataLoader = MockDataLoader(testName: name)
        let application = makeSeattleApplication(dataLoader: dataLoader)
        let mgr = MapRegionManager(application: application)
        // Centered on the fixture stops (~2.8km north of the mock device
        // location) so the region-width cache serve actually covers them.
        let region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 47.653, longitude: -122.308),
            latitudinalMeters: 8000,
            longitudinalMeters: 8000
        )

        // Rapid succession: only the last should survive the debounce.
        mgr.scheduleStopsRequest(in: region)
        mgr.scheduleStopsRequest(in: region)

        await poll(until: { !mgr.stops.isEmpty }, "debounced stop load never landed")
        #expect(!mgr.stops.isEmpty)
    }

    // MARK: - Cache-First Serve

    /// Records every `stopsUpdated` delivery so a test can inspect the order in
    /// which stop sets are published (cache-first, then network).
    @MainActor
    private final class StopsRecorder: NSObject, MapRegionDelegate {
        var deliveries: [[Stop]] = []
        func mapRegionManager(_ manager: MapRegionManager, stopsUpdated stops: [Stop]) {
            deliveries.append(stops)
        }
    }

    /// Builds an application whose `currentRegion` is Puget Sound (regionId 1),
    /// with the Seattle stops fixture mocked for any stops-for-location request.
    /// `retryPolicy` as `DestinationStopPickerControllerTests` uses it: a test about
    /// a failure, not about retrying it, passes `.disabled`.
    private func makeSeattleApplication(dataLoader: MockDataLoader, retryPolicy: RetryPolicy = .standard) -> Application {
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)

        dataLoader.mock(data: Fixtures.loadData(file: "stops_for_location_seattle.json")) { request in
            request.url?.path.contains("/api/where/stops-for-location.json") ?? false
        }

        let locManager = MockAuthorizedLocationManager(
            updateLocation: TestData.mockSeattleLocation,
            updateHeading: TestData.mockHeading
        )
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)

        let config = makeAppConfig(
            regionsBaseURL: regionsURL,
            apiKey: apiKey,
            appVersion: appVersion,
            userDefaults: userDefaults,
            analytics: AnalyticsMock(),
            queue: queue,
            locationService: locationService,
            bundledRegionsFilePath: regionsFilePath,
            regionsAPIPath: regionsPath,
            dataLoader: dataLoader,
            fixedRegionName: Fixtures.pugetSoundRegion.name,
            stopCacheDatabase: makeStopCacheDatabase(),
            retryPolicy: retryPolicy
        )
        return Application(config: config)
    }

    /// A region that genuinely has no stops must publish the empty set rather
    /// than leaving the previous region's stops in place: a stale set would put
    /// the wrong region's stops on the map. Distinct from a nil `apiService`,
    /// where nothing was fetched and nothing should be published.
    @Test func `Schedule stops request publishes an empty set for a region with no stops`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = makeSeattleApplication(dataLoader: dataLoader)
        let mgr = MapRegionManager(application: application)

        let populated = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 47.653, longitude: -122.308),
            latitudinalMeters: 8000,
            longitudinalMeters: 8000
        )
        await mgr.requestStops(in: populated)
        #expect(!mgr.stops.isEmpty)

        // Now answer every stops request with an empty list, as the server does
        // for a region with no transit, and settle somewhere far from the cache.
        // `replaceMappedResponses` swaps atomically — clearing then re-mocking
        // would leave a window in which an in-flight request hits `fatalError`.
        dataLoader.replaceMappedResponses { loader in
            self.stubRegions(dataLoader: loader)
            self.stubAgenciesWithCoverage(dataLoader: loader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
            Fixtures.stubAllAgencyAlerts(dataLoader: loader)
            loader.mock(data: Fixtures.loadData(file: "stops_for_location_outofrange.json")) { request in
                request.url?.path.contains("/api/where/stops-for-location.json") ?? false
            }
        }
        let empty = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 46.5, longitude: -123.5),
            latitudinalMeters: 5000,
            longitudinalMeters: 5000
        )

        mgr.scheduleStopsRequest(in: empty)

        await poll(until: { mgr.stops.isEmpty }, "stale stops were never cleared for the empty region")
        #expect(mgr.stops.isEmpty)
    }

    /// A street-level view with no stops in it looks 3× wider before giving up,
    /// so a rider ~150 m from the nearest stop doesn't get an empty map.
    @Test func `Schedule stops request widens the search when the view has no stops`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = makeSeattleApplication(dataLoader: dataLoader)
        let mgr = MapRegionManager(application: application)

        let center = CLLocationCoordinate2D(latitude: 47.653, longitude: -122.308)
        let view = MKCoordinateRegion(center: center, latitudinalMeters: 300, longitudinalMeters: 300)
        // Anything wider than the default 1.1× load is the widened request.
        let defaultLatSpan = view.span.latitudeDelta * MapRegionManager.DefaultLoadDataRegionFudgeFactor
        let latSpan: @Sendable (URLRequest) -> Double? = { request in
            URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "latSpan" }?.value.flatMap(Double.init)
        }

        dataLoader.replaceMappedResponses { loader in
            self.stubRegions(dataLoader: loader)
            self.stubAgenciesWithCoverage(dataLoader: loader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
            Fixtures.stubAllAgencyAlerts(dataLoader: loader)
            loader.mock(data: Fixtures.loadData(file: "stops_for_location_outofrange.json")) { request in
                guard request.url?.path.contains("/api/where/stops-for-location.json") ?? false,
                      let span = latSpan(request) else { return false }
                return span <= defaultLatSpan * 1.01
            }
            loader.mock(data: Fixtures.loadData(file: "stops_for_location_seattle.json")) { request in
                guard request.url?.path.contains("/api/where/stops-for-location.json") ?? false,
                      let span = latSpan(request) else { return false }
                return span > defaultLatSpan * 1.01
            }
        }

        mgr.scheduleStopsRequest(in: view)

        await poll(until: { !mgr.stops.isEmpty }, "an empty street-level view never widened its search")
        #expect(!mgr.stops.isEmpty)
    }

    /// The wider search is best effort: when it fails, the empty result of the
    /// normal search is still published, so the previous view's stops don't stay.
    @Test func `A failed widened search still publishes the empty result`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = makeSeattleApplication(dataLoader: dataLoader, retryPolicy: .disabled)
        let mgr = MapRegionManager(application: application)

        await mgr.requestStops(in: MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 47.653, longitude: -122.308),
            latitudinalMeters: 8000,
            longitudinalMeters: 8000
        ))
        #expect(!mgr.stops.isEmpty)

        let view = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 46.5, longitude: -123.5),
            latitudinalMeters: 300,
            longitudinalMeters: 300
        )
        let defaultLatSpan = view.span.latitudeDelta * MapRegionManager.DefaultLoadDataRegionFudgeFactor
        let latSpan: @Sendable (URLRequest) -> Double? = { request in
            URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "latSpan" }?.value.flatMap(Double.init)
        }
        dataLoader.replaceMappedResponses { loader in
            self.stubRegions(dataLoader: loader)
            self.stubAgenciesWithCoverage(dataLoader: loader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
            Fixtures.stubAllAgencyAlerts(dataLoader: loader)
            loader.mock(data: Fixtures.loadData(file: "stops_for_location_outofrange.json")) { request in
                guard request.url?.path.contains("/api/where/stops-for-location.json") ?? false,
                      let span = latSpan(request) else { return false }
                return span <= defaultLatSpan * 1.01
            }
            loader.mock(data: Data(), statusCode: 500) { request in
                guard request.url?.path.contains("/api/where/stops-for-location.json") ?? false,
                      let span = latSpan(request) else { return false }
                return span > defaultLatSpan * 1.01
            }
        }

        mgr.scheduleStopsRequest(in: view)

        await poll(until: { mgr.stops.isEmpty }, "a failed widened search left the previous stops in place")
        #expect(mgr.stops.isEmpty)
    }

    /// A settle over a recently-viewed area serves persisted stops immediately
    /// (before the debounce), then the network response refreshes them — so the
    /// first delivery is the cached subset and the last is the full network set.
    @Test func `Schedule stops request serves cached stops before network`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = makeSeattleApplication(dataLoader: dataLoader)
        let mgr = MapRegionManager(application: application)

        let regionId = try #require(application.currentRegion?.regionIdentifier)

        // Seed the cache with a distinguishable subset so the cache-served
        // delivery is tellable apart from the full network set.
        let fixtureStops = try Fixtures.loadSomeStops()
        try #require(fixtureStops.count >= 4, "Need at least 4 fixture stops")
        let cachedStops = Array(fixtureStops.prefix(3))
        application.stopCacheRepository?.saveStops(cachedStops, regionId: regionId)

        let recorder = StopsRecorder()
        mgr.addDelegate(recorder)

        // Centered on the fixture stops (not the mock device location, which sits
        // ~3km south of them) so the cache bounding-box query actually covers them.
        let region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 47.653, longitude: -122.308),
            latitudinalMeters: 8000,
            longitudinalMeters: 8000
        )

        mgr.scheduleStopsRequest(in: region)

        // Network eventually replaces the cache set with the full fixture.
        await poll(until: { mgr.stops.count == fixtureStops.count }, "network refresh never replaced the cached subset")
        #expect(mgr.stops.count == fixtureStops.count)

        // First delivery came from the cache, before the network landed.
        let firstDelivery = try #require(recorder.deliveries.first)
        #expect(Set(firstDelivery.map(\.id)) == Set(cachedStops.map(\.id)))
        #expect(Set(mgr.stops.map(\.id)) == Set(fixtureStops.map(\.id)))
    }

    /// With a whole region synced (#1555) the box around a settle can hold
    /// hundreds of cached stops. One read returns the nearest 400 only, so the
    /// 50 near the edge of the view are left out.
    @Test func `Schedule stops request serves at most the 400 nearest cached stops`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = makeSeattleApplication(dataLoader: dataLoader)
        let mgr = MapRegionManager(application: application)
        let regionId = try #require(application.currentRegion?.regionIdentifier)

        let center = CLLocationCoordinate2D(latitude: 47.653, longitude: -122.308)
        // A 20 × 20 grid about 200 m across, and a row near the top of the view.
        let near: [Stop] = (0..<400).map { index in
            let dLat = Double(index / 20 - 10) * 0.0001
            let dLon = Double(index % 20 - 10) * 0.0001
            let location = CLLocation(latitude: center.latitude + dLat, longitude: center.longitude + dLon)
            return Stop(id: "near_\(index)", name: "Near \(index)", location: location)
        }
        let edge: [Stop] = (0..<50).map { index in
            let location = CLLocation(latitude: center.latitude + 0.03, longitude: center.longitude + Double(index) * 0.0005)
            return Stop(id: "edge_\(index)", name: "Edge \(index)", location: location)
        }
        application.stopCacheRepository?.saveStops(near + edge, regionId: regionId)

        let recorder = StopsRecorder()
        mgr.addDelegate(recorder)
        mgr.scheduleStopsRequest(in: MKCoordinateRegion(center: center, latitudinalMeters: 8000, longitudinalMeters: 8000))

        await poll(until: { !recorder.deliveries.isEmpty }, "the cache was never served")
        let firstDelivery = try #require(recorder.deliveries.first)
        #expect(MapRegionManager.cachedStopReadLimit == 400)
        #expect(Set(firstDelivery.map(\.id)) == Set(near.map(\.id)))

        mgr.cancelScheduledStopsRequest()
    }

    /// A cache miss is a no-op: the previously-loaded stops stay on the map until
    /// the network refresh repopulates the cache — no empty set is ever
    /// published (which would flash the map blank between the settle and the
    /// network response).
    @Test func `Schedule stops request cache miss keeps existing stops`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = makeSeattleApplication(dataLoader: dataLoader)
        let mgr = MapRegionManager(application: application)

        // Pre-populate stops so the map has existing pins to preserve.
        // Centered on the fixture stops so the region-width cache serve covers them.
        let seattleRegion = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 47.653, longitude: -122.308),
            latitudinalMeters: 8000,
            longitudinalMeters: 8000
        )
        await mgr.requestStops(in: seattleRegion)
        #expect(!mgr.stops.isEmpty)

        // Clear the cache so the upcoming settle is a genuine miss, while the
        // manager still holds the pre-populated stops.
        clearStopCache(for: application)

        let recorder = StopsRecorder()
        mgr.addDelegate(recorder)

        mgr.scheduleStopsRequest(in: seattleRegion)

        // The immediate band serve finds an empty cache and publishes nothing;
        // the network refresh repopulates the cache and the band re-serve then
        // delivers the stops.
        await poll(until: { !recorder.deliveries.isEmpty }, "no stops were ever delivered after the cache miss")
        #expect(!recorder.deliveries.isEmpty)
        // No delivery in the sequence was ever an empty set: the cache miss left
        // the map's stops untouched until the refresh arrived.
        #expect(recorder.deliveries.allSatisfy { !$0.isEmpty })
        #expect(!mgr.stops.isEmpty)
    }

    /// A settle whose band re-serve comes back empty even though the network
    /// fetch succeeded still publishes the fetched stops. This models the
    /// production gap where `currentRegion`/`regionId` is momentarily
    /// unavailable or the cache write silently no-ops, so the fresh stops would
    /// otherwise be dropped and the map left blank despite a successful fetch.
    @Test func `Schedule stops request publishes fetched stops when cache re-serve is empty`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = makeSeattleApplication(dataLoader: dataLoader)
        let mgr = MapRegionManager(application: application)

        // The mock returns the Seattle fixture for any stops request, but this
        // settle is centered ~70km south of those stops. So nothing is cached in
        // this band (first serve empty), the network fetch succeeds and saves the
        // Seattle stops, and the band re-serve — querying this far box — still
        // finds nothing. The repository is non-nil, so without the fallback the
        // fetched stops would be discarded and `mgr.stops` left empty.
        let farRegion = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 47.0, longitude: -122.308),
            latitudinalMeters: 5000,
            longitudinalMeters: 5000
        )

        mgr.scheduleStopsRequest(in: farRegion)

        let fixtureStops = try Fixtures.loadSomeStops()
        try #require(!fixtureStops.isEmpty, "Need a non-empty stops fixture")
        await poll(until: { mgr.stops.count == fixtureStops.count }, "fetched stops were never published after the empty cache re-serve")
        #expect(mgr.stops.count == fixtureStops.count)
    }

    /// Cancelling stops a debounced request from landing after the host has
    /// moved on. `MapPanelRootView` relies on this when the camera settles
    /// zoomed out past the stop threshold: the in-flight request from the
    /// previous, zoomed-in settle must not repopulate the annotations the host
    /// just cleared. `scheduleStopsRequest` uses the same cancellation when a
    /// search result takes over the map.
    @Test func `Cancel scheduled stops request keeps a debounced load from landing`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = makeSeattleApplication(dataLoader: dataLoader)
        let mgr = MapRegionManager(application: application)

        // The cache starts empty, so the pre-debounce band serve publishes
        // nothing and anything that shows up in `stops` can only have come
        // from the debounced fetch we're cancelling.

        let region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 47.653, longitude: -122.308),
            latitudinalMeters: 8000,
            longitudinalMeters: 8000
        )

        mgr.scheduleStopsRequest(in: region)
        mgr.cancelScheduledStopsRequest()

        // Well past the 250ms debounce: had the request survived, it would have
        // fetched and published by now.
        try await Task.sleep(for: .milliseconds(600))
        #expect(mgr.stops.isEmpty)
    }

    /// The under-pin label height gate (routes served / bookmark name), shared
    /// by the UIKit `shouldHideExtraStopAnnotationData` and the SwiftUI
    /// `MapPanelRootView` — labels show only at/below the 5,000-point threshold.
    @Test func `Should show extra stop data threshold behavior`() {
        // Zoomed in close → show labels.
        #expect(MapRegionManager.shouldShowExtraStopData(forVisibleMapRectHeight: 1_000) == true)
        // At the threshold → still show.
        #expect(MapRegionManager.shouldShowExtraStopData(forVisibleMapRectHeight: 5_000) == true)
        // Zoomed out past it → hide.
        #expect(MapRegionManager.shouldShowExtraStopData(forVisibleMapRectHeight: 5_001) == false)
    }

    // MARK: - Unresolved route search results

    /// A `StopsForRoute` decoded without `HasReferences` has no stops and a null
    /// `mapRect` (it has no polylines either). Presenting it used to trap on the
    /// implicitly-unwrapped stop list and then ask MapKit to fit a null rect.
    @Test @MainActor
    func `Displaying an unresolved route search result does not trap`() throws {
        let manager = makeSizedManager()
        let stopsForRoute = try Fixtures.dictionaryToModel(
            type: StopsForRoute.self,
            dictionary: [
                "routeId": "missing_route",
                "polylines": [],
                "stopIds": ["missing_stop"],
                "stopGroupings": []
            ]
        )

        manager.searchResponse = SearchResponse(
            request: SearchRequest(query: "missing_route", type: .route),
            results: [stopsForRoute],
            boundingRegion: nil,
            error: nil
        )

        #expect(manager.mapView.annotations.compactMap { $0 as? Stop }.isEmpty)
        #expect(manager.mapView.overlays.isEmpty)
    }

    /// The resolved path adds the route's first direction, the one its list opens on.
    @Test @MainActor
    func `Displaying a resolved route search result adds its first direction`() throws {
        let manager = makeSizedManager()
        let stopsForRoute = try Fixtures.loadRESTAPIPayload(
            type: StopsForRoute.self,
            fileName: "stops_for_route_1_44.json"
        )
        let outbound = try #require(stopsForRoute.directions.first)

        manager.searchResponse = SearchResponse(
            request: SearchRequest(query: stopsForRoute.id, type: .route),
            results: [stopsForRoute],
            boundingRegion: nil,
            error: nil
        )

        let plottedStopIDs = Set(manager.mapView.annotations.compactMap { ($0 as? Stop)?.id })
        let drawsOutbound = manager.mapView.overlays.allSatisfy { overlay in outbound.polylines.contains { $0 === overlay } }
        #expect(plottedStopIDs == Set(outbound.stops.map(\.id)))
        #expect(drawsOutbound && manager.mapView.overlays.count == outbound.polylines.count)
    }

    // MARK: - Bookmark selection preservation

    private func makeBookmarkManager() -> MapRegionManager {
        let queue = OperationQueue()
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        return MapRegionManager(application: application)
    }

    /// When stop annotations reload, a sibling `Stop` for a bookmarked stopID is
    /// removed but the selected `Bookmark` must stay selected — rebinding its view
    /// dismisses the callout (#782).
    @Test @MainActor
    func `Display unique stop annotations preserves selected bookmark`() throws {
        let mgr = makeBookmarkManager()
        mgr.mapView.register(
            PrepareForReuseCountingStopAnnotationView.self,
            forAnnotationViewWithReuseIdentifier: MKMapView.reuseIdentifier(for: StopAnnotationView.self)
        )

        // Host the map so MapKit vends annotation views. Calling `viewFor`
        // directly hands the dequeued view to the test, not the map, so
        // `mapView.view(for:)` would observe a different instance (or nil).
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        self.window = window
        mgr.mapView.frame = window.bounds
        window.addSubview(mgr.mapView)
        window.makeKeyAndVisible()

        let stop = try #require(Fixtures.loadSomeStops().first)
        let bookmark = Bookmark(name: "Home", regionIdentifier: pugetSoundRegionIdentifier, stop: stop)

        mgr.mapView.addAnnotations([stop, bookmark])
        mgr.mapView.setCenter(stop.coordinate, animated: false)
        mgr.mapView.layoutIfNeeded()
        mgr.mapView.selectAnnotation(bookmark, animated: false)

        let bookmarkView = try #require(
            mgr.mapView.view(for: bookmark) as? PrepareForReuseCountingStopAnnotationView
        )

        // Simulate a stale sibling Stop lingering after a stops reload.
        mgr.bookmarks = [bookmark]

        #expect(mgr.mapView.selectedAnnotations.contains { $0 === bookmark })
        #expect(mgr.mapView.annotations.contains { $0 === bookmark })
        #expect(!mgr.mapView.annotations.contains { ($0 as? Stop)?.id == stop.id })
        #expect(bookmarkView.prepareForReuseCount == 0)
        #expect(mgr.mapView.view(for: bookmark) === bookmarkView)
    }

    /// Disabling the stops layer removes browse stops but must not deselect a
    /// bookmark the rider is actively previewing.
    @Test @MainActor
    func `Remove stop annotations preserving selection keeps selected bookmark`() throws {
        let mgr = makeBookmarkManager()
        mgr.registerMapLayer(StopsMapLayer(manager: mgr))

        let stops = try Fixtures.loadSomeStops()
        let stop = try #require(stops.first)
        let otherStop = try #require(stops.dropFirst().first)
        let bookmark = Bookmark(name: "Work", regionIdentifier: pugetSoundRegionIdentifier, stop: stop)

        mgr.bookmarks = [bookmark]
        mgr.mapView.addAnnotation(stop)
        mgr.mapView.addAnnotation(otherStop)
        mgr.mapView.selectAnnotation(bookmark, animated: false)

        mgr.setMapLayerEnabled(false, id: StopsMapLayer.layerID)

        #expect(mgr.mapView.selectedAnnotations.contains { $0 === bookmark })
        #expect(mgr.mapView.annotations.contains { $0 === bookmark })
        #expect(mgr.mapView.annotations.contains { ($0 as? Stop)?.id == stop.id })
    }

    // MARK: - Stop clustering

    /// Stop clustering is an experimental opt-in (#1600): pins stay separate until the user
    /// turns it on, and pick the setting up the next time MapKit displays them.
    @Test @MainActor
    func `Stop pins cluster only when the experimental flag is on`() throws {
        let manager = MapRegionManager(application: buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name)))
        let stop = try #require(Fixtures.loadSomeStops().first)
        let view = try #require(manager.mapView(manager.mapView, viewFor: stop) as? StopAnnotationView)
        #expect(view.clusteringIdentifier == nil)

        userDefaults.set(true, forKey: FeatureFlags.clustersStopsKey)
        view.prepareForDisplay()
        #expect(view.clusteringIdentifier == StopCluster.clusteringIdentifier)
    }

    // MARK: - lastVisibleMapRect validation

    @Test @MainActor
    func `Last visible map rect ignores null serviceRect and invalid rect writes`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        let app = buildApplication(queue: queue, dataLoader: dataLoader)
        let emptyRegion = try Fixtures.makeEmptyBoundsRegion(baseURL: Fixtures.pugetSoundRegion.OBABaseURL.absoluteString)
        try await app.regionsService.add(customRegion: emptyRegion)
        app.regionsService.currentRegion = emptyRegion
        try #require(app.currentRegion?.serviceRect.isNull == true)

        let mgr = MapRegionManager(application: app)
        #expect(mgr.lastVisibleMapRect == nil)

        let seattleRect = MKMapRect(MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321),
            latitudinalMeters: 2_000,
            longitudinalMeters: 2_000
        ))
        mgr.lastVisibleMapRect = seattleRect
        #expect(mgr.lastVisibleMapRect.map { MKMapRectEqualToRect($0, seattleRect) } == true)

        // Writing invalid rects must not overwrite the previously valid viewport.
        mgr.lastVisibleMapRect = .null
        mgr.lastVisibleMapRect = MKMapRect(x: 0, y: 0, width: 0, height: 0)
        #expect(mgr.lastVisibleMapRect.map { MKMapRectEqualToRect($0, seattleRect) } == true)

        // Assigning nil clears the stored viewport and falls back cleanly (nil when bounds are empty).
        mgr.lastVisibleMapRect = nil
        #expect(mgr.lastVisibleMapRect == nil)

        // Switching back to a bounded region restores that region's serviceRect fallback.
        app.regionsService.currentRegion = Fixtures.pugetSoundRegion
        #expect(mgr.lastVisibleMapRect.map { MKMapRectEqualToRect($0, Fixtures.pugetSoundRegion.serviceRect) } == true)
    }

    @Test @MainActor
    func `Cancel search prevents in-flight route stops fetch from resurrecting search response`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = makeSeattleApplication(dataLoader: dataLoader)
        let analytics = try #require(application.analytics as? AnalyticsMock)
        dataLoader.mock(hangs: { request in
            request.url?.path.contains("/api/where/stops-for-route") ?? false
        })

        let mgr = MapRegionManager(application: application)
        let route = try Fixtures.createRoute(id: "1_44")
        let searchResponse = SearchResponse(
            request: SearchRequest(query: "44", type: .route),
            results: [route],
            boundingRegion: nil,
            error: nil
        )

        mgr.searchResponse = searchResponse
        await poll(until: {
            dataLoader.recordedRequestURLs.contains { $0.path.contains("/api/where/stops-for-route") }
        }, "route stops request never started")

        mgr.cancelSearch()
        for _ in 0..<10 { await Task.yield() }

        #expect(mgr.searchResponse == nil)
        #expect(mgr.mapView.overlays.isEmpty)
        #expect(analytics.reportedErrors.isEmpty)
    }

    @Test @MainActor
    func `Cancelling while stops-for-route delivers data does not resurrect search response`() async throws {
        let dataLoader = RouteSearchGatedMockDataLoader(testName: name, gating: "/api/where/stops-for-route/1_100002")
        defer { dataLoader.gate.release() }

        let application = makeSeattleApplication(dataLoader: dataLoader)
        let analytics = try #require(application.analytics as? AnalyticsMock)
        dataLoader.mock(data: Fixtures.loadData(file: "stops-for-route-1_100002.json")) { request in
            request.url?.path.contains("/api/where/stops-for-route/1_100002") ?? false
        }

        let mgr = MapRegionManager(application: application)
        let route = try Fixtures.createRoute(id: "1_100002")
        let searchResponse = SearchResponse(
            request: SearchRequest(query: "100002", type: .route),
            results: [route],
            boundingRegion: nil,
            error: nil
        )

        mgr.searchResponse = searchResponse
        await dataLoader.gate.waitUntilEntered()

        mgr.cancelSearch()
        dataLoader.gate.release()
        try await Task.sleep(for: .milliseconds(50))
        for _ in 0..<10 { await Task.yield() }

        #expect(mgr.searchResponse == nil)
        #expect(mgr.mapView.overlays.isEmpty)
        #expect(analytics.reportedErrors.isEmpty)
    }

    @Test @MainActor
    func `Superseded route search prevents stale response or error from overwriting newer search`() async throws {
        let dataLoader = RouteSearchGatedMockDataLoader(testName: name, gating: "/api/where/stops-for-route/1_100002")
        defer { dataLoader.gate.release() }

        let application = makeSeattleApplication(dataLoader: dataLoader)
        let analytics = try #require(application.analytics as? AnalyticsMock)
        dataLoader.mock(data: Fixtures.loadData(file: "stops-for-route-1_100002.json")) { request in
            request.url?.path.contains("/api/where/stops-for-route/1_100002") ?? false
        }
        dataLoader.mock(data: Fixtures.loadData(file: "stops_for_route_1_44.json")) { request in
            request.url?.path.contains("/api/where/stops-for-route/1_44") ?? false
        }

        let mgr = MapRegionManager(application: application)
        let routeA = try Fixtures.createRoute(id: "1_100002")
        let routeB = try Fixtures.createRoute(id: "1_44")
        let searchA = SearchResponse(
            request: SearchRequest(query: "100002", type: .route),
            results: [routeA],
            boundingRegion: nil,
            error: nil
        )
        let searchB = SearchResponse(
            request: SearchRequest(query: "44", type: .route),
            results: [routeB],
            boundingRegion: nil,
            error: nil
        )

        mgr.searchResponse = searchA
        await dataLoader.gate.waitUntilEntered()

        mgr.searchResponse = searchB
        await poll(until: {
            (mgr.searchResponse?.results.first as? StopsForRoute)?.id == "1_44"
        }, "superseding route search never loaded")

        dataLoader.gate.release()
        try await Task.sleep(for: .milliseconds(50))
        for _ in 0..<10 { await Task.yield() }

        #expect((mgr.searchResponse?.results.first as? StopsForRoute)?.id == "1_44")
        #expect(analytics.reportedErrors.isEmpty)

        // Even if a stale failure arrives directly after searchResponse changed, no error is shown.
        let routeC = try Fixtures.createRoute(id: "1_500")
        let searchC = SearchResponse(
            request: SearchRequest(query: "500", type: .route),
            results: [routeC],
            boundingRegion: nil,
            error: nil
        )
        dataLoader.mock(data: Data(), statusCode: 500) { request in
            request.url?.path.contains("/api/where/stops-for-route/1_500") ?? false
        }
        await mgr._loadSearchResponse(searchC, route: routeC)
        #expect((mgr.searchResponse?.results.first as? StopsForRoute)?.id == "1_44")
        #expect(analytics.reportedErrors.isEmpty)
    }

    @Test @MainActor
    func `Superseded requestStops discards stale empty response without overwriting newer stops`() async throws {
        let outOfRangeData = Fixtures.loadData(file: "stops_for_location_outofrange.json")
        let dataLoader = StopsGatedMockDataLoader(testName: name, firstRequestOverride: (data: outOfRangeData, statusCode: 200))
        defer { dataLoader.gate.release() }

        let application = makeSeattleApplication(dataLoader: dataLoader)
        let analytics = try #require(application.analytics as? AnalyticsMock)
        let mgr = MapRegionManager(application: application)

        let farRegion = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 0, longitude: 0),
            latitudinalMeters: 5000,
            longitudinalMeters: 5000
        )
        let seattleRegion = MKCoordinateRegion(
            center: TestData.mockSeattleLocation.coordinate,
            latitudinalMeters: 5000,
            longitudinalMeters: 5000
        )

        let staleTask = Task {
            await mgr.requestStops(in: farRegion)
        }
        await dataLoader.gate.waitUntilEntered()

        await mgr.requestStops(in: seattleRegion)
        let expectedStopIDs = Set(mgr.stops.map(\.id))
        #expect(!expectedStopIDs.isEmpty)

        dataLoader.gate.release()
        await staleTask.value

        #expect(Set(mgr.stops.map(\.id)) == expectedStopIDs)
        #expect(analytics.reportedErrors.isEmpty)
    }

    @Test @MainActor
    func `Superseded requestStops suppresses stale network error without reporting or replacing stops`() async throws {
        let dataLoader = StopsGatedMockDataLoader(testName: name, firstRequestOverride: (data: Data(), statusCode: 500))
        defer { dataLoader.gate.release() }

        let application = makeSeattleApplication(dataLoader: dataLoader)
        let analytics = try #require(application.analytics as? AnalyticsMock)
        let mgr = MapRegionManager(application: application)

        let farRegion = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 0, longitude: 0),
            latitudinalMeters: 5000,
            longitudinalMeters: 5000
        )
        let seattleRegion = MKCoordinateRegion(
            center: TestData.mockSeattleLocation.coordinate,
            latitudinalMeters: 5000,
            longitudinalMeters: 5000
        )

        let staleTask = Task {
            await mgr.requestStops(in: farRegion)
        }
        await dataLoader.gate.waitUntilEntered()

        await mgr.requestStops(in: seattleRegion)
        let expectedStopIDs = Set(mgr.stops.map(\.id))
        #expect(!expectedStopIDs.isEmpty)

        dataLoader.gate.release()
        await staleTask.value

        #expect(Set(mgr.stops.map(\.id)) == expectedStopIDs)
        #expect(analytics.reportedErrors.isEmpty)
    }

    @Test @MainActor
    func `Timer stop fetch cancels when map zooms out past stop threshold`() async throws {
        let dataLoader = StopsGatedMockDataLoader(testName: name)
        defer { dataLoader.gate.release() }

        let application = makeSeattleApplication(dataLoader: dataLoader)
        let analytics = try #require(application.analytics as? AnalyticsMock)
        let mgr = MapRegionManager(application: application)
        mgr.mapView.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
        mgr.mapView.visibleMapRect = MKMapRect(
            origin: MKMapPoint(TestData.mockSeattleLocation.coordinate),
            size: MKMapSize(width: 10_000, height: 10_000)
        )

        mgr.requestDataForMapRegion(Timer())
        await dataLoader.gate.waitUntilEntered()

        mgr.mapView.visibleMapRect = MKMapRect(
            origin: MKMapPoint(TestData.mockSeattleLocation.coordinate),
            size: MKMapSize(width: 500_000, height: 500_000)
        )
        mgr.mapView(mgr.mapView, regionDidChangeAnimated: false)

        dataLoader.gate.release()
        try await Task.sleep(for: .milliseconds(50))
        for _ in 0..<10 { await Task.yield() }

        #expect(mgr.stops.isEmpty)
        #expect(analytics.reportedErrors.isEmpty)
    }

    @Test @MainActor
    func `Timer stop fetch cancels when search response overrides stop loading`() async throws {
        let dataLoader = StopsGatedMockDataLoader(testName: name)
        defer { dataLoader.gate.release() }

        let application = makeSeattleApplication(dataLoader: dataLoader)
        let analytics = try #require(application.analytics as? AnalyticsMock)
        let mgr = MapRegionManager(application: application)
        mgr.mapView.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
        mgr.mapView.visibleMapRect = MKMapRect(
            origin: MKMapPoint(TestData.mockSeattleLocation.coordinate),
            size: MKMapSize(width: 10_000, height: 10_000)
        )

        mgr.requestDataForMapRegion(Timer())
        await dataLoader.gate.waitUntilEntered()

        displaySingleSearchResult(on: mgr)

        dataLoader.gate.release()
        try await Task.sleep(for: .milliseconds(50))
        for _ in 0..<10 { await Task.yield() }

        #expect(mgr.stops.isEmpty)
        #expect(analytics.reportedErrors.isEmpty)
    }

    /// A route search held at the network must not keep the manager alive, or the
    /// cancel in `deinit` could never run while a fetch is live.
    @Test @MainActor
    func `A route search in flight neither keeps the manager alive nor outlives it`() async throws {
        let dataLoader = RouteSearchGatedMockDataLoader(testName: name, gating: "/api/where/stops-for-route/1_100002")
        defer { dataLoader.gate.release() }

        let application = makeSeattleApplication(dataLoader: dataLoader)
        dataLoader.mock(data: Fixtures.loadData(file: "stops-for-route-1_100002.json")) { request in
            request.url?.path.contains("/api/where/stops-for-route/1_100002") ?? false
        }

        let route = try Fixtures.createRoute(id: "1_100002")
        let searchResponse = SearchResponse(
            request: SearchRequest(query: "100002", type: .route),
            results: [route],
            boundingRegion: nil,
            error: nil
        )

        weak var weakManager: MapRegionManager?
        do {
            let mgr = MapRegionManager(application: application)
            weakManager = mgr
            mgr.searchResponse = searchResponse
            await dataLoader.gate.waitUntilEntered()
        }

        await poll(until: { weakManager == nil }, "the manager stayed alive while its route search was held")

        dataLoader.gate.release()
        await poll(until: { dataLoader.gatedRequestWasCancelled != nil }, "the held route search never resumed")
        #expect(dataLoader.gatedRequestWasCancelled == true)
    }

    // MARK: - Cross-Region Stop Fetch Isolation

    private func makeSwitchableSeattleApplication(dataLoader: MockDataLoader, retryPolicy: RetryPolicy = .disabled) -> Application {
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.tampaRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)

        dataLoader.mock(data: Fixtures.loadData(file: "stops_for_location_seattle.json")) { request in
            request.url?.path.contains("/api/where/stops-for-location.json") ?? false
        }

        let locManager = MockAuthorizedLocationManager(
            updateLocation: TestData.mockSeattleLocation,
            updateHeading: TestData.mockHeading
        )
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(
            regionsBaseURL: regionsURL,
            apiKey: apiKey,
            appVersion: appVersion,
            userDefaults: userDefaults,
            analytics: AnalyticsMock(),
            queue: queue,
            locationService: locationService,
            bundledRegionsFilePath: regionsFilePath,
            regionsAPIPath: regionsPath,
            dataLoader: dataLoader,
            stopCacheDatabase: makeStopCacheDatabase(),
            retryPolicy: retryPolicy
        )
        let application = Application(config: config)
        application.regionsService.currentRegion = Fixtures.pugetSoundRegion
        return application
    }

    @Test @MainActor
    func `Region switch during in-flight requestStops does not poison new region cache or publish stale stops`() async throws {
        let dataLoader = StopsGatedMockDataLoader(testName: name)
        defer { dataLoader.gate.release() }

        let application = makeSwitchableSeattleApplication(dataLoader: dataLoader)
        let repository = try #require(application.stopCacheRepository)
        let mgr = MapRegionManager(application: application)
        let seattleRegion = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 47.653, longitude: -122.308),
            latitudinalMeters: 8000,
            longitudinalMeters: 8000
        )

        let staleTask = Task {
            await mgr.requestStops(in: seattleRegion)
        }
        await dataLoader.gate.waitUntilEntered()

        application.regionsService.currentRegion = Fixtures.tampaRegion

        dataLoader.gate.release()
        await staleTask.value

        #expect(mgr.stops.isEmpty)
        let tampaStops = repository.stopsInRegion(
            minLat: 47.0,
            maxLat: 48.0,
            minLon: -123.0,
            maxLon: -122.0,
            regionId: Fixtures.tampaRegion.regionIdentifier,
            limit: 100
        )
        #expect(tampaStops.isEmpty)
    }

    @Test @MainActor
    func `Region switch during in-flight scheduleStopsRequest cancels fetch and does not poison new region cache`() async throws {
        let dataLoader = RouteSearchGatedMockDataLoader(testName: name, gating: "/api/where/stops-for-location")
        defer { dataLoader.gate.release() }

        let application = makeSwitchableSeattleApplication(dataLoader: dataLoader)
        let repository = try #require(application.stopCacheRepository)
        let mgr = MapRegionManager(application: application)
        let seattleRegion = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 47.653, longitude: -122.308),
            latitudinalMeters: 8000,
            longitudinalMeters: 8000
        )

        mgr.scheduleStopsRequest(in: seattleRegion)
        let scheduledTask = try #require(mgr.cameraCoordinator.pendingStopsRequestTask)
        await dataLoader.gate.waitUntilEntered()

        application.regionsService.currentRegion = Fixtures.tampaRegion

        dataLoader.gate.release()
        await scheduledTask.value

        #expect(dataLoader.gatedRequestWasCancelled == true)
        #expect(mgr.stops.isEmpty)
        let tampaStops = repository.stopsInRegion(
            minLat: 47.0,
            maxLat: 48.0,
            minLon: -123.0,
            maxLon: -122.0,
            regionId: Fixtures.tampaRegion.regionIdentifier,
            limit: 100
        )
        #expect(tampaStops.isEmpty)
    }

    @Test @MainActor
    func `Region switch during failing requestStops suppresses stale error and cross-region cache fallback`() async throws {
        let dataLoader = StopsGatedMockDataLoader(testName: name, firstRequestOverride: (data: Data(), statusCode: 500))
        defer { dataLoader.gate.release() }

        let application = makeSwitchableSeattleApplication(dataLoader: dataLoader)
        let analytics = try #require(application.analytics as? AnalyticsMock)
        let repository = try #require(application.stopCacheRepository)
        let mgr = MapRegionManager(application: application)
        let seattleRegion = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 47.653, longitude: -122.308),
            latitudinalMeters: 8000,
            longitudinalMeters: 8000
        )

        // Seed a stop under Tampa's regionId at Seattle coordinates to prove a stale Puget Sound
        // error cannot fall back to querying the new region's cache.
        let sentinelStop = Stop(
            id: "tampa_sentinel",
            name: "Sentinel",
            location: CLLocation(latitude: 47.653, longitude: -122.308)
        )
        repository.saveStops([sentinelStop], regionId: Fixtures.tampaRegion.regionIdentifier)

        let staleTask = Task {
            await mgr.requestStops(in: seattleRegion)
        }
        await dataLoader.gate.waitUntilEntered()

        application.regionsService.currentRegion = Fixtures.tampaRegion

        dataLoader.gate.release()
        await staleTask.value

        #expect(mgr.stops.isEmpty)
        #expect(analytics.reportedErrors.isEmpty)
    }

    // The tests above switch regions with the map listening, so the switch also cancels
    // the request. Here the map is removed as a delegate first: nothing cancels or
    // supersedes the request, and only the captured-region checks can drop its result.

    @Test @MainActor
    func `Captured region check alone drops a stale requestStops result`() async throws {
        let dataLoader = RouteSearchGatedMockDataLoader(testName: name, gating: "/api/where/stops-for-location")
        defer { dataLoader.gate.release() }

        let application = makeSwitchableSeattleApplication(dataLoader: dataLoader)
        let repository = try #require(application.stopCacheRepository)
        let mgr = MapRegionManager(application: application)
        let seattleRegion = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 47.653, longitude: -122.308),
            latitudinalMeters: 8000,
            longitudinalMeters: 8000
        )

        let staleTask = Task {
            await mgr.requestStops(in: seattleRegion)
        }
        await dataLoader.gate.waitUntilEntered()

        application.regionsService.removeDelegate(mgr)
        application.regionsService.currentRegion = Fixtures.tampaRegion

        dataLoader.gate.release()
        await staleTask.value

        #expect(dataLoader.gatedRequestWasCancelled == false)
        #expect(mgr.stops.isEmpty)
        let tampaStops = repository.stopsInRegion(
            minLat: 47.0,
            maxLat: 48.0,
            minLon: -123.0,
            maxLon: -122.0,
            regionId: Fixtures.tampaRegion.regionIdentifier,
            limit: 100
        )
        #expect(tampaStops.isEmpty)
    }

    @Test @MainActor
    func `Captured region check alone drops a stale scheduleStopsRequest result`() async throws {
        let dataLoader = RouteSearchGatedMockDataLoader(testName: name, gating: "/api/where/stops-for-location")
        defer { dataLoader.gate.release() }

        let application = makeSwitchableSeattleApplication(dataLoader: dataLoader)
        let repository = try #require(application.stopCacheRepository)
        let mgr = MapRegionManager(application: application)
        let seattleRegion = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 47.653, longitude: -122.308),
            latitudinalMeters: 8000,
            longitudinalMeters: 8000
        )

        mgr.scheduleStopsRequest(in: seattleRegion)
        let scheduledTask = try #require(mgr.cameraCoordinator.pendingStopsRequestTask)
        await dataLoader.gate.waitUntilEntered()

        application.regionsService.removeDelegate(mgr)
        application.regionsService.currentRegion = Fixtures.tampaRegion

        dataLoader.gate.release()
        await scheduledTask.value

        #expect(dataLoader.gatedRequestWasCancelled == false)
        #expect(mgr.stops.isEmpty)
        let tampaStops = repository.stopsInRegion(
            minLat: 47.0,
            maxLat: 48.0,
            minLon: -123.0,
            maxLon: -122.0,
            regionId: Fixtures.tampaRegion.regionIdentifier,
            limit: 100
        )
        #expect(tampaStops.isEmpty)
    }

    @Test @MainActor
    func `Captured region check alone suppresses a stale requestStops failure`() async throws {
        let dataLoader = StopsGatedMockDataLoader(testName: name, firstRequestOverride: (data: Data(), statusCode: 500))
        defer { dataLoader.gate.release() }

        let application = makeSwitchableSeattleApplication(dataLoader: dataLoader)
        let analytics = try #require(application.analytics as? AnalyticsMock)
        let repository = try #require(application.stopCacheRepository)
        let mgr = MapRegionManager(application: application)
        let seattleRegion = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 47.653, longitude: -122.308),
            latitudinalMeters: 8000,
            longitudinalMeters: 8000
        )

        // Saved under Tampa at Seattle coordinates, so a fallback that reads the new
        // region's cache would publish it.
        let sentinelStop = Stop(
            id: "tampa_sentinel",
            name: "Sentinel",
            location: CLLocation(latitude: 47.653, longitude: -122.308)
        )
        repository.saveStops([sentinelStop], regionId: Fixtures.tampaRegion.regionIdentifier)

        let staleTask = Task {
            await mgr.requestStops(in: seattleRegion)
        }
        await dataLoader.gate.waitUntilEntered()

        application.regionsService.removeDelegate(mgr)
        application.regionsService.currentRegion = Fixtures.tampaRegion

        dataLoader.gate.release()
        await staleTask.value

        #expect(mgr.stops.isEmpty)
        #expect(analytics.reportedErrors.isEmpty)
    }
}

private nonisolated final class RouteSearchGate: @unchecked Sendable {
    private let lock = NSLock()
    private var entered = false
    private var released = false
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func enterAndWait() async {
        let waitersToResume: [CheckedContinuation<Void, Never>] = lock.withLock {
            entered = true
            let waiters = enteredWaiters
            enteredWaiters.removeAll()
            return waiters
        }
        for waiter in waitersToResume {
            waiter.resume()
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let shouldResume = lock.withLock { () -> Bool in
                if released { return true }
                releaseWaiters.append(continuation)
                return false
            }
            if shouldResume {
                continuation.resume()
            }
        }
    }

    func waitUntilEntered() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let shouldResume = lock.withLock { () -> Bool in
                if entered { return true }
                enteredWaiters.append(continuation)
                return false
            }
            if shouldResume {
                continuation.resume()
            }
        }
    }

    func release() {
        let waitersToResume: [CheckedContinuation<Void, Never>] = lock.withLock {
            released = true
            let waiters = releaseWaiters
            releaseWaiters.removeAll()
            return waiters
        }
        for waiter in waitersToResume {
            waiter.resume()
        }
    }
}

private nonisolated final class RouteSearchGatedMockDataLoader: MockDataLoader, @unchecked Sendable {
    let gate = RouteSearchGate()
    private let gatedPathSubstring: String
    private let lock = NSLock()
    private var cancelledAtRelease: Bool?

    init(testName: String, gating pathSubstring: String) {
        self.gatedPathSubstring = pathSubstring
        super.init(testName: testName)
    }

    /// Whether the task behind the gated request had been cancelled when the gate
    /// let it go; nil until then.
    var gatedRequestWasCancelled: Bool? {
        lock.withLock { cancelledAtRelease }
    }

    override func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let result = try await super.data(for: request)
        if request.url?.path.contains(gatedPathSubstring) == true {
            await gate.enterAndWait()
            let isCancelled = Task.isCancelled
            lock.withLock { cancelledAtRelease = isCancelled }
        }
        return result
    }
}

private nonisolated final class StopsGatedMockDataLoader: MockDataLoader, @unchecked Sendable {
    let gate = RouteSearchGate()
    private let lock = NSLock()
    private var stopsRequestCount = 0
    private let firstRequestOverride: (data: Data, statusCode: Int)?

    init(testName: String, firstRequestOverride: (data: Data, statusCode: Int)? = nil) {
        self.firstRequestOverride = firstRequestOverride
        super.init(testName: testName)
    }

    override func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        if request.url?.path.contains("/api/where/stops-for-location") == true {
            let shouldGate = lock.withLock {
                stopsRequestCount += 1
                return stopsRequestCount == 1
            }
            if shouldGate {
                let defaultResult = try await super.data(for: request)
                await gate.enterAndWait()
                if let firstRequestOverride,
                   let requestURL = request.url,
                   let urlResponse = HTTPURLResponse(
                       url: requestURL,
                       statusCode: firstRequestOverride.statusCode,
                       httpVersion: "HTTP/1.1",
                       headerFields: [
                           "Content-Type": "application/json",
                           "Content-Length": "\(firstRequestOverride.data.count)"
                       ]
                   ) {
                    return (firstRequestOverride.data, urlResponse)
                }
                return defaultResult
            }
        }
        return try await super.data(for: request)
    }
}

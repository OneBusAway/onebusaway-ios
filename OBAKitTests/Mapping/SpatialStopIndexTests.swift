//
//  SpatialStopIndexTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import MapKit
import Testing
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
struct SpatialStopIndexTests {

    private func makeStop(
        id: String,
        latitude: Double,
        longitude: Double,
        routeIDs: [String] = ["1_10"],
        routes: [Route] = []
    ) -> Stop {
        let stop = Stop(
            id: id,
            name: "Stop \(id)",
            code: id,
            location: CLLocation(latitude: latitude, longitude: longitude),
            routeIDs: routeIDs
        )
        stop.routes = routes
        return stop
    }

    private func makeSyntheticMetroStops(
        count: Int,
        center: CLLocationCoordinate2D = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321),
        spanDegrees: Double = 0.6
    ) -> [Stop] {
        let cols = Int(ceil(sqrt(Double(count))))
        let step = spanDegrees / Double(max(1, cols - 1))
        let startLat = center.latitude - spanDegrees * 0.5
        let startLon = center.longitude - spanDegrees * 0.5

        var stops: [Stop] = []
        stops.reserveCapacity(count)

        for i in 0..<count {
            let row = i / cols
            let col = i % cols
            let lat = startLat + Double(row) * step
            let lon = startLon + Double(col) * step
            let routeIDs = (i % 50 == 0) ? ["r1", "r2", "r3", "r4", "r5"] : ["r1"]
            stops.append(makeStop(id: "stop_\(i)", latitude: lat, longitude: lon, routeIDs: routeIDs))
        }
        return stops
    }

    // MARK: - Viewport Query Accuracy & Scale

    @Test func `15,000 synthetic stops query accurately within viewport bounds`() {
        let stops = makeSyntheticMetroStops(count: 15_000)
        let index = SpatialStopIndex(stops: stops)
        #expect(index.count == 15_000)

        let viewport = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321),
            span: MKCoordinateSpan(latitudeDelta: 0.08, longitudeDelta: 0.08)
        )

        let indexedMatches = index.stops(in: viewport)

        let minLat = viewport.center.latitude - viewport.span.latitudeDelta * 0.5
        let maxLat = viewport.center.latitude + viewport.span.latitudeDelta * 0.5
        let minLon = viewport.center.longitude - viewport.span.longitudeDelta * 0.5
        let maxLon = viewport.center.longitude + viewport.span.longitudeDelta * 0.5

        let expectedIDs = Set(
            stops.filter { stop in
                let coord = stop.coordinate
                return coord.latitude >= minLat && coord.latitude <= maxLat
                    && coord.longitude >= minLon && coord.longitude <= maxLon
            }
            .map(\.id)
        )

        #expect(!expectedIDs.isEmpty)
        #expect(expectedIDs.count < stops.count)
        #expect(Set(indexedMatches.map(\.id)) == expectedIDs)
    }

    @Test func `Query handles antimeridian-crossing viewports`() {
        let westOfDateline = makeStop(id: "west", latitude: 10.0, longitude: 179.9)
        let eastOfDateline = makeStop(id: "east", latitude: 10.0, longitude: -179.9)
        let farAway = makeStop(id: "far", latitude: 10.0, longitude: 0.0)

        let index = SpatialStopIndex(stops: [westOfDateline, eastOfDateline, farAway])
        let region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 10.0, longitude: 179.95),
            span: MKCoordinateSpan(latitudeDelta: 1.0, longitudeDelta: 1.0)
        )

        let matches = Set(index.stops(in: region).map(\.id))
        #expect(matches == ["west", "east"])
    }

    @Test func `Query includes both -180 and +180 stops when viewport touches the antimeridian boundary`() {
        let atNeg180 = makeStop(id: "neg180", latitude: 10.0, longitude: -180.0)
        let atPos180 = makeStop(id: "pos180", latitude: 10.0, longitude: 180.0)
        let nearbyEast = makeStop(id: "east_edge", latitude: 10.0, longitude: 179.9)
        let nearbyWest = makeStop(id: "west_edge", latitude: 10.0, longitude: -179.9)
        let farAway = makeStop(id: "far", latitude: 10.0, longitude: 0.0)

        let index = SpatialStopIndex(stops: [atNeg180, atPos180, nearbyEast, nearbyWest, farAway])

        // rawMaxLon == 180.0 must include a stop stored at -180.0 (and +180.0) without duplicates.
        let touchingPos180 = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 10.0, longitude: 179.9),
            span: MKCoordinateSpan(latitudeDelta: 1.0, longitudeDelta: 0.2)
        )
        let posMatches = index.stops(in: touchingPos180)
        #expect(posMatches.count == 3)
        #expect(Set(posMatches.map(\.id)) == ["neg180", "pos180", "east_edge"])

        // Symmetric case: rawMinLon == -180.0 must include a stop stored at +180.0 (and -180.0).
        let touchingNeg180 = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 10.0, longitude: -179.9),
            span: MKCoordinateSpan(latitudeDelta: 1.0, longitudeDelta: 0.2)
        )
        let negMatches = index.stops(in: touchingNeg180)
        #expect(negMatches.count == 3)
        #expect(Set(negMatches.map(\.id)) == ["neg180", "pos180", "west_edge"])
    }

    @Test func `Priority distance wraps longitude differences across the antimeridian`() {
        // Center is 0.06° away from -179.99 across the dateline, vs 0.25° from 179.7.
        let closerAcrossDateline = makeStop(id: "across", latitude: 10.0, longitude: -179.99, routeIDs: ["r1"])
        let fartherSameSide = makeStop(id: "same_side", latitude: 10.0, longitude: 179.7, routeIDs: ["r1"])

        let index = SpatialStopIndex(stops: [closerAcrossDateline, fartherSameSide])
        let viewport = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 10.0, longitude: 179.95),
            span: MKCoordinateSpan(latitudeDelta: 1.0, longitudeDelta: 1.0)
        )

        let selected = index.prioritizedStops(in: viewport, bookmarkedStopIDs: [], limit: 1)
        #expect(selected.map(\.id) == ["across"])
    }

    @Test func `Visibility-first ranking keeps in-viewport standard stops ahead of off-screen high-frequency stops`() {
        let center = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)
        let viewport = MKCoordinateRegion(
            center: center,
            span: MKCoordinateSpan(latitudeDelta: 0.04, longitudeDelta: 0.04)
        )

        var stops: [Stop] = []
        // 5 standard (1-route) stops right at viewport center (inside 1.0x viewport).
        var centerIDs: Set<StopID> = []
        for i in 0..<5 {
            let id = "center_std_\(i)"
            centerIDs.insert(id)
            stops.append(makeStop(
                id: id,
                latitude: center.latitude + Double(i) * 0.001,
                longitude: center.longitude,
                routeIDs: ["r1"]
            ))
        }

        // 40 high-frequency (5-route) stops outside 1.0x viewport (half-span = 0.02)
        // but inside the 4.0x band (band half-span = 0.08).
        for i in 0..<40 {
            stops.append(makeStop(
                id: "band_hf_\(i)",
                latitude: center.latitude + 0.03 + Double(i) * 0.001,
                longitude: center.longitude,
                routeIDs: ["r1", "r2", "r3", "r4", "r5"]
            ))
        }

        let index = SpatialStopIndex(stops: stops)
        let culled = index.prioritizedStops(
            in: viewport,
            spanFactor: 4.0,
            bookmarkedStopIDs: [],
            limit: 20
        )

        let culledIDs = Set(culled.map(\.id))
        #expect(culled.count == 20)
        #expect(centerIDs.isSubset(of: culledIDs))
    }

    @Test func `Index preserves instance identity on equal upsert and updates on coordinate move`() {
        let original = makeStop(id: "s1", latitude: 47.61, longitude: -122.33, routeIDs: ["r1"])
        let index = SpatialStopIndex(stops: [original])

        let equalCopy = makeStop(id: "s1", latitude: 47.61, longitude: -122.33, routeIDs: ["r1"])
        let changedOnSameCoord = index.upsert([equalCopy])
        #expect(!changedOnSameCoord)
        #expect(index.stop(forID: "s1") === original)

        let moved = makeStop(id: "s1", latitude: 47.70, longitude: -122.20, routeIDs: ["r1"])
        let changedOnMove = index.upsert([moved])
        #expect(changedOnMove)
        #expect(index.stop(forID: "s1") === moved)

        let oldViewport = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 47.61, longitude: -122.33),
            span: MKCoordinateSpan(latitudeDelta: 0.02, longitudeDelta: 0.02)
        )
        let newViewport = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 47.70, longitude: -122.20),
            span: MKCoordinateSpan(latitudeDelta: 0.02, longitudeDelta: 0.02)
        )
        #expect(index.stops(in: oldViewport).isEmpty)
        #expect(index.stops(in: newViewport).map(\.id) == ["s1"])

        index.remove(stopIDs: ["s1"])
        #expect(index.isEmpty)
        #expect(index.stops(in: newViewport).isEmpty)
    }

    // MARK: - Priority Cap (Bookmarked > High-Frequency > Nearest Center)

    @Test func `Zoom cap preserves bookmarked and high-frequency stops over closer standard stops`() throws {
        let center = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)

        // Very close standard 1-route stops.
        let nearStandardA = makeStop(id: "near_std_a", latitude: 47.6062, longitude: -122.3321, routeIDs: ["r1"])
        let nearStandardB = makeStop(id: "near_std_b", latitude: 47.6063, longitude: -122.3322, routeIDs: ["r1"])

        // Mid-distance high-frequency stop (5 routes).
        let midHighFreq = makeStop(
            id: "mid_freq",
            latitude: 47.612,
            longitude: -122.338,
            routeIDs: ["r1", "r2", "r3", "r4", "r5"]
        )

        // Mid-distance rapid transit stop (light rail with 1 route).
        let lightRailRoute = try Fixtures.dictionaryToModel(type: Route.self, dictionary: [
            "agencyId": "1",
            "id": "link",
            "shortName": "1 Line",
            "type": Route.RouteType.lightRail.rawValue,
        ])
        let midRapidTransit = makeStop(
            id: "mid_rail",
            latitude: 47.614,
            longitude: -122.340,
            routeIDs: ["link"],
            routes: [lightRailRoute]
        )

        // Far edge bookmarked stop with 1 route.
        let edgeBookmarked = makeStop(id: "edge_bm", latitude: 47.630, longitude: -122.360, routeIDs: ["r1"])

        let index = SpatialStopIndex(stops: [
            nearStandardA,
            nearStandardB,
            midHighFreq,
            midRapidTransit,
            edgeBookmarked,
        ])

        let viewport = MKCoordinateRegion(
            center: center,
            span: MKCoordinateSpan(latitudeDelta: 0.1, longitudeDelta: 0.1)
        )

        // Cap of 3 must select: edgeBookmarked + midHighFreq + midRapidTransit.
        let top3 = index.prioritizedStops(in: viewport, bookmarkedStopIDs: ["edge_bm"], limit: 3)
        #expect(Set(top3.map(\.id)) == ["edge_bm", "mid_freq", "mid_rail"])

        // Cap of 4 keeps all 3 priority stops plus the nearer standard stop.
        let top4 = index.prioritizedStops(in: viewport, bookmarkedStopIDs: ["edge_bm"], limit: 4)
        #expect(Set(top4.map(\.id)) == ["edge_bm", "mid_freq", "mid_rail", "near_std_a"])
    }

    @Test func `15,000 synthetic stops under tight zoom cap preserve all in-viewport bookmarked stops`() {
        var stops = makeSyntheticMetroStops(count: 15_000)

        let center = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)
        // Put 5 bookmarked stops near the outer corners of a wide viewport.
        let bookmarkedIDs: Set<StopID> = ["bm_1", "bm_2", "bm_3", "bm_4", "bm_5"]
        let cornerOffsets: [(Double, Double)] = [
            (0.18, 0.18),
            (0.18, -0.18),
            (-0.18, 0.18),
            (-0.18, -0.18),
            (0.19, 0.0),
        ]
        for (idx, offset) in cornerOffsets.enumerated() {
            stops.append(makeStop(
                id: "bm_\(idx + 1)",
                latitude: center.latitude + offset.0,
                longitude: center.longitude + offset.1,
                routeIDs: ["r1"]
            ))
        }

        let index = SpatialStopIndex(stops: stops)
        let viewport = MKCoordinateRegion(
            center: center,
            span: MKCoordinateSpan(latitudeDelta: 0.4, longitudeDelta: 0.4)
        )

        let culled = index.prioritizedStops(
            in: viewport,
            bookmarkedStopIDs: bookmarkedIDs,
            limit: 250
        )

        #expect(culled.count == 250)
        let culledIDs = Set(culled.map(\.id))
        #expect(bookmarkedIDs.isSubset(of: culledIDs))
    }

    // MARK: - StopAnnotationSync Integration

    @Test func `StopAnnotationSync culls 15,000 stops to cap while keeping bookmarks and selection`() {
        let stops = makeSyntheticMetroStops(count: 15_000)
        let center = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)
        let viewport = MKCoordinateRegion(
            center: center,
            span: MKCoordinateSpan(latitudeDelta: 0.3, longitudeDelta: 0.3)
        )

        let bookmarkID = UUID(uuidString: "CCCCCCCC-CCCC-CCCC-CCCC-CCCCCCCCCCCC")!
        let bookmarkedStopID = stops[0].id
        let selectedStopID = stops[1].id

        let changes = StopAnnotationSync.changes(
            existingStopIDs: [],
            existingBookmarks: [],
            incomingStops: stops,
            viewport: viewport,
            spanFactor: 1.0,
            maxStopCount: 250,
            bookmarksByStopID: [bookmarkedStopID: bookmarkID],
            selectedStopIDs: [selectedStopID],
            isStopsLayerEnabled: true
        )

        #expect(changes.bookmarkIDsToAdd == [bookmarkID])
        #expect(!changes.stopIDsToAdd.contains(bookmarkedStopID))
        #expect(changes.stopIDsToAdd.contains(selectedStopID))
        #expect(changes.stopIDsToAdd.count == 250)
    }

    @Test func `StopAnnotationSync keeps in-viewport standard stops when band-only high-frequency stops exceed cap`() {
        let center = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)
        let viewport = MKCoordinateRegion(
            center: center,
            span: MKCoordinateSpan(latitudeDelta: 0.04, longitudeDelta: 0.04)
        )

        var stops: [Stop] = []
        var centerStandardIDs: Set<StopID> = []
        for i in 0..<10 {
            let id = "center_std_\(i)"
            centerStandardIDs.insert(id)
            stops.append(makeStop(
                id: id,
                latitude: center.latitude + Double(i) * 0.0005,
                longitude: center.longitude,
                routeIDs: ["r1"]
            ))
        }

        // 260 high-frequency stops outside the 1.0x viewport (half-span = 0.02)
        // but inside the 1.5x band (band half-span = 0.03).
        for i in 0..<260 {
            let offset = 0.021 + (Double(i) / 260.0) * 0.008
            stops.append(makeStop(
                id: "band_hf_\(i)",
                latitude: center.latitude + offset,
                longitude: center.longitude,
                routeIDs: ["r1", "r2", "r3", "r4", "r5"]
            ))
        }

        let changes = StopAnnotationSync.changes(
            existingStopIDs: [],
            existingBookmarks: [],
            incomingStops: stops,
            viewport: viewport,
            spanFactor: 1.5,
            maxStopCount: 250,
            bookmarksByStopID: [:],
            selectedStopIDs: [],
            isStopsLayerEnabled: true
        )

        #expect(changes.stopIDsToAdd.count == 250)
        #expect(centerStandardIDs.isSubset(of: changes.stopIDsToAdd))
    }

    @Test func `StopAnnotationSync bookmarked stops do not consume unbookmarked stop cap slots`() {
        let center = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)
        let viewport = MKCoordinateRegion(
            center: center,
            span: MKCoordinateSpan(latitudeDelta: 0.1, longitudeDelta: 0.1)
        )

        var stops: [Stop] = []
        var bookmarksByStopID: [StopID: UUID] = [:]
        for i in 0..<3 {
            let id = "bm_\(i)"
            stops.append(makeStop(id: id, latitude: center.latitude, longitude: center.longitude, routeIDs: ["r1"]))
            bookmarksByStopID[id] = UUID()
        }
        for i in 0..<6 {
            stops.append(makeStop(
                id: "std_\(i)",
                latitude: center.latitude + Double(i) * 0.001,
                longitude: center.longitude,
                routeIDs: ["r1"]
            ))
        }

        let changes = StopAnnotationSync.changes(
            existingStopIDs: [],
            existingBookmarks: [],
            incomingStops: stops,
            viewport: viewport,
            spanFactor: 1.0,
            maxStopCount: 5,
            bookmarksByStopID: bookmarksByStopID,
            selectedStopIDs: [],
            isStopsLayerEnabled: true
        )

        #expect(changes.bookmarkIDsToAdd.count == 3)
        #expect(changes.stopIDsToAdd.count == 5)
        #expect(changes.stopIDsToAdd.isDisjoint(with: Set(bookmarksByStopID.keys)))
    }

    @Test func `StopAnnotationSync does not double-count a selected stop that would win a viewport slot`() {
        let center = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)
        let viewport = MKCoordinateRegion(
            center: center,
            span: MKCoordinateSpan(latitudeDelta: 0.1, longitudeDelta: 0.1)
        )

        // The selected stop is right at the center and high-frequency, so it would
        // win a slot on its own; reserving a slot separately must not drop the
        // total annotation count to maxStopCount - 1.
        let selectedStop = makeStop(
            id: "selected_center",
            latitude: center.latitude,
            longitude: center.longitude,
            routeIDs: ["r1", "r2", "r3", "r4"]
        )
        var stops = [selectedStop]
        for i in 0..<9 {
            stops.append(makeStop(
                id: "other_\(i)",
                latitude: center.latitude + Double(i + 1) * 0.001,
                longitude: center.longitude,
                routeIDs: ["r1"]
            ))
        }

        let changes = StopAnnotationSync.changes(
            existingStopIDs: [selectedStop.id],
            existingBookmarks: [],
            incomingStops: stops,
            viewport: viewport,
            spanFactor: 1.0,
            maxStopCount: 5,
            bookmarksByStopID: [:],
            selectedStopIDs: [selectedStop.id],
            isStopsLayerEnabled: true
        )

        let resultingStopIDs = Set([selectedStop.id]).subtracting(changes.stopIDsToRemove).union(changes.stopIDsToAdd)
        #expect(resultingStopIDs.contains(selectedStop.id))
        #expect(resultingStopIDs.count == 5)
    }

    @Test func `StopAnnotationSync no-viewport cap reserves selection before testing incoming count`() {
        let incomingStops = (0..<250).map { i in
            makeStop(
                id: "incoming_\(i)",
                latitude: 47.6062 + Double(i) * 0.0001,
                longitude: -122.3321,
                routeIDs: ["r1"]
            )
        }

        // Case 1: Selected existing stop is outside the 250 incoming stops.
        // Without applying selection reservation first, 250 + 1 would produce 251 stops.
        let offIncomingSelectedID = "existing_selected"
        let changesOutside = StopAnnotationSync.changes(
            existingStopIDs: [offIncomingSelectedID],
            existingBookmarks: [],
            incomingStops: incomingStops,
            viewport: nil,
            maxStopCount: 250,
            bookmarksByStopID: [:],
            selectedStopIDs: [offIncomingSelectedID],
            isStopsLayerEnabled: true
        )
        let resultingOutside = Set([offIncomingSelectedID])
            .subtracting(changesOutside.stopIDsToRemove)
            .union(changesOutside.stopIDsToAdd)
        #expect(resultingOutside.contains(offIncomingSelectedID))
        #expect(resultingOutside.count == 250)

        // Case 2: Selected stop is already one of the 250 incoming stops.
        // All 250 incoming stops should remain without dropping one.
        let inIncomingSelectedID = incomingStops[0].id
        let changesInside = StopAnnotationSync.changes(
            existingStopIDs: [inIncomingSelectedID],
            existingBookmarks: [],
            incomingStops: incomingStops,
            viewport: nil,
            maxStopCount: 250,
            bookmarksByStopID: [:],
            selectedStopIDs: [inIncomingSelectedID],
            isStopsLayerEnabled: true
        )
        let resultingInside = Set([inIncomingSelectedID])
            .subtracting(changesInside.stopIDsToRemove)
            .union(changesInside.stopIDsToAdd)
        #expect(resultingInside.contains(inIncomingSelectedID))
        #expect(resultingInside.count == 250)
    }
}

@Suite(.serialized)
final class MapAnnotationViewportRecullTests: OBATestCase {

    private var queue: OperationQueue!

    @MainActor
    private final class StopsRecorder: NSObject, MapRegionDelegate {
        var deliveryCount = 0
        func mapRegionManager(_ manager: MapRegionManager, stopsUpdated stops: [Stop]) {
            deliveryCount += 1
        }
    }

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    private func makeSizedManager() -> MapRegionManager {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let manager = MapRegionManager(application: application)
        manager.mapView.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
        return manager
    }

    private func makeGridStops(prefix: String, count: Int, in region: MKCoordinateRegion) -> [Stop] {
        let cols = max(1, Int(ceil(sqrt(Double(count)))))
        return (0..<count).map { i in
            let row = Double(i / cols) - Double(cols) * 0.5
            let col = Double(i % cols) - Double(cols) * 0.5
            return Stop(
                id: "\(prefix)_\(i)",
                name: "\(prefix) \(i)",
                location: CLLocation(
                    latitude: region.center.latitude + row * region.span.latitudeDelta * 0.02,
                    longitude: region.center.longitude + col * region.span.longitudeDelta * 0.02
                ),
                routeIDs: ["r1"]
            )
        }
    }

    @Test @MainActor
    func `Camera settle re-culls retained stops from stopIndex while preserving search and zoom guards`() {
        let manager = makeSizedManager()
        defer { manager.cameraCoordinator.cancelUIKitStopsRequest() }

        let rectA = MKMapRect(
            origin: MKMapPoint(CLLocationCoordinate2D(latitude: 47.61, longitude: -122.34)),
            size: MKMapSize(width: 10_000, height: 10_000)
        )
        manager.mapView.visibleMapRect = rectA
        let regionA = manager.mapView.region

        let rectB = MKMapRect(
            origin: MKMapPoint(CLLocationCoordinate2D(latitude: 47.67, longitude: -122.25)),
            size: MKMapSize(width: 10_000, height: 10_000)
        )
        manager.mapView.visibleMapRect = rectB
        let regionB = manager.mapView.region

        let stopsA = makeGridStops(prefix: "area_a", count: 260, in: regionA)
        let stopsB = makeGridStops(prefix: "area_b", count: 10, in: regionB)
        let stopsBIDs = Set(stopsB.map(\.id))

        let stopsRecorder = StopsRecorder()
        manager.addDelegate(stopsRecorder)

        manager.mapView.visibleMapRect = rectA
        manager.annotationAdapter.setStops(stopsA + stopsB)

        let initialStopIDs = Set(manager.mapView.annotations.compactMap { ($0 as? Stop)?.id })
        #expect(initialStopIDs.count == StopsMapLayer.defaultDensityBudget)
        #expect(initialStopIDs.isDisjoint(with: stopsBIDs))
        let deliveriesBeforePan = stopsRecorder.deliveryCount

        // Pan to region B and settle without any new fetch/setStops call.
        manager.mapView.visibleMapRect = rectB
        manager.mapView(manager.mapView, regionDidChangeAnimated: false)

        let pannedStopIDs = Set(manager.mapView.annotations.compactMap { ($0 as? Stop)?.id })
        #expect(stopsBIDs.isSubset(of: pannedStopIDs))
        #expect(pannedStopIDs.count <= StopsMapLayer.defaultDensityBudget)
        #expect(stopsRecorder.deliveryCount == deliveriesBeforePan)

        // Search guard: single search result suppresses ambient re-culling.
        manager.searchResponse = SearchResponse(
            request: SearchRequest(query: "10", type: .route),
            results: [NSObject()],
            boundingRegion: nil,
            error: nil
        )
        manager.mapView.visibleMapRect = rectA
        manager.mapView(manager.mapView, regionDidChangeAnimated: false)
        #expect(Set(manager.mapView.annotations.compactMap { ($0 as? Stop)?.id }) == pannedStopIDs)

        // Zoom guard: zooming out past requiredHeightToShowStops clears stops.
        manager.searchResponse = nil
        manager.mapView.visibleMapRect = MKMapRect(
            origin: MKMapPoint(regionA.center),
            size: MKMapSize(width: 500_000, height: 500_000)
        )
        manager.mapView(manager.mapView, regionDidChangeAnimated: false)
        #expect(manager.mapView.annotations.compactMap { $0 as? Stop }.isEmpty)
    }
}

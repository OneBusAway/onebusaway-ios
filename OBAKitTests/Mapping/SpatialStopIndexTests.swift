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
        #expect(changes.stopIDsToAdd.count <= 250)
    }
}

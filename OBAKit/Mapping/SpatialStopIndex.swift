//
//  SpatialStopIndex.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import MapKit
import OBAKitCore

/// A lightweight QuadTree spatial index over `Stop` coordinates supporting
/// fast viewport queries and priority-capped culling for large metro datasets.
///
/// Priority order when a viewport band exceeds its render cap:
/// 1. Stops inside the actual `1.0×` viewport ahead of band-only off-screen stops
/// 2. Within each visibility group:
///    a. Bookmarked stops
///    b. High-frequency / rapid-transit stops (rail, subway, light rail, ferry, or `>= highFrequencyRouteThreshold` routes)
///    c. Nearest stops to the viewport center (antimeridian-wrapped longitude distance)
final class SpatialStopIndex {

    static let defaultHighFrequencyRouteThreshold = 4

    struct CoordinateBounds: Equatable {
        let minLat: Double
        let maxLat: Double
        let minLon: Double
        let maxLon: Double

        static let world = CoordinateBounds(minLat: -90.0, maxLat: 90.0, minLon: -180.0, maxLon: 180.0)

        /// Builds non-wrapping query bounding boxes for `region` scaled by `spanFactor`.
        /// Regions crossing or touching the ±180° antimeridian split into two disjoint
        /// longitude boxes so stops stored at either `-180°` or `+180°` are included.
        static func queryBoxes(for region: MKCoordinateRegion, spanFactor: Double = 1.0) -> [CoordinateBounds] {
            let factor = max(0.0, spanFactor)
            let latHalf = max(0.0, region.span.latitudeDelta * 0.5 * factor)
            let lonHalf = max(0.0, region.span.longitudeDelta * 0.5 * factor)

            let minLat = max(-90.0, region.center.latitude - latHalf)
            let maxLat = min(90.0, region.center.latitude + latHalf)

            if lonHalf >= 180.0 {
                return [CoordinateBounds(minLat: minLat, maxLat: maxLat, minLon: -180.0, maxLon: 180.0)]
            }

            let rawMinLon = region.center.longitude - lonHalf
            let rawMaxLon = region.center.longitude + lonHalf

            if rawMinLon <= -180.0 && rawMaxLon >= 180.0 {
                return [CoordinateBounds(minLat: minLat, maxLat: maxLat, minLon: -180.0, maxLon: 180.0)]
            } else if rawMinLon <= -180.0 {
                return [
                    CoordinateBounds(minLat: minLat, maxLat: maxLat, minLon: -180.0, maxLon: rawMaxLon),
                    CoordinateBounds(minLat: minLat, maxLat: maxLat, minLon: rawMinLon + 360.0, maxLon: 180.0),
                ]
            } else if rawMaxLon >= 180.0 {
                return [
                    CoordinateBounds(minLat: minLat, maxLat: maxLat, minLon: rawMinLon, maxLon: 180.0),
                    CoordinateBounds(minLat: minLat, maxLat: maxLat, minLon: -180.0, maxLon: rawMaxLon - 360.0),
                ]
            } else {
                return [CoordinateBounds(minLat: minLat, maxLat: maxLat, minLon: rawMinLon, maxLon: rawMaxLon)]
            }
        }

        func contains(latitude: Double, longitude: Double) -> Bool {
            latitude >= minLat && latitude <= maxLat && longitude >= minLon && longitude <= maxLon
        }

        func contains(_ coordinate: CLLocationCoordinate2D) -> Bool {
            contains(latitude: coordinate.latitude, longitude: coordinate.longitude)
        }

        func intersects(_ other: CoordinateBounds) -> Bool {
            !(other.maxLat < minLat || other.minLat > maxLat || other.maxLon < minLon || other.minLon > maxLon)
        }

        func containsBounds(_ other: CoordinateBounds) -> Bool {
            other.minLat >= minLat && other.maxLat <= maxLat && other.minLon >= minLon && other.maxLon <= maxLon
        }
    }

    private struct Entry {
        let stop: Stop
        let latitude: Double
        let longitude: Double

        init(stop: Stop) {
            self.stop = stop
            let coordinate = stop.coordinate
            self.latitude = coordinate.latitude
            self.longitude = coordinate.longitude
        }
    }

    private final class QuadNode {
        let bounds: CoordinateBounds
        let depth: Int
        var items: [Entry] = []
        var nw: QuadNode?
        var ne: QuadNode?
        var sw: QuadNode?
        var se: QuadNode?

        var isLeaf: Bool {
            nw == nil && ne == nil && sw == nil && se == nil
        }

        init(bounds: CoordinateBounds, depth: Int) {
            self.bounds = bounds
            self.depth = depth
        }

        func insert(_ entry: Entry, bucketCapacity: Int, maxDepth: Int) {
            if isLeaf {
                items.append(entry)
                if items.count > bucketCapacity && depth < maxDepth {
                    subdivide(bucketCapacity: bucketCapacity, maxDepth: maxDepth)
                }
                return
            }

            child(forLatitude: entry.latitude, longitude: entry.longitude)
                .insert(entry, bucketCapacity: bucketCapacity, maxDepth: maxDepth)
        }

        @discardableResult
        func remove(stopID: StopID, latitude: Double, longitude: Double) -> Bool {
            if isLeaf {
                guard let index = items.firstIndex(where: { $0.stop.id == stopID }) else {
                    return false
                }
                items.remove(at: index)
                return true
            }

            let midLat = (bounds.minLat + bounds.maxLat) * 0.5
            let midLon = (bounds.minLon + bounds.maxLon) * 0.5
            let target: QuadNode?
            if latitude >= midLat {
                target = longitude >= midLon ? ne : nw
            } else {
                target = longitude >= midLon ? se : sw
            }
            return target?.remove(stopID: stopID, latitude: latitude, longitude: longitude) ?? false
        }

        func query(_ queryBounds: CoordinateBounds, into result: inout [Stop]) {
            guard bounds.intersects(queryBounds) else { return }

            if queryBounds.containsBounds(bounds) {
                collectAll(into: &result)
                return
            }

            if isLeaf {
                for item in items where queryBounds.contains(latitude: item.latitude, longitude: item.longitude) {
                    result.append(item.stop)
                }
                return
            }

            nw?.query(queryBounds, into: &result)
            ne?.query(queryBounds, into: &result)
            sw?.query(queryBounds, into: &result)
            se?.query(queryBounds, into: &result)
        }

        private func collectAll(into result: inout [Stop]) {
            if isLeaf {
                for item in items {
                    result.append(item.stop)
                }
                return
            }
            nw?.collectAll(into: &result)
            ne?.collectAll(into: &result)
            sw?.collectAll(into: &result)
            se?.collectAll(into: &result)
        }

        private func subdivide(bucketCapacity: Int, maxDepth: Int) {
            let existing = items
            items.removeAll(keepingCapacity: false)
            for item in existing {
                child(forLatitude: item.latitude, longitude: item.longitude)
                    .insert(item, bucketCapacity: bucketCapacity, maxDepth: maxDepth)
            }
        }

        private func child(forLatitude latitude: Double, longitude: Double) -> QuadNode {
            let midLat = (bounds.minLat + bounds.maxLat) * 0.5
            let midLon = (bounds.minLon + bounds.maxLon) * 0.5
            if latitude >= midLat {
                if longitude >= midLon {
                    if let ne { return ne }
                    let node = QuadNode(
                        bounds: CoordinateBounds(minLat: midLat, maxLat: bounds.maxLat, minLon: midLon, maxLon: bounds.maxLon),
                        depth: depth + 1
                    )
                    ne = node
                    return node
                } else {
                    if let nw { return nw }
                    let node = QuadNode(
                        bounds: CoordinateBounds(minLat: midLat, maxLat: bounds.maxLat, minLon: bounds.minLon, maxLon: midLon),
                        depth: depth + 1
                    )
                    nw = node
                    return node
                }
            } else {
                if longitude >= midLon {
                    if let se { return se }
                    let node = QuadNode(
                        bounds: CoordinateBounds(minLat: bounds.minLat, maxLat: midLat, minLon: midLon, maxLon: bounds.maxLon),
                        depth: depth + 1
                    )
                    se = node
                    return node
                } else {
                    if let sw { return sw }
                    let node = QuadNode(
                        bounds: CoordinateBounds(minLat: bounds.minLat, maxLat: midLat, minLon: bounds.minLon, maxLon: midLon),
                        depth: depth + 1
                    )
                    sw = node
                    return node
                }
            }
        }
    }

    private let bucketCapacity: Int
    private let maxDepth: Int
    private let highFrequencyRouteThreshold: Int

    private var stopsByID: [StopID: Stop] = [:]
    private var root: QuadNode

    init(
        stops: [Stop] = [],
        bucketCapacity: Int = 24,
        maxDepth: Int = 20,
        highFrequencyRouteThreshold: Int = SpatialStopIndex.defaultHighFrequencyRouteThreshold
    ) {
        self.bucketCapacity = max(1, bucketCapacity)
        self.maxDepth = max(1, maxDepth)
        self.highFrequencyRouteThreshold = max(1, highFrequencyRouteThreshold)
        self.root = QuadNode(bounds: .world, depth: 0)
        if !stops.isEmpty {
            replaceAll(with: stops)
        }
    }

    var count: Int { stopsByID.count }
    var isEmpty: Bool { stopsByID.isEmpty }
    var allStops: [Stop] { Array(stopsByID.values) }

    func stop(forID id: StopID) -> Stop? {
        stopsByID[id]
    }

    func contains(stopID: StopID) -> Bool {
        stopsByID[stopID] != nil
    }

    /// Inserts new stops and replaces changed ones, preserving existing `Stop`
    /// instance identity when `isEqual(_:)` returns `true`.
    @discardableResult
    func upsert(_ stops: [Stop]) -> Bool {
        var mutated = false
        for stop in stops {
            if let existing = stopsByID[stop.id] {
                if existing.isEqual(stop) {
                    continue
                }
                let coordinate = existing.coordinate
                root.remove(stopID: existing.id, latitude: coordinate.latitude, longitude: coordinate.longitude)
            }
            stopsByID[stop.id] = stop
            root.insert(Entry(stop: stop), bucketCapacity: bucketCapacity, maxDepth: maxDepth)
            mutated = true
        }
        return mutated
    }

    func replaceAll(with stops: [Stop]) {
        stopsByID.removeAll(keepingCapacity: true)
        root = QuadNode(bounds: .world, depth: 0)
        for stop in stops {
            if let previous = stopsByID[stop.id] {
                let coordinate = previous.coordinate
                root.remove(stopID: previous.id, latitude: coordinate.latitude, longitude: coordinate.longitude)
            }
            stopsByID[stop.id] = stop
            root.insert(Entry(stop: stop), bucketCapacity: bucketCapacity, maxDepth: maxDepth)
        }
    }

    func remove(stopIDs: some Sequence<StopID>) {
        for stopID in stopIDs {
            guard let existing = stopsByID.removeValue(forKey: stopID) else { continue }
            let coordinate = existing.coordinate
            root.remove(stopID: stopID, latitude: coordinate.latitude, longitude: coordinate.longitude)
        }
    }

    func removeAll() {
        stopsByID.removeAll()
        root = QuadNode(bounds: .world, depth: 0)
    }

    func stops(in bounds: CoordinateBounds) -> [Stop] {
        var result: [Stop] = []
        root.query(bounds, into: &result)
        return result
    }

    func stops(in region: MKCoordinateRegion, spanFactor: Double = 1.0) -> [Stop] {
        let boxes = CoordinateBounds.queryBoxes(for: region, spanFactor: spanFactor)
        var result: [Stop] = []
        for box in boxes {
            root.query(box, into: &result)
        }
        return result
    }

    /// Queries stops within `region` (expanded by `spanFactor`) and caps them
    /// visibility-first: stops inside the actual `1.0×` viewport are always
    /// ranked ahead of band-only off-screen stops, with
    /// `bookmarked > high-frequency > nearest center` applied within each group.
    func prioritizedStops(
        in region: MKCoordinateRegion,
        spanFactor: Double = 1.0,
        bookmarkedStopIDs: Set<StopID>,
        limit: Int
    ) -> [Stop] {
        guard limit > 0 else { return [] }
        let candidates = stops(in: region, spanFactor: spanFactor)
        return Self.prioritize(
            candidates,
            center: region.center,
            visibleViewport: spanFactor > 1.0 ? region : nil,
            bookmarkedStopIDs: bookmarkedStopIDs,
            limit: limit,
            highFrequencyRouteThreshold: highFrequencyRouteThreshold
        )
    }

    static func isHighFrequency(
        _ stop: Stop,
        routeThreshold: Int = defaultHighFrequencyRouteThreshold
    ) -> Bool {
        let routeCount = max(stop.routes?.count ?? 0, stop.routeIDs.count)
        if routeCount >= routeThreshold {
            return true
        }
        switch stop.prioritizedRouteTypeForDisplay {
        case .ferry, .lightRail, .subway, .rail:
            return true
        case .bus, .cableCar, .gondola, .funicular, .unknown:
            return false
        }
    }

    /// Selects up to `limit` stops, ranking visibility first when `visibleViewport`
    /// is provided so stops inside the actual `1.0×` viewport always outrank
    /// band-only off-screen stops.
    ///
    /// Within each visibility group, stops are ordered by:
    /// 1. Bookmarked stops
    /// 2. High-frequency / rapid-transit stops
    /// 3. Nearest to `center` using antimeridian-wrapped longitude distance (with `stop.id` tie-breaker)
    static func prioritize(
        _ stops: [Stop],
        center: CLLocationCoordinate2D,
        visibleViewport: MKCoordinateRegion? = nil,
        bookmarkedStopIDs: Set<StopID>,
        limit: Int,
        highFrequencyRouteThreshold: Int = defaultHighFrequencyRouteThreshold
    ) -> [Stop] {
        guard limit > 0, !stops.isEmpty else { return [] }
        guard stops.count > limit else { return stops }

        guard let visibleViewport else {
            return prioritizeGroup(
                stops,
                center: center,
                bookmarkedStopIDs: bookmarkedStopIDs,
                limit: limit,
                highFrequencyRouteThreshold: highFrequencyRouteThreshold
            )
        }

        let visibleBoxes = CoordinateBounds.queryBoxes(for: visibleViewport, spanFactor: 1.0)
        var inViewport: [Stop] = []
        var bandOnly: [Stop] = []
        inViewport.reserveCapacity(min(stops.count, limit))

        for stop in stops {
            let coordinate = stop.coordinate
            if visibleBoxes.contains(where: { $0.contains(coordinate) }) {
                inViewport.append(stop)
            } else {
                bandOnly.append(stop)
            }
        }

        if inViewport.count >= limit {
            return prioritizeGroup(
                inViewport,
                center: center,
                bookmarkedStopIDs: bookmarkedStopIDs,
                limit: limit,
                highFrequencyRouteThreshold: highFrequencyRouteThreshold
            )
        }

        var result = inViewport
        let remaining = limit - inViewport.count
        result.append(contentsOf: prioritizeGroup(
            bandOnly,
            center: center,
            bookmarkedStopIDs: bookmarkedStopIDs,
            limit: remaining,
            highFrequencyRouteThreshold: highFrequencyRouteThreshold
        ))
        return result
    }

    private static func prioritizeGroup(
        _ stops: [Stop],
        center: CLLocationCoordinate2D,
        bookmarkedStopIDs: Set<StopID>,
        limit: Int,
        highFrequencyRouteThreshold: Int
    ) -> [Stop] {
        guard limit > 0, !stops.isEmpty else { return [] }
        guard stops.count > limit else { return stops }

        var bookmarked: [Stop] = []
        var highFrequency: [Stop] = []
        var standard: [Stop] = []

        for stop in stops {
            if bookmarkedStopIDs.contains(stop.id) {
                bookmarked.append(stop)
            } else if isHighFrequency(stop, routeThreshold: highFrequencyRouteThreshold) {
                highFrequency.append(stop)
            } else {
                standard.append(stop)
            }
        }

        if bookmarked.count >= limit {
            return Array(
                bookmarked
                    .sorted { lhs, rhs in
                        let lhsFreq = isHighFrequency(lhs, routeThreshold: highFrequencyRouteThreshold)
                        let rhsFreq = isHighFrequency(rhs, routeThreshold: highFrequencyRouteThreshold)
                        if lhsFreq != rhsFreq { return lhsFreq && !rhsFreq }
                        return compareByDistanceThenID(lhs, rhs, center: center)
                    }
                    .prefix(limit)
            )
        }

        var result = bookmarked
        let remainingAfterBookmarks = limit - bookmarked.count

        if highFrequency.count >= remainingAfterBookmarks {
            let sortedHighFreq = highFrequency.sorted { compareByDistanceThenID($0, $1, center: center) }
            result.append(contentsOf: sortedHighFreq.prefix(remainingAfterBookmarks))
            return result
        }

        result.append(contentsOf: highFrequency)
        let remainingAfterHighFreq = remainingAfterBookmarks - highFrequency.count
        let sortedStandard = standard.sorted { compareByDistanceThenID($0, $1, center: center) }
        result.append(contentsOf: sortedStandard.prefix(remainingAfterHighFreq))
        return result
    }

    private static func compareByDistanceThenID(
        _ lhs: Stop,
        _ rhs: Stop,
        center: CLLocationCoordinate2D
    ) -> Bool {
        let lhsDist = wrappedSquaredDistance(lhs, to: center)
        let rhsDist = wrappedSquaredDistance(rhs, to: center)
        if lhsDist != rhsDist {
            return lhsDist < rhsDist
        }
        return lhs.id < rhs.id
    }

    /// Squared distance using the shortest angular longitude difference across
    /// the ±180° antimeridian, scaled by `cos(center.latitude)`.
    private static func wrappedSquaredDistance(
        _ stop: Stop,
        to center: CLLocationCoordinate2D
    ) -> Double {
        let coordinate = stop.coordinate
        let dLat = coordinate.latitude - center.latitude
        let rawDLon = abs(coordinate.longitude - center.longitude).truncatingRemainder(dividingBy: 360.0)
        let wrappedDLon = min(rawDLon, 360.0 - rawDLon)
        let dLon = wrappedDLon * cos(center.latitude * .pi / 180.0)
        return dLat * dLat + dLon * dLon
    }
}

//
//  StopClusterTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import MapKit
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

/// Stops at the same location used to draw one pin on top of another, so the
/// buried stop couldn't be tapped. Stop pins now cluster, and a cluster that
/// zooming can't separate offers a list instead.
///
/// See: https://github.com/OneBusAway/onebusaway-ios/issues/515
@MainActor
@Suite(.serialized)
final class StopClusterTests {

    private let stops: [Stop]

    init() throws {
        stops = try Fixtures.loadSomeStops()
    }

    private func makeStop(
        id: String,
        code: String,
        name: String,
        direction: String? = nil,
        routeIDs: [String] = [],
        routes: [Route]? = nil
    ) throws -> Stop {
        var dict: [String: Any] = [
            "id": id,
            "code": code,
            "name": name,
            "lat": 47.6062,
            "lon": -122.3321,
            "locationType": 0,
            "routeIds": routeIDs
        ]
        if let direction {
            dict["direction"] = direction
        }
        let stop = try Fixtures.dictionaryToModel(type: Stop.self, dictionary: dict)
        if let routes {
            stop.routes = routes
        }
        return stop
    }

    private func makeRoute(
        id: String,
        shortName: String,
        longName: String? = nil,
        colorHex: String? = nil,
        textColorHex: String? = nil,
        agencyID: String = "1"
    ) throws -> Route {
        var dict: [String: Any] = [
            "id": id,
            "agencyId": agencyID,
            "shortName": shortName,
            "type": 3
        ]
        if let longName {
            dict["longName"] = longName
        }
        if let colorHex {
            dict["color"] = colorHex
        }
        if let textColorHex {
            dict["textColor"] = textColorHex
        }
        return try Fixtures.dictionaryToModel(type: Route.self, dictionary: dict)
    }

    private func cluster(_ members: [MKAnnotation]) -> MKClusterAnnotation {
        MKClusterAnnotation(memberAnnotations: members)
    }

    // MARK: - Identifying stop clusters

    @Test func `A cluster of stops and bookmarks is a stop cluster`() {
        let bookmark = Bookmark(name: "Home", regionIdentifier: 1, stop: stops[0])
        #expect(StopCluster.isStopCluster(cluster([bookmark, stops[1]])))
    }

    @Test func `A cluster of anything else is not a stop cluster`() {
        let pin = MKPointAnnotation()
        #expect(!StopCluster.isStopCluster(cluster([pin, MKPointAnnotation()])))
        #expect(!StopCluster.isStopCluster(stops[0]))
    }

    // MARK: - Members

    @Test func `A bookmarked stop is listed once, under the stop`() {
        let bookmark = Bookmark(name: "Home", regionIdentifier: 1, stop: stops[0])

        let listed = StopCluster.stops(in: [bookmark, stops[0], stops[1]])

        #expect(listed.map(\.id).sorted() == [stops[0].id, stops[1].id].sorted())
    }

    @Test func `Members are listed in a stable order regardless of map order`() {
        let forward = StopCluster.stops(in: [stops[0], stops[1], stops[2]])
        let reversed = StopCluster.stops(in: [stops[2], stops[1], stops[0]])

        #expect(forward.map(\.id) == reversed.map(\.id))
    }

    // MARK: - Co-location

    @Test func `Members at the same coordinate are co-located`() {
        let coordinate = CLLocationCoordinate2D(latitude: 47.6, longitude: -122.33)
        #expect(StopCluster.areCoLocated([coordinate, coordinate, coordinate]))
    }

    @Test func `Members a few meters apart are co-located`() {
        let first = CLLocationCoordinate2D(latitude: 47.6, longitude: -122.33)
        let second = CLLocationCoordinate2D(latitude: 47.60005, longitude: -122.33)  // ~5.6 m north

        #expect(StopCluster.areCoLocated([first, second]))
    }

    @Test func `Members a block apart are not co-located, because zooming separates them`() {
        let first = CLLocationCoordinate2D(latitude: 47.6, longitude: -122.33)
        let second = CLLocationCoordinate2D(latitude: 47.601, longitude: -122.33)  // ~111 m north

        #expect(!StopCluster.areCoLocated([first, second]))
    }

    @Test func `Any far-apart pair makes the cluster not co-located`() {
        let base = CLLocationCoordinate2D(latitude: 47.6, longitude: -122.33)
        let far = CLLocationCoordinate2D(latitude: 47.601, longitude: -122.33)

        #expect(!StopCluster.areCoLocated([base, base, far]))
    }

    // MARK: - Picker titles

    @Test func `Picker titles carry the code and direction that tell co-located stops apart`() {
        let stop = stops[0]
        let title = StopCluster.pickerTitle(for: stop)

        #expect(title.hasPrefix(stop.name))
        #expect(title.contains(Formatters.formattedCodeAndDirection(stop: stop)))
    }

    @Test func `Picker title omits code segment when stop code is empty`() throws {
        let emptyCodeStop = try makeStop(id: "1_empty", code: "", name: "Unnamed Junction", direction: nil)
        #expect(StopCluster.pickerTitle(for: emptyCodeStop) == "Unnamed Junction")

        let stopWithDirOnly = try makeStop(id: "1_empty_dir", code: "", name: "Unnamed Junction", direction: "N")
        let expectedNorth = try #require(Formatters.adjectiveFormOfCardinalDirection(.n))
        #expect(StopCluster.pickerTitle(for: stopWithDirOnly) == "Unnamed Junction · \(expectedNorth)")
    }

    // MARK: - Annotation views

    @Test func `Stop pins share one clustering identifier across reuse when clustering is on`() {
        let delegate = ClusteringDelegateStub(clustersStops: true)
        let view = StopAnnotationView(annotation: stops[0], reuseIdentifier: nil)
        view.delegate = delegate
        view.prepareForDisplay()
        #expect(view.clusteringIdentifier == StopCluster.clusteringIdentifier)

        view.prepareForReuse()
        view.prepareForDisplay()
        #expect(view.clusteringIdentifier == StopCluster.clusteringIdentifier)
    }

    @Test func `Stop pins don't cluster when clustering is off`() {
        let delegate = ClusteringDelegateStub(clustersStops: false)
        let view = StopAnnotationView(annotation: stops[0], reuseIdentifier: nil)
        #expect(view.clusteringIdentifier == nil)

        view.delegate = delegate
        view.prepareForDisplay()
        #expect(view.clusteringIdentifier == nil)
    }

    @Test func `The cluster view shows how many stops it holds`() {
        let view = StopClusterAnnotationView(annotation: cluster([stops[0], stops[1], stops[2]]), reuseIdentifier: nil)
        view.prepareForDisplay()

        #expect(view.glyphText == "3")
    }

    // MARK: - Brand tint (#1552)

    /// `prepareForReuse()` resets a marker's tints to MapKit's stock red.
    @Test func `A recycled cluster view keeps the brand tint`() {
        let view = StopClusterAnnotationView(annotation: cluster([stops[0], stops[1]]), reuseIdentifier: nil)
        view.prepareForDisplay()
        let brandGlyph = view.glyphTintColor

        view.prepareForReuse()
        view.annotation = cluster([stops[2], stops[3]])

        #expect(view.markerTintColor == ThemeColors.shared.brand)
        #expect(view.glyphTintColor == brandGlyph)
    }

    /// The same through real MapKit: the second zoom-out builds its clusters from
    /// recycled views.
    @Test func `Clusters keep the brand tint across zoom cycles`() async throws {
        let mapView = MKMapView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        mapView.registerAnnotationView(StopAnnotationView.self)
        mapView.registerAnnotationView(StopClusterAnnotationView.self)
        let delegate = StopClusterMapDelegate()
        mapView.delegate = delegate

        let window = UIWindow(windowScene: try testWindowScene())
        window.frame = mapView.frame
        window.rootViewController = UIViewController()
        window.rootViewController?.view.addSubview(mapView)
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        func clusterViews() -> [StopClusterAnnotationView] {
            mapView.annotations(in: mapView.visibleMapRect)
                .compactMap { $0 as? MKClusterAnnotation }
                .compactMap { mapView.view(for: $0) as? StopClusterAnnotationView }
        }

        mapView.addAnnotations(stops)
        var firstPass: Set<ObjectIdentifier> = []
        for (span, clustered) in [(0.06, true), (0.004, false), (0.06, true)] {
            mapView.setRegion(
                MKCoordinateRegion(center: stops[0].coordinate, span: MKCoordinateSpan(latitudeDelta: span, longitudeDelta: span)),
                animated: false
            )
            await poll(until: { clusterViews().isEmpty != clustered }, timeout: .seconds(5), "clusters never \(clustered ? "formed" : "broke up")")
            if firstPass.isEmpty { firstPass = Set(clusterViews().map(ObjectIdentifier.init)) }
        }
        let views = clusterViews()
        try #require(!views.isEmpty, "the fixture's stops formed no clusters")
        // Without a recycled view this would pass on fresh ones and prove nothing.
        try #require(views.contains { firstPass.contains(ObjectIdentifier($0)) }, "no cluster view was recycled")
        for view in views {
            #expect(view.markerTintColor == ThemeColors.shared.brand)
        }
    }

    // MARK: - Accessibility

    @Test func `Under VoiceOver every cluster lists its stops instead of zooming`() {
        let first = CLLocationCoordinate2D(latitude: 47.6, longitude: -122.33)
        let blockAway = CLLocationCoordinate2D(latitude: 47.601, longitude: -122.33)

        #expect(!StopCluster.listsStopsOnSelection([first, blockAway], isVoiceOverRunning: false))
        #expect(StopCluster.listsStopsOnSelection([first, blockAway], isVoiceOverRunning: true))
        #expect(StopCluster.listsStopsOnSelection([first, first], isVoiceOverRunning: false))
    }

    @Test func `The cluster label is a pluralized stop count`() {
        #expect(StopCluster.accessibilityLabel(stopCount: 1) == "1 stop")
        #expect(StopCluster.accessibilityLabel(stopCount: 4) == "4 stops")
    }

    @Test func `The cluster value names the first few distinct stops`() {
        let value = StopCluster.accessibilityValue(for: Array(stops.prefix(5)))
        let distinctNames = Array(NSOrderedSet(array: stops.prefix(5).map(\.name))) as? [String] ?? []

        for name in distinctNames.prefix(StopCluster.accessibilityValueNameLimit) {
            #expect(value.contains(name))
        }
        for name in distinctNames.dropFirst(StopCluster.accessibilityValueNameLimit) {
            #expect(!value.contains(name))
        }
    }

    @Test func `Co-located stops sharing a name are named once`() {
        let value = StopCluster.accessibilityValue(for: [stops[0], stops[0]])
        #expect(value == stops[0].name)
    }

    @Test func `The cluster view is a labelled button with a value and hint`() {
        let view = StopClusterAnnotationView(annotation: cluster([stops[0], stops[1]]), reuseIdentifier: nil)
        view.prepareForDisplay()

        #expect(view.accessibilityLabel == "2 stops")
        #expect(view.accessibilityValue == StopCluster.accessibilityValue(for: StopCluster.stops(in: [stops[0], stops[1]])))
        #expect(view.accessibilityHint == StopCluster.accessibilityHint)
        #expect(view.accessibilityTraits.contains(.button))
    }

    @Test func `A bookmark pin reads as its stop, led by the bookmark name`() {
        let bookmark = Bookmark(name: "Home", regionIdentifier: 1, stop: stops[0])
        let label = StopAnnotationView.accessibilityLabel(for: bookmark)

        #expect(label == Formatters.formattedAccessibilityLabel(stop: stops[0], bookmarkName: "Home"))
        #expect(label?.hasPrefix("Home") == true)
    }

    @Test func `A stop pin keeps its stop label, and anything else falls back`() {
        #expect(StopAnnotationView.accessibilityLabel(for: stops[0]) == Formatters.formattedAccessibilityLabel(stop: stops[0]))
        #expect(StopAnnotationView.accessibilityLabel(for: MKPointAnnotation()) == nil)
    }

    @Test func `Stop pin exposes semantics for stop name, route context, alert state and button traits`() {
        let view = StopAnnotationView(annotation: stops[0], reuseIdentifier: nil)
        #expect(view.isAccessibilityElement)
        #expect(view.accessibilityTraits.contains(.button))
        #expect(view.stopName == stops[0].name)
        #expect(view.routeContext == StopAnnotationView.routeContext(for: stops[0]))
        #expect(view.accessibilityHint == StopAnnotationView.accessibilityHint)
        #expect(view.alertState == nil)
        #expect(view.accessibilityValue == nil)

        view.hasAlert = true
        #expect(view.hasAlert)
        #expect(view.alertState == Strings.serviceAlert)
        #expect(view.accessibilityValue == Strings.serviceAlert)
        // Alert is announced in accessibilityValue, keeping primary label uncluttered
        #expect(view.accessibilityLabel?.contains(Strings.serviceAlert) == false)
    }

    @Test func `Bookmark pin exposes bookmark name as stopName and has departures hint`() {
        let bookmark = Bookmark(name: "Work", regionIdentifier: 1, stop: stops[0])
        let view = StopAnnotationView(annotation: bookmark, reuseIdentifier: nil)
        #expect(view.stopName == "Work")
        #expect(view.accessibilityHint == StopAnnotationView.accessibilityHint)
        #expect(view.accessibilityTraits.contains(.button))
    }

    @Test func `areCoLocated handles empty and single coordinate inputs safely`() {
        #expect(StopCluster.areCoLocated([]))
        let single = CLLocationCoordinate2D(latitude: 47.6, longitude: -122.33)
        #expect(StopCluster.areCoLocated([single]))
    }

    @Test func `stops in members ignores unrecognised annotation types`() {
        let pin1 = MKPointAnnotation()
        let pin2 = MKPointAnnotation()
        #expect(StopCluster.stops(in: [pin1, pin2]).isEmpty)

        let mixed = StopCluster.stops(in: [pin1, stops[0], pin2])
        #expect(mixed.count == 1)
        #expect(mixed.first?.id == stops[0].id)
    }

    // MARK: - StopClusterPickerViewController

    /// A cluster with 25 stops builds a picker with all 25 rows reachable and searchable.
    @Test func `Picker displays all 25 stops and filters by name or route`() throws {
        var largeStops: [Stop] = []
        for i in 0 ..< 25 {
            let s = try makeStop(
                id: "1_cluster_\(i)",
                code: "C\(i)",
                name: "Cluster Stop \(i)",
                direction: i.isMultiple(of: 2) ? "N" : "S"
            )
            largeStops.append(s)
        }

        let picker = StopClusterPickerViewController(stops: largeStops)
        picker.loadViewIfNeeded()

        #expect(picker.tableView.numberOfRows(inSection: 0) == 25)
        for row in 0 ..< 25 {
            let cell = picker.tableView(picker.tableView, cellForRowAt: IndexPath(row: row, section: 0))
            #expect(cell.accessibilityLabel?.contains("Cluster Stop \(row)") == true)
        }

        picker.applyFilter(query: "Cluster Stop 24")
        #expect(picker.tableView.numberOfRows(inSection: 0) == 1)

        picker.applyFilter(query: "")
        #expect(picker.tableView.numberOfRows(inSection: 0) == 25)
    }

    /// VoiceOver: `StopClusterAnnotationView.accessibilityLabel` uses the pluralized
    /// stop count and delegates action guidance to `StopCluster.accessibilityHint`.
    @Test func `Cluster annotation view label contains stop count for 7 stops`() throws {
        var sevenStops: [Stop] = []
        for i in 0 ..< 7 {
            sevenStops.append(try makeStop(id: "1_seven_\(i)", code: "S\(i)", name: "Seven Stop \(i)"))
        }
        let clusterAnnotation = cluster(sevenStops)
        let view = StopClusterAnnotationView(annotation: clusterAnnotation, reuseIdentifier: nil)
        view.prepareForDisplay()

        let label = try #require(view.accessibilityLabel)
        #expect(label == StopCluster.accessibilityLabel(stopCount: 7))
        #expect(label.contains("7 stops"))
        #expect(view.accessibilityHint == StopCluster.accessibilityHint)
    }

    // MARK: - StopClusterPickerViewController Filter Boundaries

    @Test func `Picker filter resets to all stops when query is empty or whitespace only`() throws {
        let stopA = try makeStop(id: "1_a", code: "101", name: "Pike St & 4th Ave")
        let stopB = try makeStop(id: "1_b", code: "102", name: "Pine St & 5th Ave")
        let picker = StopClusterPickerViewController(stops: [stopA, stopB])
        picker.loadViewIfNeeded()

        picker.applyFilter(query: "Pike")
        #expect(picker.tableView.numberOfRows(inSection: 0) == 1)

        picker.applyFilter(query: "")
        #expect(picker.tableView.numberOfRows(inSection: 0) == 2)

        picker.applyFilter(query: "   \t\n   ")
        #expect(picker.tableView.numberOfRows(inSection: 0) == 2)
    }

    @Test func `Picker filter matches stop name and stop code case-insensitively`() throws {
        let stopA = try makeStop(id: "1_a", code: "CODE99", name: "University Street Station")
        let stopB = try makeStop(id: "1_b", code: "CODE100", name: "Westlake Station")
        let picker = StopClusterPickerViewController(stops: [stopA, stopB])
        picker.loadViewIfNeeded()

        picker.applyFilter(query: "uNiVeRsItY")
        try #require(picker.tableView.numberOfRows(inSection: 0) == 1)
        let cellA = picker.tableView(picker.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
        #expect(cellA.accessibilityLabel?.contains("University Street Station") == true)

        picker.applyFilter(query: "code99")
        #expect(picker.tableView.numberOfRows(inSection: 0) == 1)

        picker.applyFilter(query: "code100")
        try #require(picker.tableView.numberOfRows(inSection: 0) == 1)
        let cellB = picker.tableView(picker.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
        #expect(cellB.accessibilityLabel?.contains("Westlake Station") == true)
    }

    @Test func `Picker filter matches cardinal direction adjective names`() throws {
        let northStop = try makeStop(id: "1_n", code: "101", name: "3rd & Union", direction: "N")
        let southStop = try makeStop(id: "1_s", code: "102", name: "3rd & Union", direction: "S")
        let eastStop = try makeStop(id: "1_e", code: "103", name: "3rd & Union", direction: "E")
        let westStop = try makeStop(id: "1_w", code: "104", name: "3rd & Union", direction: "W")
        let picker = StopClusterPickerViewController(stops: [northStop, southStop, eastStop, westStop])
        picker.loadViewIfNeeded()

        picker.applyFilter(query: "northbound")
        try #require(picker.tableView.numberOfRows(inSection: 0) == 1)
        let cellN = picker.tableView(picker.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
        #expect(cellN.accessibilityLabel?.contains("101") == true)

        picker.applyFilter(query: "SOUTH")
        try #require(picker.tableView.numberOfRows(inSection: 0) == 1)
        let cellS = picker.tableView(picker.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
        #expect(cellS.accessibilityLabel?.contains("102") == true)

        picker.applyFilter(query: "Eastbound")
        #expect(picker.tableView.numberOfRows(inSection: 0) == 1)

        picker.applyFilter(query: "west")
        #expect(picker.tableView.numberOfRows(inSection: 0) == 1)
    }

    @Test func `Picker filter matches resolved route shortName and fallback route ID`() throws {
        let route44 = try makeRoute(id: "1_44", shortName: "44")
        let routeRapid = try makeRoute(id: "1_rapid", shortName: "RapidRide C")
        let stopWithRoutes = try makeStop(
            id: "1_routes",
            code: "201",
            name: "Market St & Ballard Ave",
            routes: [route44, routeRapid]
        )
        let stopWithFallbackIDs = try makeStop(
            id: "1_ids",
            code: "202",
            name: "Jackson St & 5th Ave",
            routeIDs: ["ST_550", "ST_554"]
        )
        let picker = StopClusterPickerViewController(stops: [stopWithRoutes, stopWithFallbackIDs])
        picker.loadViewIfNeeded()

        picker.applyFilter(query: "rapidride")
        try #require(picker.tableView.numberOfRows(inSection: 0) == 1)
        let cellR = picker.tableView(picker.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
        #expect(cellR.accessibilityLabel?.contains("Market St & Ballard Ave") == true)

        picker.applyFilter(query: "st_550")
        try #require(picker.tableView.numberOfRows(inSection: 0) == 1)
        let cellID = picker.tableView(picker.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
        #expect(cellID.accessibilityLabel?.contains("Jackson St & 5th Ave") == true)

        picker.applyFilter(query: "554")
        #expect(picker.tableView.numberOfRows(inSection: 0) == 1)
    }

    @Test func `Picker searches full route names and accepts queries without accents`() throws {
        let route = try makeRoute(id: "1_44", shortName: "44", longName: "Université–Centre-ville")
        let stop = try makeStop(id: "1_a", code: "201", name: "Gare Saint-Jérôme", routes: [route])
        let other = try makeStop(id: "1_b", code: "202", name: "Quai Central", routeIDs: ["1_550"])
        let picker = StopClusterPickerViewController(stops: [stop, other])
        picker.loadViewIfNeeded()

        for query in ["universite", "CENTRE-VILLE", "saint-jerome", "44"] {
            picker.applyFilter(query: query)
            try #require(picker.tableView.numberOfRows(inSection: 0) == 1)
            let match = picker.tableView(picker.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
            #expect(match.accessibilityLabel?.contains(stop.name) == true)
        }
    }

    @Test func `Picker filter query with no matches produces empty table view`() throws {
        let stopA = try makeStop(id: "1_a", code: "301", name: "Fremont Ave & 34th St")
        let stopB = try makeStop(id: "1_b", code: "302", name: "Fremont Ave & 35th St")
        let picker = StopClusterPickerViewController(stops: [stopA, stopB])
        picker.loadViewIfNeeded()

        picker.applyFilter(query: "NonExistentStopQueryXYZ")
        #expect(picker.tableView.numberOfRows(inSection: 0) == 0)

        picker.applyFilter(query: "   ")
        #expect(picker.tableView.numberOfRows(inSection: 0) == 2)
    }

    // MARK: - StopClusterPickerViewController Cell Configuration & Badges

    @Test func `Cell configuration displays primary route badge and multiple route subtitle joined`() throws {
        let routeB = try makeRoute(id: "1_b", shortName: "40", colorHex: "0055AA")
        let routeA = try makeRoute(id: "1_a", shortName: "7", colorHex: "CC0000")
        let stop = try makeStop(
            id: "1_stop",
            code: "401",
            name: "3rd Ave & Virginia St",
            direction: "NB",
            routes: [routeB, routeA]
        )
        let picker = StopClusterPickerViewController(stops: [stop])
        picker.loadViewIfNeeded()

        let cell = picker.tableView(picker.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
        let config = try #require(cell.contentConfiguration as? UIListContentConfiguration)

        #expect(config.text == "3rd Ave & Virginia St")
        // Subtitle joins direction/code and sorted routes
        let secondary = try #require(config.secondaryText)
        #expect(secondary.contains("401"))
        #expect(secondary.contains("7, 40"))
        // Image badge is rendered from primary route (alphanumerically sorted first: "7" with #CC0000)
        let badgeImage = try #require(config.image)
        func color(at point: CGPoint, in image: UIImage) -> UIColor? {
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            guard let context = CGContext(
                data: nil,
                width: 1,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }

            context.translateBy(x: -point.x, y: -point.y)
            UIGraphicsPushContext(context)
            image.draw(at: .zero)
            UIGraphicsPopContext()

            guard let data = context.data else { return nil }
            let pixel = data.bindMemory(to: UInt8.self, capacity: 4)
            return UIColor(
                red: CGFloat(pixel[0]) / 255.0,
                green: CGFloat(pixel[1]) / 255.0,
                blue: CGFloat(pixel[2]) / 255.0,
                alpha: CGFloat(pixel[3]) / 255.0
            )
        }

        // Sample near top-left inside corner radius (e.g. x: 5, y: 5) to verify primary route color (#CC0000)
        let cornerColor = try #require(color(at: CGPoint(x: 5, y: 5), in: badgeImage))
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        cornerColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        #expect(r > 0.7, "Primary route badge fill should reflect route 7 color (#CC0000)")
        #expect(b < 0.2, "Primary route badge fill should not be route 40 blue")

        #expect(cell.accessibilityLabel?.contains("7, 40") == true)
        #expect(cell.accessibilityTraits == .button)
    }

    @Test func `Cell configuration falls back to routeIDs when routes are nil or empty`() throws {
        let stopWithIDsAndNilRoutes = try makeStop(
            id: "1_stop_ids_nil",
            code: "501",
            name: "Stewart St & 7th Ave",
            routeIDs: ["RouteA", "RouteB"],
            routes: nil
        )
        let stopWithIDsAndEmptyRoutes = try makeStop(
            id: "1_stop_ids_empty",
            code: "502",
            name: "Stewart St & 8th Ave",
            routeIDs: ["RouteC", "RouteD"],
            routes: []
        )
        let stopWithoutRoutesOrIDs = try makeStop(
            id: "1_stop_empty",
            code: "503",
            name: "Olive Way & 8th Ave",
            routeIDs: [],
            routes: []
        )
        let picker = StopClusterPickerViewController(stops: [
            stopWithIDsAndNilRoutes,
            stopWithIDsAndEmptyRoutes,
            stopWithoutRoutesOrIDs
        ])
        picker.loadViewIfNeeded()

        let cell1 = picker.tableView(picker.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
        let config1 = try #require(cell1.contentConfiguration as? UIListContentConfiguration)
        #expect(config1.image != nil)
        let secondary1 = try #require(config1.secondaryText)
        #expect(secondary1.contains("RouteA, RouteB"))

        let cell2 = picker.tableView(picker.tableView, cellForRowAt: IndexPath(row: 1, section: 0))
        let config2 = try #require(cell2.contentConfiguration as? UIListContentConfiguration)
        #expect(config2.image != nil)
        let secondary2 = try #require(config2.secondaryText)
        #expect(secondary2.contains("RouteC, RouteD"))

        let cell3 = picker.tableView(picker.tableView, cellForRowAt: IndexPath(row: 2, section: 0))
        let config3 = try #require(cell3.contentConfiguration as? UIListContentConfiguration)
        #expect(config3.image == nil)
    }

    @Test func `Cell subtitle formatting handles empty code and missing direction correctly`() throws {
        let stopEmptyCodeAndDir = try makeStop(
            id: "1_empty_both",
            code: "",
            name: "Hidden Terminal",
            direction: nil,
            routeIDs: ["Express"]
        )
        let stopDirOnly = try makeStop(
            id: "1_dir_only",
            code: "",
            name: "Boren Ave & Pine St",
            direction: "S",
            routeIDs: ["Express"]
        )
        let picker = StopClusterPickerViewController(stops: [stopEmptyCodeAndDir, stopDirOnly])
        picker.loadViewIfNeeded()

        let cell1 = picker.tableView(picker.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
        let config1 = try #require(cell1.contentConfiguration as? UIListContentConfiguration)
        #expect(config1.secondaryText == nil)

        let cell2 = picker.tableView(picker.tableView, cellForRowAt: IndexPath(row: 1, section: 0))
        let config2 = try #require(cell2.contentConfiguration as? UIListContentConfiguration)
        let expectedSouth = try #require(Formatters.adjectiveFormOfCardinalDirection(.s))
        #expect(config2.secondaryText == expectedSouth)
    }

    // MARK: - Dismissal Callback

    @Test func `Presentation controller did dismiss invokes onCancel callback`() throws {
        let stop = try makeStop(id: "1_stop", code: "601", name: "Denny Way & 6th Ave")
        let picker = StopClusterPickerViewController(stops: [stop])
        picker.loadViewIfNeeded()

        var didCancel = false
        picker.onCancel = {
            didCancel = true
        }

        let dummyNavController = UINavigationController(rootViewController: picker)
        let presentationController = UIPresentationController(
            presentedViewController: dummyNavController,
            presenting: nil
        )
        picker.presentationControllerDidDismiss(presentationController)

        #expect(didCancel == true)
    }

    @Test func `Cluster routeIdentifiers, primaryRouteBadge, and routeSearchRequest use displayName when shortName is blank`() throws {
        let references = try Fixtures.dictionaryToModel(type: References.self, dictionary: [
            "agencies": [[
                "id": "95",
                "name": "Washington State Ferries",
                "url": "https://example.com",
                "timezone": "America/Los_Angeles",
                "lang": "en",
                "phone": "555-0195",
                "privateService": false
            ]],
            "routes": [
                [
                    "id": "95_73",
                    "agencyId": "95",
                    "shortName": "",
                    "longName": "Seattle - Bainbridge",
                    "type": 4
                ],
                [
                    "id": "95_74",
                    "agencyId": "95",
                    "shortName": "",
                    "longName": "Edmonds - Kingston",
                    "type": 4
                ]
            ]
        ])
        let ferryStop = try makeStop(
            id: "95_pier",
            code: "52",
            name: "Ferry Terminal",
            routeIDs: ["95_73", "95_74"]
        )
        ferryStop.loadReferences(references, regionIdentifier: nil)

        #expect(StopClusterPickerViewController.routeIdentifiers(for: ferryStop) == ["Edmonds - Kingston", "Seattle - Bainbridge"])
        #expect(StopClusterPickerViewController.primaryRouteBadge(for: ferryStop)?.text == "Edmonds - Kingston")

        let bainbridgeRoute = try #require(references.routeWithID("95_73"))
        #expect(MapViewController.routeSearchRequest(for: bainbridgeRoute).query == "Seattle - Bainbridge")
    }
}

@MainActor
@Suite(.serialized)
final class StopClusterPresentationTests: OBATestCase {

    private var application: Application!

    override init() async throws {
        try await super.init()
        let queue = OperationQueue()
        let dataLoader = MockDataLoader(testName: name)
        Fixtures.stubOnDemandViewportProbe(dataLoader: dataLoader)
        dataLoader.mock(data: Fixtures.loadData(file: "pugetsound-weather.json")) { request in
            request.url?.path.contains("/weather.json") ?? false
        }
        application = buildApplication(queue: queue, dataLoader: dataLoader)
    }

    private func makeCoLocatedStop(index: Int) throws -> Stop {
        let dict: [String: Any] = [
            "id": "1_coloc_\(index)",
            "code": "\(1000 + index)",
            "name": "Co-located Stop \(index)",
            "lat": 47.6062,
            "lon": -122.3321,
            "direction": index.isMultiple(of: 2) ? "N" : "S",
            "locationType": 0,
            "routeIds": ["1_100"]
        ]
        return try Fixtures.dictionaryToModel(type: Stop.self, dictionary: dict)
    }

    private func hostInWindow(_ controller: UIViewController, size: CGSize = CGSize(width: 402, height: 874)) throws -> UIWindow {
        let window = UIWindow(windowScene: try testWindowScene())
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = controller
        window.isHidden = false
        controller.loadViewIfNeeded()
        return window
    }

    /// Polls until `condition` holds. Generous by default: a loaded CI runner can
    /// take several seconds to finish one animated sheet transition.
    private func waitUntil(timeout: Duration = .seconds(15), _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(condition(), "Timed out waiting for the condition")
    }

    @Test func `Cluster of 5 or fewer stops presents action sheet and not StopClusterPickerViewController`() throws {
        let stops = try (0 ..< 5).map { try makeCoLocatedStop(index: $0) }
        let cluster = MKClusterAnnotation(memberAnnotations: stops)
        let annotationView = StopClusterAnnotationView(annotation: cluster, reuseIdentifier: nil)

        let controller = MapViewController(application: application)
        let window = try hostInWindow(controller)
        defer {
            controller.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
        }

        controller.selectStopCluster(cluster, view: annotationView, in: application.mapRegionManager.mapView)

        let presented = try #require(controller.presentedViewController)
        #expect(presented is UIAlertController)
        #expect(!(presented is StopClusterPickerViewController))
        if let nav = presented as? UINavigationController {
            #expect(!nav.viewControllers.contains { $0 is StopClusterPickerViewController })
        }
    }

    @Test func `Cluster with 25 stops presents StopClusterPickerViewController with all 25 rows reachable`() throws {
        let stops = try (0 ..< 25).map { try makeCoLocatedStop(index: $0) }
        let cluster = MKClusterAnnotation(memberAnnotations: stops)
        let annotationView = StopClusterAnnotationView(annotation: cluster, reuseIdentifier: nil)

        let controller = MapViewController(application: application)
        let window = try hostInWindow(controller)
        defer {
            controller.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
        }

        controller.selectStopCluster(cluster, view: annotationView, in: application.mapRegionManager.mapView)

        let nav = try #require(controller.presentedViewController as? UINavigationController)
        let picker = try #require(nav.topViewController as? StopClusterPickerViewController)
        picker.loadViewIfNeeded()

        #expect(picker.navigationItem.accessibilityLabel == "Select stop — 25 stops nearby")
        #expect(nav.modalPresentationStyle == StopClusterPickerViewController.modalPresentationStyle(for: UIDevice.current.userInterfaceIdiom))
        #expect(picker.tableView.numberOfRows(inSection: 0) == 25)
        for row in 0 ..< 25 {
            let cell = picker.tableView(picker.tableView, cellForRowAt: IndexPath(row: row, section: 0))
            #expect(cell.accessibilityLabel?.contains("1_100") == true)
        }
    }

    @Test func `Cluster with 25 stops presents cleanly on iPhone SE size and selects pageSheet or formSheet by idiom`() throws {
        // Verify both compact (iPhone) and regular (iPad) presentation styles.
        // Note: on an iPhone simulator `UIDevice.current.userInterfaceIdiom` is `.phone`,
        // so the `.pad -> .formSheet` branch is covered via the idiom helper while the
        // live controller presentation verifies `.pageSheet` on the iPhone SE frame (375x667).
        #expect(StopClusterPickerViewController.modalPresentationStyle(for: .phone) == .pageSheet)
        #expect(StopClusterPickerViewController.modalPresentationStyle(for: .pad) == .formSheet)
        #expect(StopClusterPickerViewController.modalPresentationStyle(for: .tv) == .pageSheet)
        #expect(StopClusterPickerViewController.modalPresentationStyle(for: .carPlay) == .pageSheet)
        #expect(StopClusterPickerViewController.modalPresentationStyle(for: .mac) == .pageSheet)

        let stops = try (0 ..< 25).map { try makeCoLocatedStop(index: $0) }
        let cluster = MKClusterAnnotation(memberAnnotations: stops)
        let annotationView = StopClusterAnnotationView(annotation: cluster, reuseIdentifier: nil)

        let controller = MapViewController(application: application)
        let window = try hostInWindow(controller, size: CGSize(width: 375, height: 667))
        defer {
            controller.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
        }

        controller.selectStopCluster(cluster, view: annotationView, in: application.mapRegionManager.mapView)

        let nav = try #require(controller.presentedViewController as? UINavigationController)
        #expect(nav.modalPresentationStyle == .pageSheet)
        let picker = try #require(nav.topViewController as? StopClusterPickerViewController)
        picker.loadViewIfNeeded()
        picker.view.layoutIfNeeded()
        #expect(picker.tableView.numberOfRows(inSection: 0) == 25)
    }

    @Test func `Selecting a filtered row with active search dismisses the picker before calling onStopSelected`() async throws {
        let stops = try (0 ..< 8).map { try makeCoLocatedStop(index: $0) }
        let cluster = MKClusterAnnotation(memberAnnotations: stops)
        let annotationView = StopClusterAnnotationView(annotation: cluster, reuseIdentifier: nil)

        let controller = MapViewController(application: application)
        let window = try hostInWindow(controller)
        defer {
            controller.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
        }

        controller.selectStopCluster(cluster, view: annotationView, in: application.mapRegionManager.mapView)

        let nav = try #require(controller.presentedViewController as? UINavigationController)
        let picker = try #require(nav.topViewController as? StopClusterPickerViewController)
        picker.loadViewIfNeeded()
        picker.view.layoutIfNeeded()
        // Dismissing while the sheet is still animating in is what a slow runner hits.
        try await waitUntil { !nav.isBeingPresented && nav.transitionCoordinator == nil }

        var selectedStop: Stop?
        var presenterAtCallback: UIViewController?
        picker.onStopSelected = { stop in
            selectedStop = stop
            presenterAtCallback = controller.presentedViewController
        }

        let searchController = try #require(picker.navigationItem.searchController)
        searchController.isActive = true
        try await waitUntil { !searchController.isBeingPresented && searchController.transitionCoordinator == nil }
        searchController.searchBar.text = "Co-located Stop 7"
        picker.updateSearchResults(for: searchController)
        #expect(picker.tableView.numberOfRows(inSection: 0) == 1)

        picker.tableView(picker.tableView, didSelectRowAt: IndexPath(row: 0, section: 0))

        try await waitUntil { selectedStop != nil && controller.presentedViewController == nil }

        #expect(selectedStop?.id == "1_coloc_7")
        #expect(presenterAtCallback == nil)
        #expect(controller.presentedViewController == nil)
    }
}

/// Stop clustering is opt-in (#1600); `MapRegionManager` answers from the Settings flag.
private final class ClusteringDelegateStub: NSObject, StopAnnotationDelegate {
    let clustersStops: Bool
    let shouldHideExtraStopAnnotationData = true
    let iconFactory = StopIconFactory(iconSize: 48.0, themeColors: ThemeColors.shared)

    init(clustersStops: Bool) {
        self.clustersStops = clustersStops
    }

    func isStopBookmarked(_ stop: Stop) -> Bool { false }
}

/// Stands in for `MapRegionManager.mapView(_:viewFor:)` for stops and their clusters.
@MainActor
private final class StopClusterMapDelegate: NSObject, MKMapViewDelegate {
    private let stopDelegate = ClusteringDelegateStub(clustersStops: true)

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        switch annotation {
        case is MKClusterAnnotation:
            return mapView.dequeueReusableAnnotationView(withIdentifier: MKMapView.reuseIdentifier(for: StopClusterAnnotationView.self), for: annotation)
        case is Stop:
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: MKMapView.reuseIdentifier(for: StopAnnotationView.self), for: annotation)
            if let stopView = view as? StopAnnotationView {
                stopView.delegate = stopDelegate
                stopView.applyPresentation()
            }
            return view
        default:
            return nil
        }
    }
}

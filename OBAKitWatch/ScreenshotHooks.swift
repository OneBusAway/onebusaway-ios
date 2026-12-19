//
//  ScreenshotHooks.swift
//  OBAKitWatch
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

#if DEBUG
import CoreLocation
import MapKit
import SwiftUI
import OBAKitCore

/// DEBUG-only launch hooks that put the watch app into the state an App Store
/// screenshot needs. `scripts/app_store_screenshots --watch` sets them through
/// the launch environment; `docs/app-store/README.md` lists them.
///
/// - `TEST_SCREENSHOT_TAB`: `nearby` opens on the Nearby tab, `search` on the
///   Search tab.
/// - `TEST_SCREENSHOT_BOOKMARKS`: replaces the bookmarks synced from the phone
///   with trip bookmarks built from live arrivals (see `ScreenshotBookmarkSeed`).
/// - `TEST_SCREENSHOT_STOP_ID`: opens that stop's arrivals.
/// - `TEST_SCREENSHOT_ROUTE_ID`: opens that route's Nearby card once it loads,
///   on the Nearby tab.
/// - `TEST_SCREENSHOT_DIRECTION_KEY`: opens a specific `RouteDirectionKey`
///   (`"<routeID>:<direction>"`, e.g. `"40_100479:id:0"` or `"40_100479:0"`).
/// - `TEST_SCREENSHOT_STATE`: deterministic launch without live API calls:
///   `offline`, `empty` (or `empty_arrivals`), or `route` (or `route_direction`).
/// - `TEST_SCREENSHOT_OFFLINE`: `"1"` or `"true"` launches into the offline state.
/// - `TEST_SCREENSHOT_EMPTY_ARRIVALS`: `"1"` or `"true"` launches into empty arrivals.
struct ScreenshotHooks: ViewModifier {
    enum DeterministicMode: Equatable {
        case offline
        case emptyArrivals
        case routeDirection(rawKey: String?)

        static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) -> DeterministicMode? {
            if isTruthy(env["TEST_SCREENSHOT_OFFLINE"]) {
                return .offline
            }
            if isTruthy(env["TEST_SCREENSHOT_EMPTY_ARRIVALS"]) {
                return .emptyArrivals
            }
            if let state = env["TEST_SCREENSHOT_STATE"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !state.isEmpty {
                switch state {
                case "offline":
                    return .offline
                case "empty", "empty_arrivals":
                    return .emptyArrivals
                case "route", "route_direction":
                    return .routeDirection(rawKey: env["TEST_SCREENSHOT_DIRECTION_KEY"])
                default:
                    break
                }
            }
            if isTruthy(env["TEST_SCREENSHOT_DETERMINISTIC"]),
               let directionKey = env["TEST_SCREENSHOT_DIRECTION_KEY"] {
                return .routeDirection(rawKey: directionKey)
            }
            return nil
        }

        private static func isTruthy(_ value: String?) -> Bool {
            guard let normalized = value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
                return false
            }
            return normalized == "1" || normalized == "true" || normalized == "yes"
        }
    }

    @Environment(WatchAppHost.self) private var host
    @Binding var tab: WatchRootView.Tab
    @Binding var bookmarksPath: NavigationPath
    @Binding var nearbyPath: NavigationPath
    @Binding var searchPath: NavigationPath
    let nearby: NearbyRoutesModel?

    // Each is cleared once applied, so it happens once. A run cancelled by a
    // region change leaves it set for the restarted run.
    @State private var seeds = ScreenshotBookmarkSeed.fromEnvironment()
    @State private var stopID = ProcessInfo.processInfo.environment["TEST_SCREENSHOT_STOP_ID"]
    @State private var routeID = ProcessInfo.processInfo.environment["TEST_SCREENSHOT_ROUTE_ID"]
    @State private var directionKey = ProcessInfo.processInfo.environment["TEST_SCREENSHOT_DIRECTION_KEY"]
    @State private var deterministicMode = DeterministicMode.fromEnvironment()
    @State private var offlineModel: StopArrivalsModel?
    @State private var emptyArrivalsModel: StopArrivalsModel?
    @State private var routeDirectionModel: RouteDirectionModel?

    func body(content: Content) -> some View {
        Group {
            if let deterministicMode {
                NavigationStack {
                    deterministicView(for: deterministicMode)
                }
            } else {
                content
                    .onAppear {
                        let requestedTab = ProcessInfo.processInfo.environment["TEST_SCREENSHOT_TAB"]
                        if routeID != nil || directionKey != nil || requestedTab == "nearby" {
                            tab = .nearby
                        } else if requestedTab == "search" {
                            tab = .search
                        }
                        pushMatchingDirectionIfAvailable(in: nearby?.directions)
                    }
                    // The seed needs a region to fetch arrivals from, which can land
                    // after launch.
                    .task(id: host.currentRegion?.regionIdentifier) {
                        await seedBookmarks()
                        await openStop()
                    }
                    .onChange(of: nearby?.directions) { _, directions in
                        pushMatchingDirectionIfAvailable(in: directions)
                    }
            }
        }
    }

    @ViewBuilder
    private func deterministicView(for mode: DeterministicMode) -> some View {
        switch mode {
        case .offline:
            if let offlineModel {
                StopArrivalsView(model: offlineModel)
            } else {
                ProgressView()
                    .task {
                        offlineModel = makeOfflineStopArrivalsModel()
                    }
            }
        case .emptyArrivals:
            if let emptyArrivalsModel {
                StopArrivalsView(model: emptyArrivalsModel)
            } else {
                ProgressView()
                    .task {
                        emptyArrivalsModel = makeEmptyArrivalsModel()
                    }
            }
        case .routeDirection(let rawKey):
            if let routeDirectionModel {
                RouteDirectionView(model: routeDirectionModel)
            } else {
                ProgressView()
                    .task {
                        routeDirectionModel = await makeMultiStopRouteDirectionModel(rawKey: rawKey)
                    }
            }
        }
    }

    private func pushMatchingDirectionIfAvailable(in directions: [NearbyRouteDirection]?) {
        guard let directions else { return }

        if let rawKey = directionKey,
           let match = directions.first(where: { Self.matchesDirectionKey($0.key, rawKey: rawKey) }) {
            self.directionKey = nil
            self.routeID = nil
            nearbyPath.append(match.key)
            return
        }

        if let routeID,
           let match = directions.first(where: { $0.key.routeID == routeID }) {
            self.routeID = nil
            nearbyPath.append(match.key)
        }
    }

    static func matchesDirectionKey(_ candidate: RouteDirectionKey, rawKey: String) -> Bool {
        if "\(candidate.routeID):\(candidate.direction)" == rawKey {
            return true
        }
        let parts = rawKey.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return false }
        let (routeID, direction) = (parts[0], parts[1])
        guard candidate.routeID == routeID else { return false }
        return candidate.direction == direction
            || candidate.direction == "id:\(direction)"
            || candidate.direction == "headsign:\(direction)"
    }

    private func makeOfflineStopArrivalsModel() -> StopArrivalsModel {
        let stop = Stop(
            id: "1_100",
            name: "E Pine St & 15th Ave",
            direction: "W",
            location: CLLocation(latitude: 47.6152, longitude: -122.3127)
        )
        let apiService = makeDeterministicAPIService(
            dataLoader: ScreenshotURLDataLoader { _ in
                throw URLError(.notConnectedToInternet)
            }
        )
        return StopArrivalsModel(stop: stop, apiService: apiService)
    }

    private func makeEmptyArrivalsModel() -> StopArrivalsModel {
        let stop = Stop(
            id: "1_11080",
            name: "15th Ave E & E Pine St",
            direction: "S",
            location: CLLocation(latitude: 47.6152, longitude: -122.3127)
        )
        let apiService = makeDeterministicAPIService(
            dataLoader: ScreenshotURLDataLoader { request in
                let data = try ScreenshotFixturePayloads.emptyArrivalsJSON(stopID: stop.id)
                return (data, ScreenshotURLDataLoader.okResponse(for: request.url))
            }
        )
        return StopArrivalsModel(stop: stop, apiService: apiService)
    }

    private func makeMultiStopRouteDirectionModel(rawKey: String?) async -> RouteDirectionModel {
        let parsed = Self.parseDirectionKey(rawKey)
        let routeID = parsed.routeID ?? "40_100479"
        let directionToken = parsed.direction ?? "id:0"
        let shortName = routeID == "40_100479" ? "1 Line" : (routeID.split(separator: "_").last.map(String.init) ?? "10")
        let headsign = directionToken.hasPrefix("headsign:")
            ? String(directionToken.dropFirst("headsign:".count))
            : (directionToken.hasSuffix("1") ? "Lynnwood City Center" : "Angle Lake")
        let oppositeHeadsign = directionToken.hasSuffix("1") ? "Angle Lake" : "Lynnwood City Center"

        let origin = CLLocation(latitude: 47.6188, longitude: -122.3197)
        let stops = Self.screenshotRouteStops()
        let now = Date()
        let directionID = directionToken.replacingOccurrences(of: "id:", with: "")
        let apiService = makeRouteFixtureAPIService(
            stops: stops,
            routeID: routeID,
            shortName: shortName,
            directionID: directionID,
            headsign: headsign,
            now: now
        )

        let directions = (try? await NearbyRoutesLoader().directions(at: stops, origin: origin, using: apiService)) ?? []
        let primaryKey = RouteDirectionKey(routeID: routeID, direction: directionToken)
        let fallbackDirection = NearbyRouteDirection(
            key: primaryKey,
            route: ScreenshotFixturePayloads.makeRoute(id: routeID, shortName: shortName),
            headsign: headsign,
            stops: stops.enumerated().map { idx, stop in
                RouteDirectionStop(stop: stop, distance: Double(idx + 1) * 500, departures: [])
            }
        )
        let direction = directions.first { $0.key == primaryKey } ?? directions.first ?? fallbackDirection
        let oppositeKey = RouteDirectionKey(routeID: routeID, direction: directionToken.hasSuffix("1") ? "id:0" : "id:1")
        let opposite = NearbyRouteDirection(
            key: oppositeKey,
            route: direction.route,
            headsign: oppositeHeadsign,
            stops: Array(direction.stops.prefix(1))
        )

        return RouteDirectionModel(
            host: host,
            origin: origin,
            direction: direction,
            opposite: opposite,
            snapshotDate: now,
            apiService: apiService
        )
    }

    private func makeRouteFixtureAPIService(
        stops: [Stop],
        routeID: String,
        shortName: String,
        directionID: String,
        headsign: String,
        now: Date
    ) -> RESTAPIService {
        let offsetsByStop = [[3, 11, 19], [6, 14, 22], [8, 16, 24]]
        let payloadByStop = Dictionary(uniqueKeysWithValues: zip(stops, offsetsByStop).map { stop, offsets in
            let data = (try? ScreenshotFixturePayloads.arrivalsJSON(
                stop: stop,
                allStops: stops,
                routeID: routeID,
                routeShortName: shortName,
                directionID: directionID,
                headsign: headsign,
                offsetsMinutes: offsets,
                now: now
            )) ?? Data()
            return (stop.id, data)
        })

        let fallbackStopID = stops[0].id
        return makeDeterministicAPIService(
            dataLoader: ScreenshotURLDataLoader { request in
                let path = request.url?.path ?? ""
                for (stopID, payload) in payloadByStop where path.contains(stopID) {
                    return (payload, ScreenshotURLDataLoader.okResponse(for: request.url))
                }
                let fallback = try ScreenshotFixturePayloads.emptyArrivalsJSON(stopID: fallbackStopID)
                return (fallback, ScreenshotURLDataLoader.okResponse(for: request.url))
            }
        )
    }

    private static func screenshotRouteStops() -> [Stop] {
        [
            Stop(id: "40_99610", name: "Capitol Hill Station", direction: "S", location: CLLocation(latitude: 47.6196, longitude: -122.3204)),
            Stop(id: "40_1121", name: "Westlake Station", direction: "S", location: CLLocation(latitude: 47.6118, longitude: -122.3358)),
            Stop(id: "40_565", name: "Symphony Station", direction: "S", location: CLLocation(latitude: 47.6082, longitude: -122.3362))
        ]
    }

    private func makeDeterministicAPIService(dataLoader: ScreenshotURLDataLoader) -> RESTAPIService {
        let region = host.currentRegion ?? host.regionsService.regions.first ?? Region(
            name: "Screenshot Region",
            OBABaseURL: URL(string: "https://screenshot.onebusaway.invalid/api")!,
            coordinateRegion: MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: 47.6188, longitude: -122.3197),
                span: MKCoordinateSpan(latitudeDelta: 0.1, longitudeDelta: 0.1)
            ),
            contactEmail: "screenshots@onebusaway.org",
            regionIdentifier: 1
        )
        return RESTAPIService.standalone(
            region: region,
            apiKey: "screenshot-hook",
            appVersion: "1.0",
            uuid: "screenshot-hook",
            dataLoader: dataLoader,
            retryPolicy: .disabled
        )
    }

    private static func parseDirectionKey(_ rawKey: String?) -> (routeID: String?, direction: String?) {
        guard let rawKey, !rawKey.isEmpty else { return (nil, nil) }
        let parts = rawKey.split(separator: ":", maxSplits: 1).map(String.init)
        if parts.count == 2 {
            let dir = parts[1].contains(":") ? parts[1] : "id:\(parts[1])"
            return (parts[0], dir)
        }
        return (rawKey, nil)
    }

    private func seedBookmarks() async {
        guard let seeds, let apiService = host.apiService, let region = host.currentRegion else { return }

        let made = await ScreenshotBookmarkSeed.makeBookmarks(seeds, apiService: apiService, regionIdentifier: region.regionIdentifier)
        // A region change restarts the task, and the restarted one seeds
        // instead: its fetches weren't cancelled.
        guard !Task.isCancelled else { return }
        self.seeds = nil
        guard !made.isEmpty else {
            Logger.error("Screenshot bookmarks: no seed produced a bookmark; leaving the synced bookmarks alone.")
            return
        }

        // Groups in the order the seeds name them.
        var groups = [WatchBookmarkGroup]()
        var groupsByName = [String: WatchBookmarkGroup]()
        var bookmarks = [WatchBookmark]()
        for (seed, bookmark) in made {
            let group = groupsByName[seed.group] ?? {
                let group = WatchBookmarkGroup(id: UUID(), name: seed.group)
                groupsByName[seed.group] = group
                groups.append(group)
                return group
            }()
            bookmark.groupID = group.id
            bookmarks.append(WatchBookmark(bookmark: bookmark))
        }

        do {
            host.bookmarkStore.update(payload: try WatchSyncPayload(bookmarks: bookmarks, groups: groups, region: region))
        } catch {
            Logger.error("Screenshot bookmarks: couldn't build the payload: \(error)")
        }
    }

    private func openStop() async {
        guard let stopID, let apiService = host.apiService else { return }
        do {
            let stop = try await apiService.getStop(id: stopID).entry
            guard !Task.isCancelled else { return }
            self.stopID = nil
            if tab == .search {
                searchPath.append(stop)
            } else {
                bookmarksPath.append(stop)
            }
        } catch {
            // Cancelled: the restarted task opens it instead.
            guard !Task.isCancelled else { return }
            self.stopID = nil
            Logger.error("Screenshot stop: \(stopID) failed: \(error)")
        }
    }
}

// @unchecked Sendable: wraps an immutable `@Sendable` handler closure on an `NSObject` subclass required by `URLDataLoader`.
private final class ScreenshotURLDataLoader: NSObject, URLDataLoader, @unchecked Sendable {
    private let handler: @Sendable (URLRequest) async throws -> (Data, URLResponse)

    init(handler: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)) {
        self.handler = handler
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await handler(request)
    }

    nonisolated static func okResponse(for url: URL?) -> HTTPURLResponse {
        HTTPURLResponse(
            url: url ?? URL(string: "https://screenshot.onebusaway.invalid")!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
    }
}

nonisolated private enum ScreenshotFixturePayloads {
    static func makeRoute(id: String, shortName: String) -> Route {
        let object: [String: Any] = [
            "agencyId": "40",
            "id": id,
            "longName": shortName,
            "shortName": shortName,
            "type": 0
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let route = try? JSONDecoder().decode(Route.self, from: data) else {
            fatalError("Invalid screenshot fixture route JSON")
        }
        return route
    }

    static func emptyArrivalsJSON(stopID: String) throws -> Data {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let payload: [String: Any] = [
            "code": 200,
            "currentTime": nowMs,
            "text": "OK",
            "version": 2,
            "data": [
                "entry": [
                    "arrivalsAndDepartures": [],
                    "nearbyStopIds": [],
                    "situationIds": [],
                    "stopId": stopID
                ],
                "references": [
                    "agencies": [],
                    "routes": [],
                    "situations": [],
                    "stops": [],
                    "trips": []
                ]
            ]
        ]
        return try JSONSerialization.data(withJSONObject: payload)
    }

    static func arrivalsJSON(
        stop: Stop,
        allStops: [Stop],
        routeID: String,
        routeShortName: String,
        directionID: String,
        headsign: String,
        offsetsMinutes: [Int],
        now: Date
    ) throws -> Data {
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let entries = offsetsMinutes.enumerated().map { index, minutes in
            arrivalEntry(
                stopID: stop.id,
                routeID: routeID,
                routeShortName: routeShortName,
                headsign: headsign,
                index: index,
                nowMs: nowMs,
                scheduledMs: nowMs + Int64(minutes) * 60_000
            )
        }
        let trips = offsetsMinutes.indices.map { index in
            tripReference(
                stopID: stop.id,
                routeID: routeID,
                routeShortName: routeShortName,
                directionID: directionID,
                headsign: headsign,
                index: index
            )
        }
        let payload: [String: Any] = [
            "code": 200,
            "currentTime": nowMs,
            "text": "OK",
            "version": 2,
            "data": [
                "entry": [
                    "arrivalsAndDepartures": entries,
                    "nearbyStopIds": allStops.map(\.id).filter { $0 != stop.id },
                    "situationIds": [],
                    "stopId": stop.id
                ],
                "references": referencesPayload(
                    allStops: allStops,
                    routeID: routeID,
                    routeShortName: routeShortName,
                    trips: trips
                )
            ]
        ]
        return try JSONSerialization.data(withJSONObject: payload)
    }

    private static func arrivalEntry(
        stopID: String,
        routeID: String,
        routeShortName: String,
        headsign: String,
        index: Int,
        nowMs: Int64,
        scheduledMs: Int64
    ) -> [String: Any] {
        [
            "arrivalEnabled": true,
            "blockTripSequence": index + 1,
            "departureEnabled": true,
            "distanceFromStop": Double((index + 1) * 400),
            "lastUpdateTime": nowMs,
            "numberOfStopsAway": index + 1,
            "predicted": true,
            "predictedArrivalTime": scheduledMs,
            "predictedDepartureTime": scheduledMs,
            "routeId": routeID,
            "routeLongName": routeShortName,
            "routeShortName": routeShortName,
            "scheduledArrivalTime": scheduledMs,
            "scheduledDepartureTime": scheduledMs,
            "serviceDate": nowMs,
            "situationIds": [],
            "status": "default",
            "stopId": stopID,
            "stopSequence": 1,
            "totalStopsInTrip": 10,
            "tripHeadsign": headsign,
            "tripId": "screenshot_trip_\(stopID)_\(index)",
            "vehicleId": "vehicle_\(index)"
        ]
    }

    private static func tripReference(
        stopID: String,
        routeID: String,
        routeShortName: String,
        directionID: String,
        headsign: String,
        index: Int
    ) -> [String: Any] {
        [
            "blockId": "block_\(index)",
            "directionId": directionID,
            "id": "screenshot_trip_\(stopID)_\(index)",
            "routeId": routeID,
            "routeShortName": routeShortName,
            "serviceId": "service_1",
            "shapeId": "shape_1",
            "timeZone": "America/Los_Angeles",
            "tripHeadsign": headsign,
            "tripShortName": routeShortName
        ]
    }

    private static func referencesPayload(
        allStops: [Stop],
        routeID: String,
        routeShortName: String,
        trips: [[String: Any]]
    ) -> [String: Any] {
        let stopRefs: [[String: Any]] = allStops.map { item in
            [
                "code": item.code,
                "direction": "S",
                "id": item.id,
                "lat": item.location.coordinate.latitude,
                "locationType": 0,
                "lon": item.location.coordinate.longitude,
                "name": item.name,
                "routeIds": [routeID],
                "wheelchairBoarding": "UNKNOWN"
            ]
        }
        return [
            "agencies": [[
                "disclaimer": "",
                "email": "",
                "fareUrl": "",
                "id": "40",
                "lang": "EN",
                "name": "Sound Transit",
                "phone": "",
                "privateService": false,
                "timezone": "America/Los_Angeles",
                "url": "https://www.soundtransit.org"
            ]],
            "routes": [[
                "agencyId": "40",
                "color": "",
                "description": "",
                "id": routeID,
                "longName": routeShortName,
                "shortName": routeShortName,
                "textColor": "",
                "type": 0,
                "url": ""
            ]],
            "situations": [],
            "stops": stopRefs,
            "trips": trips
        ]
    }
}
#endif // DEBUG

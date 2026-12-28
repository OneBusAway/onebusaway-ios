//
//  Fixtures.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import MapKit
@testable import OBAKitCore

// swiftlint:disable force_try

class Fixtures {

    private class var testBundle: Bundle {
        Bundle(for: self)
    }

    /// Converts the specified dictionary to a model object of type `T`.
    /// - Parameters:
    ///   - type: The model type to which the dictionary will be converted.
    ///   - dictionary: The data
    /// - Returns: A model object
    class func dictionaryToModel<T>(type: T.Type, dictionary: [String: Any]) throws -> T where T: Decodable {
        let jsonData = try JSONSerialization.data(withJSONObject: dictionary, options: [])
        return try JSONDecoder().decode(type, from: jsonData)
    }

    /// Returns the path to the specified file in the test bundle.
    /// - Parameter fileName: The file name, e.g. "regions.json"
    class func path(to fileName: String) -> String {
        testBundle.path(forResource: fileName, ofType: nil)!
    }

    /// Encodes and decodes the provided `Codable` object. Useful for testing roundtripping.
    /// - Parameter type: The object type.
    /// - Parameter model: The object or objects.
    class func roundtripCodable<T>(type: T.Type, model: T) throws -> T where T: Codable {
        let encoded = try PropertyListEncoder().encode(model)
        let decoded = try PropertyListDecoder().decode(type, from: encoded)
        return decoded
    }

    /// Loads data from the specified file name, searching within the test bundle.
    /// - Parameter file: The file name to load data from. Example: `stop_data.pb`.
    class func loadData(file: String) -> Data {
        NSData(contentsOfFile: path(to: file))! as Data
    }

    /// Loads a REST fixture with `onDemandServiceIds` stamped on every stop
    /// reference — or removed, for an empty `ids` — so a stop fetched from it
    /// carries exactly that on-demand pointer set.
    class func loadData(file: String, stampingOnDemandServiceIDs ids: [String]) throws -> Data {
        var json = try JSONSerialization.jsonObject(with: loadData(file: file)) as? [String: Any] ?? [:]
        var data = json["data"] as? [String: Any] ?? [:]
        var references = data["references"] as? [String: Any] ?? [:]
        let stops = references["stops"] as? [[String: Any]] ?? []
        references["stops"] = stops.map { stop in
            var stop = stop
            if ids.isEmpty {
                stop.removeValue(forKey: "onDemandServiceIds")
            } else {
                stop["onDemandServiceIds"] = ids
            }
            return stop
        }
        data["references"] = references
        json["data"] = data
        return try JSONSerialization.data(withJSONObject: json)
    }

    class func loadRESTAPIPayload<T>(type: T.Type, fileName: String) throws -> T where T: Decodable & Sendable {
        let data = loadData(file: fileName)
        let apiResponse = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<T>.self, from: data)
        return apiResponse.list
    }

    /// Loads a REST fixture after `rewrite` has changed its `data.entry`: a real
    /// response that differs from the captured one in a field or two.
    class func loadRESTAPIPayload<T>(
        type: T.Type,
        fileName: String,
        rewritingEntry rewrite: (inout [String: Any]) -> Void
    ) throws -> T where T: Decodable & Sendable {
        var json = try JSONSerialization.jsonObject(with: loadData(file: fileName)) as? [String: Any] ?? [:]
        var data = json["data"] as? [String: Any] ?? [:]
        var entry = data["entry"] as? [String: Any] ?? [:]
        rewrite(&entry)
        data["entry"] = entry
        json["data"] = data
        let rewritten = try JSONSerialization.data(withJSONObject: json)
        return try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<T>.self, from: rewritten).list
    }

    /// Loads a stops-for-route fixture after `rewrite` has changed the stop groups
    /// of its first grouping: the one that groups the route's stops by direction.
    class func loadStopsForRoute(
        fileName: String = "stops_for_route_1_44.json",
        rewritingStopGroups rewrite: (inout [[String: Any]]) -> Void
    ) throws -> StopsForRoute {
        try loadRESTAPIPayload(type: StopsForRoute.self, fileName: fileName) { entry in
            var groupings = entry["stopGroupings"] as? [[String: Any]] ?? []
            guard !groupings.isEmpty else { return }
            var groups = groupings[0]["stopGroups"] as? [[String: Any]] ?? []
            rewrite(&groups)
            groupings[0]["stopGroups"] = groups
            entry["stopGroupings"] = groupings
        }
    }

    /// Builds an `ArrivalDeparture` from timestamps, defaulting the ~15 keys of
    /// decoder boilerplate that no test cares about. Pass the predicted times as
    /// `nil` to model a schedule-only trip.
    ///
    /// - Note: `dictionaryToModel` uses a plain `JSONDecoder`, so these are
    ///   `.deferredToDate` values — **seconds since Date's 2001 reference
    ///   date**, not since the epoch, and not the `.millisecondsSince1970` that
    ///   `JSONDecoder.RESTDecoder()` applies to real API payloads. The default
    ///   below therefore lands in the 2050s, which is why fixtures built with it
    ///   read as upcoming departures. Tests that care whether a departure is
    ///   past or future should derive their values from
    ///   `Date.timeIntervalSinceReferenceDate` rather than hard-coding one.
    ///
    /// `stopSequence` selects `arrivalDepartureStatus`: 0 is `.departing`,
    /// anything else `.arriving`.
    class func arrivalDeparture(
        predicted: Bool = true,
        scheduledArrival: Int = 1_700_000_000,
        predictedArrival: Int? = nil,
        scheduledDeparture: Int = 1_700_000_000,
        predictedDeparture: Int? = nil,
        stopSequence: Int = 5,
        stopID: String = "stop_1",
        routeID: String = "route_1",
        tripID: String = "trip_1",
        vehicleID: String = "vehicle_1",
        serviceDate: Int? = nil,
        departureEnabled: Bool = true
    ) throws -> ArrivalDeparture {
        var dictionary: [String: Any] = [
            "arrivalEnabled": true,
            "blockTripSequence": 1,
            "departureEnabled": departureEnabled,
            "distanceFromStop": 100.0,
            "lastUpdateTime": scheduledArrival,
            "numberOfStopsAway": 1,
            "predicted": predicted,
            "routeId": routeID,
            "scheduledArrivalTime": scheduledArrival,
            "scheduledDepartureTime": scheduledDeparture,
            "serviceDate": serviceDate ?? scheduledArrival,
            "situationIds": [],
            "status": "SCHEDULED",
            "stopId": stopID,
            "stopSequence": stopSequence,
            "tripId": tripID,
            "vehicleId": vehicleID
        ]
        if let predictedArrival { dictionary["predictedArrivalTime"] = predictedArrival }
        if let predictedDeparture { dictionary["predictedDepartureTime"] = predictedDeparture }

        return try dictionaryToModel(type: ArrivalDeparture.self, dictionary: dictionary)
    }

    /// A trip carried by an arrival from `arrivalDeparture(...)`, with the same caveat:
    /// no references are loaded, so `trip` is nil on it and only `tripID` is safe to read.
    class func tripConvertible(stopID: String = "stop_1", tripID: String = "trip_1") throws -> TripConvertible {
        TripConvertible(arrivalDeparture: try arrivalDeparture(stopID: stopID, tripID: tripID))
    }

    class func loadAlarm(id: String = "1234567890", region: String = "1") throws -> Alarm {
        return try dictionaryToModel(type: Alarm.self, dictionary: ["url": String(format: "https://alerts.example.com/regions/%@/alarms/%@", region, id)])
    }

    class func loadSomeStops() throws -> [Stop] {
        try loadRESTAPIPayload(type: [Stop].self, fileName: "stops_for_location_seattle.json")
    }

    class func loadSomeRegions() throws -> [Region] {
        try loadRESTAPIPayload(type: [Region].self, fileName: "regions-v3.json")
    }

    class var customMinneapolisRegion: Region {
        let coordinateRegion = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 44.9778, longitude: -93.2650), latitudinalMeters: 1000.0, longitudinalMeters: 1000.0)

        return Region(name: "Custom Region", OBABaseURL: URL(string: "http://www.example.com")!, coordinateRegion: coordinateRegion, contactEmail: "contact@example.com")
    }

    class var customRegionWithSidecarAndUmami: Region {
        let coordinateRegion = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 44.9778, longitude: -93.2650), latitudinalMeters: 1000.0, longitudinalMeters: 1000.0)

        return Region(
            name: "Custom Region",
            OBABaseURL: URL(string: "http://www.example.com")!,
            coordinateRegion: coordinateRegion,
            contactEmail: "contact@example.com",
            sidecarBaseURL: URL(string: "https://obaco.example.com")!,
            umamiAnalytics: UmamiAnalyticsConfig(url: URL(string: "https://analytics.example.com")!, id: "site-uuid-123"))
    }

    class var pugetSoundRegion: Region {
        let regions = try! loadSomeRegions()
        return regions[1]
    }

    class var tampaRegion: Region {
        let regions = try! loadSomeRegions()
        return regions[0]
    }

    /// Stubs the alerts feeds from `puget_sound_alerts.pb`, shaped the way the
    /// servers shape them: each agency's REST feed holds only that agency's
    /// alerts (plus any region-wide ones), and the Obaco regional feed holds
    /// the whole file.
    ///
    /// Answering every agency with the whole file would make the client drop
    /// the other agencies' alerts as `unknownAgency` and log an error for each
    /// one — tens of thousands of lines per test run.
    class func stubAllAgencyAlerts(dataLoader: MockDataLoader) {
        let regionalData = loadData(file: "puget_sound_alerts.pb")
        let regionalFeed = try! TransitRealtime_FeedMessage(serializedBytes: regionalData)

        // The same selector AgencyAlert matches on: the first informed entity
        // that names an agency. An empty ID is a region-wide alert.
        func agencyID(_ entity: TransitRealtime_FeedEntity) -> String {
            entity.alert.informedEntity.first(where: \.hasAgencyID)?.agencyID ?? ""
        }
        let regionWide = regionalFeed.entity.filter { agencyID($0).isEmpty }
        let byAgency = Dictionary(grouping: regionalFeed.entity.filter { !agencyID($0).isEmpty }, by: agencyID)

        func feedData(_ entities: [TransitRealtime_FeedEntity]) -> Data {
            var feed = regionalFeed
            feed.entity = entities + regionWide
            return try! feed.serializedData()
        }

        for (id, entities) in byAgency {
            let suffix = "/api/gtfs_realtime/alerts-for-agency/\(id).pb"
            dataLoader.mock(data: feedData(entities)) { request in
                request.url?.path.hasSuffix(suffix) ?? false
            }
        }

        // Agencies with no alerts of their own. Registered after the
        // per-agency mocks, since the first matching mock wins.
        dataLoader.mock(data: feedData([])) { request in
            request.url?.path.contains("/api/gtfs_realtime/alerts-for-agency/") ?? false
        }

        dataLoader.mock(data: regionalData) { request in
            request.url?.absoluteString.contains("alerts.pb") ?? false
        }
    }

    /// Answers every `stop/{id}` request with `data`. An arrivals body of `null`
    /// makes `getArrivalsAndDeparturesForStop` look the stop up (OneBusAway/maglev#2102).
    class func stubStop(dataLoader: MockDataLoader, data: Data, statusCode: Int = 200) {
        dataLoader.mock(data: data, statusCode: statusCode) { request in
            request.url?.path.contains("/api/where/stop/") ?? false
        }
    }

    /// Answers `stop/{id}` with `null`, the way these servers report a stop they
    /// don't have, so a `null` arrivals body keeps the missing-stop outcome.
    class func stubMissingStop(dataLoader: MockDataLoader) {
        stubStop(dataLoader: dataLoader, data: Data("null".utf8))
    }

    /// Answers every `trips-for-route` request with route 1_102574's trips, so any
    /// other route's page shows no vehicles. Needed by any test that puts a route
    /// page on screen with a live `Application`: the page polls for its vehicles
    /// once on screen, in a task of its own, so without this a `MockDataLoader`
    /// fatalError can land after the test that opened the page has finished.
    class func stubTripsForRoute(dataLoader: MockDataLoader) {
        dataLoader.mock(data: loadData(file: "trips_for_route_1_102574.json")) { request in
            request.url?.path.contains("/api/where/trips-for-route/") ?? false
        }
    }

    /// Answers the on-demand zones layer's `services-for-location` probe with
    /// one Alexandria zone. Needed by any suite that pushes a viewport through
    /// an `Application` whose `MapLayerRegistrar` has registered that layer:
    /// the layer is on by default and probes on every viewport inside its zoom
    /// window, and an unstubbed probe is a `MockDataLoader` fatalError.
    ///
    /// Also answers the full-geometry fetch for that zone's service. The
    /// fixture's service matches any probe point, so once a viewport settles in
    /// front of a `MapViewController`, `OnDemandProbeController` follows its
    /// point probe with `service/5088_77652.json?geometryDetail=full`. That
    /// fetch runs in an unstructured task inside `OnDemandGeometryCache`, so it
    /// can land after the test body has returned and outlive the controller
    /// that asked for it; a stub is the only thing that keeps it from trapping
    /// whenever it arrives.
    class func stubOnDemandViewportProbe(dataLoader: MockDataLoader) {
        dataLoader.mock(data: loadData(file: "ondemand_services_for_location_viewport.json")) { request in
            request.url?.path.contains("/api/ondemand/services-for-location") ?? false
        }
        dataLoader.mock(data: loadData(file: "ondemand_service_alexandria.json")) { request in
            request.url?.path.contains("/api/ondemand/service/5088_77652.json") ?? false
        }
    }

    class func createRoute(id: String) throws -> Route {
        let dictionary: [String: Any] = [
            "agencyId": "test_agency",
            "id": id,
            "shortName": "1",
            "type": 3,
            "agency": [
                "id": "test_agency",
                "name": "Test Agency",
                "lang": "en",
                "phone": "555-0000",
                "privateService": false,
                "timezone": "America/Los_Angeles",
                "url": "https://example.com"
            ]
        ]
        return try dictionaryToModel(type: Route.self, dictionary: dictionary)
    }

    /// Creates a decoded custom `Region` with empty `bounds` (`serviceRect == .null`) for testing.
    class func makeEmptyBoundsRegion(
        id: Int = 999,
        baseURL: String = "https://example.com/api/"
    ) throws -> Region {
        try dictionaryToModel(type: Region.self, dictionary: [
            "regionName": "Empty Bounds",
            "id": id,
            "custom": true,
            "obaBaseUrl": baseURL,
            "siriBaseUrl": "",
            "bounds": [] as [[String: Double]],
            "language": "en_US",
            "contactEmail": "test@example.com",
            "supportsObaDiscoveryApis": true,
            "supportsObaRealtimeApis": true,
            "supportsSiriRealtimeApis": false,
            "supportsEmbeddedSocial": false,
            "supportsOtpBikeshare": false,
            "active": true,
            "experimental": false,
            "obaVersionInfo": "2.4.0|2|4|0"
        ])
    }
}

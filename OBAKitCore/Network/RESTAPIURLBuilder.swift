//
//  RESTAPIURLBuilder.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import CoreLocation
import MapKit

// MARK: - URL Builder

/// Creates `URL`s for the `RESTAPIService`.
///
/// This struct is designed to handle the oddities of different OBA regions' URL schemes without over- or under-escaping paths.
struct RESTAPIURLBuilder: Sendable {
    let baseURL: URL
    let defaultQueryItems: [URLQueryItem]
    let surveyBaseURL: URL?

    init(baseURL: URL, defaultQueryItems: [URLQueryItem], surveyBaseURL: URL? = nil) {
        self.baseURL = baseURL
        self.defaultQueryItems = defaultQueryItems
        self.surveyBaseURL = surveyBaseURL
    }

    func generateURL(path: String, params: [String: Any]? = nil) -> URL {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: true) ?? URLComponents()
        let basePath = components.percentEncodedPath
        let combinedPath = combinePaths(base: basePath, path: path)

        let sanitizedPath = sanitizePercentEncoding(combinedPath)
        var allowed = CharacterSet.urlPathAllowed
        allowed.insert("%")
        components.percentEncodedPath = sanitizedPath.addingPercentEncoding(withAllowedCharacters: allowed) ?? sanitizedPath

        var queryItems: [URLQueryItem] = []
        if let params = params, !params.isEmpty {
            queryItems.append(contentsOf: NetworkHelpers.dictionary(toQueryItems: params).sorted { $0.name < $1.name })
        }
        queryItems.append(contentsOf: defaultQueryItems)

        components.queryItems = queryItems.isEmpty ? nil : queryItems
        return components.url ?? baseURL.appendingPathComponent(path)
    }

    /// Re-encodes any `%` character that is not followed by two valid ASCII hexadecimal digits as `%25`.
    /// This prevents `URLComponents.percentEncodedPath` from trapping on invalid percent encoding.
    ///
    /// Scans `unicodeScalars` rather than `Character`s: a `%` followed by a combining
    /// mark (U+0301) is a single `Character`, so a `Character`-based scan would miss
    /// the bare `%` and the URL would trap.
    private func sanitizePercentEncoding(_ path: String) -> String {
        var result = ""
        result.reserveCapacity(path.utf8.count)
        var index = path.unicodeScalars.startIndex
        while index < path.unicodeScalars.endIndex {
            if path.unicodeScalars[index] == "%" {
                let nextIndex = path.unicodeScalars.index(after: index)
                if nextIndex < path.unicodeScalars.endIndex {
                    let secondIndex = path.unicodeScalars.index(after: nextIndex)
                    if secondIndex < path.unicodeScalars.endIndex {
                        let c1 = path.unicodeScalars[nextIndex]
                        let c2 = path.unicodeScalars[secondIndex]
                        if c1.properties.isHexDigit && c1.isASCII && c2.properties.isHexDigit && c2.isASCII {
                            result.append("%")
                            result.unicodeScalars.append(c1)
                            result.unicodeScalars.append(c2)
                            index = path.unicodeScalars.index(after: secondIndex)
                            continue
                        }
                    }
                }
                result.append("%25")
                index = nextIndex
            } else {
                result.unicodeScalars.append(path.unicodeScalars[index])
                index = path.unicodeScalars.index(after: index)
            }
        }
        return result
    }

    private func combinePaths(base: String, path: String) -> String {
        let trimmedBase = base.hasSuffix("/") ? String(base.dropLast()) : base
        let leadingPath = path.hasPrefix("/") ? path : "/" + path
        if trimmedBase.isEmpty || trimmedBase == "/" {
            return leadingPath
        }
        return trimmedBase + leadingPath
    }
}

// MARK: - REST API URL Builders

extension RESTAPIURLBuilder {
    /// Creates a full URL for the `getVehicle` API call, including query params.
    ///
    /// API Endpoint: `/api/where/vehicle/{id}.json`
    ///
    /// - Parameter vehicleID: Vehicle ID string
    /// - Returns: An URL suitable for making a request to retrieve information.
    func getVehicleURL(_ vehicleID: String) -> URL {
        return generateURL(path: String(
            format: "/api/where/vehicle/%@.json",
            NetworkHelpers.escapePathVariable(vehicleID)
        ))
    }

    /// Creates a full URL for the `getVehicleTrip` API call, including query params.
    ///
    /// - API Endpoint: `/api/where/trip-for-vehicle/{id}.json`
    ///
    /// - Parameters:
    ///   - vehicleID: The ID of the vehicle
    /// - Returns: An URL suitable for making a request to retrieve information.
    func getVehicleTrip(vehicleID: String) -> URL {
        let apiPath = String(format: "/api/where/trip-for-vehicle/%@.json", NetworkHelpers.escapePathVariable(vehicleID))
        return generateURL(path: apiPath)
    }

    /// Creates a full URL for the `getCurrentTime` API call, including query params.
    ///
    /// - API Endpoint: `/api/where/current-time.json`
    ///
    /// - Returns: An URL suitable for making a request to retrieve information.
    func getCurrentTime() -> URL {
        generateURL(path: "/api/where/current-time.json")
    }

    // MARK: - Stops

    private var getStopsAPIPath: String { "/api/where/stops-for-location.json" }

    /// Creates a full URL for the `getStops` API call, including query params.
    ///
    /// - API Endpoint: `/api/where/stops-for-location.json`
    ///
    /// - Parameters:
    ///   - coordinate: The coordinate around which to search for stops.
    /// - Returns: An URL suitable for making a request to retrieve information.
    func getStops(coordinate: CLLocationCoordinate2D) -> URL {
        generateURL(path: getStopsAPIPath, params: [
            "lat": coordinate.latitude,
            "lon": coordinate.longitude
        ])
    }

    /// Creates a full URL for the `getStops` API call, including query params.
    ///
    /// Uses `latSpan`/`lonSpan` rather than `radius`, so a stop-code `query` can
    /// cover an entire agency region. The circular overload caps radius at 15 km,
    /// which drops same-code stops at distant agencies (#1432).
    ///
    /// - API Endpoint: `/api/where/stops-for-location.json`
    ///
    /// - Parameters:
    ///   - region: The coordinate region for which the API call will be generated.
    ///   - query: A stop code / stop number query, or `nil` for every stop.
    /// - Returns: An URL suitable for making a request to retrieve information.
    func getStops(region: MKCoordinateRegion, query: String? = nil) -> URL {
        var params: [String: Any] = [
            "lat": region.center.latitude,
            "lon": region.center.longitude,
            "latSpan": region.span.latitudeDelta,
            "lonSpan": region.span.longitudeDelta
        ]
        if let query {
            params["query"] = query
        }
        return generateURL(path: getStopsAPIPath, params: params)
    }

    /// Creates a full URL for the `getStops` API call, including query params.
    ///
    /// - API Endpoint: `/api/where/stops-for-location.json`
    ///
    /// - Parameters:
    ///   - circularRegion: A circular region  for which the API call will be generated.
    ///   - query: A search query.
    /// - Returns: An URL suitable for making a request to retrieve information.
    func getStops(circularRegion: CLCircularRegion, query: String) -> URL {
        generateURL(path: getStopsAPIPath, params: [
            "lat": circularRegion.center.latitude,
            "lon": circularRegion.center.longitude,
            "query": query,
            // make sure radius is greater than zero and less than 15,000
            "radius": Int(max(min(15000.0, circularRegion.radius), 1.0))
        ])
    }

    /// Creates a full URL for the `getStop` API call, including query params.
    ///
    /// - API Endpoint: `/api/where/stop/{id}.json`
    ///
    /// - Parameters:
    ///   - id: The full, agency-prefixed ID of the stop.
    /// - Returns: An URL suitable for making a request to retrieve information.
    func getStop(stopID: StopID) -> URL {
        generateURL(path: String(
            format: "/api/where/stop/%@.json",
            NetworkHelpers.escapePathVariable(stopID)
        ))
    }

    /// Creates a full URL for the `getArrivalsAndDeparturesForStop` API call, including query params.
    /// Applies the requested time window to both scheduled and frequency-based trips.
    ///
    /// - API Endpoint: `/api/where/arrivals-and-departures-for-stop/{id}.json`
    ///
    /// - Parameters:
    ///   - id: The stop ID
    ///   - minutesBefore: How many minutes before now should Arrivals and Departures be returned for
    ///   - minutesAfter: How many minutes after now should Arrivals and Departures be returned for
    /// - Returns: An URL suitable for making a request to retrieve information.
    func getArrivalsAndDeparturesForStop(id: StopID, minutesBefore: UInt, minutesAfter: UInt) -> URL {
        generateURL(
            path: String(format: "/api/where/arrivals-and-departures-for-stop/%@.json",
                         NetworkHelpers.escapePathVariable(id)),
            params: [
                "minutesBefore": minutesBefore,
                "minutesAfter": minutesAfter,
                "frequencyMinutesBefore": minutesBefore,
                "frequencyMinutesAfter": minutesAfter
        ])
    }

    /// Creates a full URL for the `getTripArrivalDepartureAtStop` API call, including query params.
    ///
    /// - API Endpoint: `/api/where/arrival-and-departure-for-stop/{id}.json`
    ///
    /// - Parameters:
    ///   - stopID: The ID of the stop.
    ///   - tripID: The trip id of the arriving transit vehicle.
    ///   - serviceDate: The service date of the arriving transit vehicle.
    ///   - vehicleID: The vehicle id of the arriving transit vehicle (optional).
    ///   - stopSequence: the stop sequence index of the stop in the transit vehicle’s trip.
    /// - Returns: An URL suitable for making a request to retrieve information.
    func getTripArrivalDepartureAtStop(stopID: StopID, tripID: String, serviceDate: Date, vehicleID: String?, stopSequence: Int) -> URL {
        var args: [String: Any] = [
            "serviceDate": Int64(serviceDate.timeIntervalSince1970 * 1000),
            "tripId": tripID
        ]

        if let vehicleID = vehicleID {
            args["vehicleId"] = vehicleID
        }

        if stopSequence > 0 {
            args["stopSequence"] = stopSequence
        }

        return generateURL(path: String(format: "/api/where/arrival-and-departure-for-stop/%@.json", NetworkHelpers.escapePathVariable(stopID)), params: args)
    }

    /// Creates a full URL for the `getTrip` API call, including query params.
    ///
    /// - API Endpoint: `/api/where/trip-details/{id}.json`
    ///
    /// - Parameters:
    ///   - tripID: The ID of the trip.
    ///   - vehicleID: Optional ID for the specific transit vehicle on this trip.
    ///   - serviceDate: The service date for this trip.
    /// - Returns: An URL suitable for making a request to retrieve information.
    func getTrip(tripID: String, vehicleID: String?, serviceDate: Date?) -> URL {
        var args: [String: Any] = [:]
        if let serviceDate = serviceDate {
            args["serviceDate"] = Int64(serviceDate.timeIntervalSince1970 * 1000)
        }

        if let vehicleID = vehicleID {
            args["vehicleId"] = vehicleID
        }

        return generateURL(
            path: String(format: "/api/where/trip-details/%@.json", NetworkHelpers.escapePathVariable(tripID)),
            params: args
        )
    }

    /// Creates a full URL for the `getTripsForRoute` API call, including query params.
    ///
    /// - API Endpoint: `/api/where/trips-for-route/{id}.json`
    ///
    /// Asks for each trip's status and leaves its schedule out: the statuses are
    /// what place the vehicles, and the schedules would multiply the payload.
    ///
    /// - Parameters:
    ///   - routeID: The route ID.
    /// - Returns: An URL suitable for making a request to retrieve information.
    func getTripsForRoute(routeID: RouteID) -> URL {
        generateURL(
            path: String(format: "/api/where/trips-for-route/%@.json", NetworkHelpers.escapePathVariable(routeID)),
            params: ["includeStatus": "true", "includeSchedule": "false"]
        )
    }

    /// Creates a full URL for the `getStopsForRoute` API call, including query params.
    ///
    /// - API Endpoint: `/api/where/stops-for-route/{id}.json`
    ///
    /// - Parameters:
    ///   - id: The route ID.
    /// - Returns: An URL suitable for making a request to retrieve information.
    func getStopsForRoute(id: RouteID) -> URL {
        generateURL(path: String(
            format: "/api/where/stops-for-route/%@.json",
            NetworkHelpers.escapePathVariable(id)
        ))
    }

    /// Creates a full URL for the `getStopsForAgency` API call, including query params.
    ///
    /// - API Endpoint: `/api/where/stops-for-agency/{id}.json`
    ///
    /// - Parameters:
    ///   - id: The agency ID.
    /// - Returns: An URL suitable for making a request to retrieve information.
    func getStopsForAgency(id: String) -> URL {
        generateURL(path: String(
            format: "/api/where/stops-for-agency/%@.json",
            NetworkHelpers.escapePathVariable(id)
        ))
    }

    /// Creates a full URL for the `getRoutesForAgency` API call, including query params.
    ///
    /// - API Endpoint: `/api/where/routes-for-agency/{id}.json`
    ///
    /// - Parameters:
    ///   - id: The agency ID.
    /// - Returns: An URL suitable for making a request to retrieve information.
    func getRoutesForAgency(id: String) -> URL {
        generateURL(path: String(
            format: "/api/where/routes-for-agency/%@.json",
            NetworkHelpers.escapePathVariable(id)
        ))
    }

    /// Creates a full URL for the `getRoute` API call, including query params.
    ///
    /// - API Endpoint: `/api/where/routes-for-location.json`
    ///
    /// - Parameters:
    ///   - query: Search query
    ///   - region: The circular region from which to return results.
    /// - Returns: An URL suitable for making a request to retrieve information.
    func getRoute(query: String, region: CLCircularRegion) -> URL {
        generateURL(
            path: "/api/where/routes-for-location.json",
            params: [
                "lat": region.center.latitude,
                "lon": region.center.longitude,
                "query": query,
                "radius": String(max(region.radius, maxRegionalRadius))
        ])
    }

    /*
     See https://github.com/OneBusAway/onebusaway-iphone/issues/601
     for more information on this. In short, the issue is that
     the route disambiguation UI should always appears when there are
     multiple routes whose names contain the same search string, but
     sometimes this doesn't happen. It's a result of routes-for-location
     searches not having a wide enough radius.
     */
    private var maxRegionalRadius: CLLocationDistance { 40000.0 }

    /// Creates a full URL for the `getShape` API call, including query params.
    ///
    /// - API Endpoint: `/api/where/shape/{id}.json`
    ///
    /// - Parameters:
    ///   - id: The ID of the shape to retrieve.
    /// - Returns: An URL suitable for making a request to retrieve information.
    func getShape(id: String) -> URL {
        generateURL(path: String(
            format: "/api/where/shape/%@.json",
            NetworkHelpers.escapePathVariable(id)
        ))
    }

    /// Creates a full URL for the `getShape` API call, including query params.
    ///
    /// - API Endpoint: `/api/where/agencies-with-coverage.json`
    ///
    /// - Returns: An URL suitable for making a request to retrieve information.
    func getAgenciesWithCoverage() -> URL {
        generateURL(path: "/api/where/agencies-with-coverage.json")
    }

    /// Creates a full URL for the server's `config` API call.
    ///
    /// - API Endpoint: `/api/where/config.json`
    ///
    /// - Returns: An URL suitable for making a request to retrieve information.
    func getConfig() -> URL {
        generateURL(path: "/api/where/config.json")
    }

    // MARK: - Schedules

    /// Creates a `DateFormatter` pinned to `en_US_POSIX` and the Gregorian calendar
    /// so schedule `yyyy-MM-dd` query parameters never emit non-Gregorian years
    /// (e.g. Thai Buddhist or Japanese era) or non-ASCII digits.
    static func scheduleDateFormatter(timeZone: TimeZone) -> DateFormatter {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }

    private static func scheduleQueryParams(for date: Date?, timeZone: TimeZone) -> [String: Any]? {
        guard let date else { return nil }
        return ["date": scheduleDateFormatter(timeZone: timeZone).string(from: date)]
    }

    /// Creates a full URL for the `getScheduleForRoute` API call, including query params.
    ///
    /// - API Endpoint: `/api/where/schedule-for-route/{id}.json`
    ///
    /// - Parameters:
    ///   - id: The route ID.
    ///   - date: Optional date for which to retrieve the schedule. Defaults to current date.
    ///   - timeZone: Time zone used to resolve the civil day for `date`. Defaults to `.current`.
    /// - Returns: A URL suitable for making a request to retrieve schedule information.
    func getScheduleForRoute(id: RouteID, date: Date? = nil, timeZone: TimeZone = .current) -> URL {
        return generateURL(
            path: String(
                format: "/api/where/schedule-for-route/%@.json",
                NetworkHelpers.escapePathVariable(id)
            ),
            params: Self.scheduleQueryParams(for: date, timeZone: timeZone)
        )
    }

    /// Creates a full URL for the `getScheduleForStop` API call, including query params.
    ///
    /// - API Endpoint: `/api/where/schedule-for-stop/{id}.json`
    ///
    /// - Parameters:
    ///   - id: The stop ID.
    ///   - date: Optional date for which to retrieve the schedule. Defaults to current date.
    ///   - timeZone: Time zone used to resolve the civil day for `date`. Defaults to `.current`.
    /// - Returns: A URL suitable for making a request to retrieve schedule information.
    func getScheduleForStop(id: StopID, date: Date? = nil, timeZone: TimeZone = .current) -> URL {
        return generateURL(
            path: String(
                format: "/api/where/schedule-for-stop/%@.json",
                NetworkHelpers.escapePathVariable(id)
            ),
            params: Self.scheduleQueryParams(for: date, timeZone: timeZone)
        )
    }

    enum RegionalAlertsSource: String {
        case obaco = "/api/v1/regions/%@/alerts.pb"
        case rest = "/api/gtfs_realtime/alerts-for-agency/%@.pb"
    }

    /// Creates a full URL for the `getRegionalAlerts` REST API.
    ///
    /// - API Endpoint : `/api/gtfs_realtime/alerts-for-agency/{ID}.pb`
    ///
    /// - Parameters:
    ///   - agencyID: The ID of the agency for which alerts will be requested.
    /// - Returns: An URL suitable for making a request to retrieve information.
    func getRESTRegionalAlerts(agencyID: String) -> URL {
        generateURL(path: String(
            format: "/api/gtfs_realtime/alerts-for-agency/%@.pb",
            NetworkHelpers.escapePathVariable(agencyID)
        ))
    }

    func getStopProblem(
        stopID: StopID,
        code: StopProblemCode,
        comment: String?,
        location: CLLocation?
    ) -> URL {
        var args: [String: Any] = [
            "code": code.APIStringValue
        ]

        if let comment = comment {
            args["userComment"] = comment
        }

        if let location = location {
            args["userLat"] = location.coordinate.latitude
            args["userLon"] = location.coordinate.longitude
            args["userLocationAccuracy"] = location.horizontalAccuracy
        }

        return generateURL(
            path: String(format: "/api/where/report-problem-with-stop/%@.json", NetworkHelpers.escapePathVariable(stopID)),
            params: args
        )
    }

    func getTripProblem(
        tripID: String,
        serviceDate: Date,
        vehicleID: String?,
        stopID: StopID?,
        code: TripProblemCode,
        comment: String?,
        userOnVehicle: Bool,
        location: CLLocation?
    ) -> URL {
        let apiPath = "/api/where/report-problem-with-trip.json"
        var args: [String: Any] = [
            "tripId": tripID,
            "serviceDate": Int64(serviceDate.timeIntervalSince1970 * 1000),
            "code": code.APIStringValue,
            "userOnVehicle": userOnVehicle ? "true" : "false"
        ]

        if let vehicleID = vehicleID {
            args["vehicleId"] = vehicleID
        }

        if let stopID = stopID {
            args["stopId"] = stopID
        }

        if let comment = comment {
            args["userComment"] = comment
        }

        if let location = location {
            args["userLat"] = location.coordinate.latitude
            args["userLon"] = location.coordinate.longitude
            args["userLocationAccuracy"] = location.horizontalAccuracy
        }

        return generateURL(path: apiPath, params: args)
    }

    // MARK: - On-demand

    /// Creates a full URL for the `getOnDemandService` API call.
    ///
    /// - API Endpoint: `/api/ondemand/service/{id}.json`
    ///
    /// - Parameters:
    ///   - id: The combined on-demand service ID.
    ///   - geometryDetail: How much zone geometry to embed in the references.
    /// - Returns: An URL suitable for making a request to retrieve information.
    func getOnDemandService(id: String, geometryDetail: OnDemandGeometryDetail) -> URL {
        generateURL(
            path: String(format: "/api/ondemand/service/%@.json", NetworkHelpers.escapePathVariable(id)),
            params: ["geometryDetail": geometryDetail.rawValue]
        )
    }

    /// Creates a full URL for the `getOnDemandServices(agencyID:)` API call.
    ///
    /// - API Endpoint: `/api/ondemand/services-for-agency/{id}.json`
    func getOnDemandServices(agencyID: String, geometryDetail: OnDemandGeometryDetail) -> URL {
        generateURL(
            path: String(format: "/api/ondemand/services-for-agency/%@.json", NetworkHelpers.escapePathVariable(agencyID)),
            params: ["geometryDetail": geometryDetail.rawValue]
        )
    }

    /// Creates a full URL for the `getOnDemandServices(region:)` API call, in
    /// the server's viewport mode (`latSpan`/`lonSpan`, no `radius`).
    ///
    /// - API Endpoint: `/api/ondemand/services-for-location.json`
    func getOnDemandServices(region: MKCoordinateRegion, geometryDetail: OnDemandGeometryDetail) -> URL {
        generateURL(path: "/api/ondemand/services-for-location.json", params: [
            "lat": region.center.latitude,
            "lon": region.center.longitude,
            "latSpan": region.span.latitudeDelta,
            "lonSpan": region.span.longitudeDelta,
            "geometryDetail": geometryDetail.rawValue
        ])
    }

    /// Creates a full URL for the `getOnDemandServices(near:radiusMeters:)` API
    /// call, in the server's point mode (`radius`, no span). The server lets a
    /// positive radius win over a span, so none is sent.
    ///
    /// - API Endpoint: `/api/ondemand/services-for-location.json`
    func getOnDemandServices(near coordinate: CLLocationCoordinate2D, radiusMeters: Double, geometryDetail: OnDemandGeometryDetail) -> URL {
        generateURL(path: "/api/ondemand/services-for-location.json", params: [
            "lat": coordinate.latitude,
            "lon": coordinate.longitude,
            "radius": radiusMeters,
            "geometryDetail": geometryDetail.rawValue
        ])
    }

    // MARK: - Survey API URL Builders

    /// Creates a full URL for the `getSurveys` API call, including query params.
    ///
    /// - API Endpoint: `/api/v1/regions/{region_id}/surveys.json`
    ///
    /// - Parameter userID: The user's unique identifier
    /// - Parameter regionID: The region identifier
    /// - Returns: An URL suitable for making a request to retrieve surveys.
    func getSurveys(userID: String, regionID: Int) -> URL? {
        guard let surveyBaseURL = surveyBaseURL else { return nil }

        let builder = RESTAPIURLBuilder(baseURL: surveyBaseURL, defaultQueryItems: defaultQueryItems)
        return builder.generateURL(
            path: "/api/v1/regions/\(regionID)/surveys.json",
            params: ["user_id": userID]
        )
    }

    /// Creates a full URL for the `submitSurveyResponse` API call.
    ///
    /// - API Endpoint: `/api/v1/survey_responses/`
    ///
    /// - Returns: An URL suitable for making a POST request to submit survey responses.
    func submitSurveyResponse() -> URL? {
        guard let surveyBaseURL = surveyBaseURL else { return nil }

        let builder = RESTAPIURLBuilder(baseURL: surveyBaseURL, defaultQueryItems: defaultQueryItems)
        return builder.generateURL(path: "/api/v1/survey_responses/")
    }

    /// Creates a full URL for the `updateSurveyResponse` API call.
    ///
    /// - API Endpoint: `/api/v1/survey_responses/{response_id}`
    ///
    /// - Parameter responseID: The ID of the existing survey response
    /// - Returns: An URL suitable for making a PUT request to update survey responses.
    func updateSurveyResponse(responseID: String) -> URL? {
        guard let surveyBaseURL = surveyBaseURL else { return nil }

        let builder = RESTAPIURLBuilder(baseURL: surveyBaseURL, defaultQueryItems: defaultQueryItems)
        return builder.generateURL(path: "/api/v1/survey_responses/\(NetworkHelpers.escapePathVariable(responseID))")
    }
}

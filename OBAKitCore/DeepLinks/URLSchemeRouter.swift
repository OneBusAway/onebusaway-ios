//
//  URLSchemeRouter.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation

/// A data object for viewing a stop from decoding an URL with `URLSchemeRouter`.
public struct StopURLData: Equatable, Sendable {
    public let stopID: StopID
    public let regionID: Int?
    public let bookmarkID: UUID?
    public let activityID: String?

    /// Initializes a `StopURLData` instance.
    ///
    /// - Parameters:
    ///   - stopID: The unique identifier of the target stop.
    ///   - regionID: The optional region identifier hosting the stop.
    public init(stopID: StopID, regionID: Int? = nil, bookmarkID: UUID? = nil, activityID: String? = nil) {
        self.stopID = stopID
        self.regionID = regionID
        self.bookmarkID = bookmarkID
        self.activityID = activityID
    }
}

/// Decoded payload for navigating straight into a trip view via custom scheme or Universal Link.
public struct TripURLData: Equatable, Sendable {
    public let stopID: StopID
    public let regionID: Int
    public let tripID: String
    public let serviceDate: Date
    public let stopSequence: Int
    public let vehicleID: String?
    public let destinationStopID: StopID?

    public init(
        stopID: StopID,
        regionID: Int,
        tripID: String,
        serviceDate: Date,
        stopSequence: Int,
        vehicleID: String? = nil,
        destinationStopID: StopID? = nil
    ) {
        self.stopID = stopID
        self.regionID = regionID
        self.tripID = tripID
        self.serviceDate = serviceDate
        self.stopSequence = stopSequence
        self.vehicleID = vehicleID
        self.destinationStopID = destinationStopID
    }
}

/// `AddRegionURLData` is a data structure that encapsulates the information needed to add a new region
/// through a deep link. All URL values must be percent-encoded inside the deep link; an unencoded `&`
/// inside a nested URL ends that value.
///
/// - Parameters:
///   - name: The name of the region to be added. This is a human-readable string that identifies the region.
///   - regionID: The region's identifier on the Obaco sidecar. Optional, because links generated before
///               `region-id` was emitted omit it — but every sidecar-backed feature (alerts, alarms, push
///               registration, surveys) 404s when it's missing, since `Region` then falls back to a random
///               identifier the sidecar has never heard of.
///   - obaURL: The URL to the OneBusAway (OBA) server for the region. This URL is used to access transit data.
///   - otpURL: An optional URL to the OpenTripPlanner (OTP) server, used for trip planning.
///   - sidecarURL: An optional base URL for the Obaco sidecar server.
///   - umamiURL: An optional Umami analytics server URL. Never read this directly to decide whether
///               analytics is enabled — use `umamiAnalytics`.
///   - umamiID: An optional Umami website ID. Like `umamiURL`, this can dangle (e.g. an ID with an
///              invalid URL); use `umamiAnalytics`.
public struct AddRegionURLData {
    public let name: String
    public let regionID: Int?
    public let obaURL: URL
    public let otpURL: URL?
    /// An optional URL to an OTP 2.x GTFS GraphQL server (`otp-graphql-url`).
    /// Its presence is the explicit "this is an OTP 2.x GraphQL server" signal;
    /// when set, it is preferred over `otpURL` for trip planning.
    public let otpGraphQLURL: URL?
    /// Whether the GraphQL server exposes vehicle rental data
    /// (`otp-graphql-bikeshare=true`). Meaningless without `otpGraphQLURL`.
    public let supportsOTPGraphQLBikeshare: Bool
    public let sidecarURL: URL?
    public let umamiURL: URL?
    public let umamiID: String?

    /// The both-or-nothing Umami config: non-nil only when both `umamiURL` and a
    /// non-blank `umamiID` are present. Consumers must use this, not the raw fields.
    public var umamiAnalytics: UmamiAnalyticsConfig? {
        UmamiAnalyticsConfig(url: umamiURL, id: umamiID)
    }
}

/// `URLType` represents the types of URLs that the `URLSchemeRouter` can handle.
/// It distinguishes between viewing a stop and adding a region through deep linking.
///
/// - viewStop: A URL type for viewing details of a specific stop.
///   Contains a `StopURLData` object with the stop ID and region ID.
/// - viewTrip: A URL type for viewing a specific trip via `<scheme>://view-trip?...`.
/// - addRegion: A URL type for adding a new region.
///   Contains an optional `AddRegionURLData` object with the necessary information for adding the region.
///   If the data is nil, it indicates that the URL didn't contain valid or complete data for adding a region.
/// - viewRentals: A URL type for showing bikeshare and scooter rentals on the map around a
///   coordinate (`onebusaway://rentals?lat=47.61&lon=-122.34`). Only produced for a valid
///   coordinate; a malformed link decodes to nil, like an unknown host.
public enum URLType {
    case viewStop(StopURLData)
    case viewTrip(TripURLData)
    case addRegion(AddRegionURLData?)
    case viewRentals(CLLocationCoordinate2D)
}
/// Provides support for deep linking into the app by way of a custom URL scheme.
///
/// Custom URL scheme deep linking (e.g. `onebusaway://view-stop?stopID=12345&regionID=1`)
/// is the most reliable way to perform deep linking into the iOS app from an extension like the Today View.
/// The only reason we don't use it everywhere is because the URLs generated are completely useless unless
/// their recipient has a compatible version of OneBusAway installed on their device.
public class URLSchemeRouter: NSObject {
    /// The app bundle's URL scheme for extensions.
    private let scheme: String

    private let viewStopHost = "view-stop"
    private let viewTripHost = "view-trip"
    private let addRegionHost = "add-region"
    private let viewRentalsHost = "rentals"

    /// Creates a new URL Scheme Router.
    /// - Parameter scheme: The app bundle's `extensionURLScheme` value.
    public init(scheme: String) {
        self.scheme = scheme
    }

    /// Decode URL Types based on host
    public func decodeURLType(from url: URL) -> URLType? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }

        switch components.host {
        case viewStopHost, "stop", "viewStop":
            return decodeViewStop(from: components)
        case viewTripHost:
            return decodeViewTrip(from: components)
        case addRegionHost:
            return decodeAddRegion(from: components)
        case viewRentalsHost:
            return decodeViewRentals(from: components)
        default:
            return nil
        }
    }

    /// Encodes a custom-scheme URL targeting a specific trip (`<scheme>://view-trip?...`).
    public func encodeViewTrip(_ trip: TripURLData) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = viewTripHost
        var items = [
            URLQueryItem(name: "stop_id", value: trip.stopID),
            URLQueryItem(name: "region_id", value: String(trip.regionID)),
            URLQueryItem(name: "trip_id", value: trip.tripID),
            URLQueryItem(name: "service_date", value: String(trip.serviceDate.timeIntervalSince1970)),
            URLQueryItem(name: "stop_sequence", value: String(trip.stopSequence)),
        ]
        if let vehicleID = trip.vehicleID, !vehicleID.isEmpty {
            items.append(URLQueryItem(name: "vehicle_id", value: vehicleID))
        }
        if let destinationStopID = trip.destinationStopID, !destinationStopID.isEmpty {
            items.append(URLQueryItem(name: "destination_stop_id", value: destinationStopID))
        }
        components.queryItems = items
        return components.url!
    }

    /// Decodes a custom-scheme `<scheme>://view-trip?...` URL into `TripURLData`.
    /// Universal `https` trip links are decoded by `AppLinksRouter.decode(url:)`.
    public func decodeIncomingTripURL(from url: URL) -> TripURLData? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == scheme.lowercased(),
              case .viewTrip(let trip)? = decodeViewTrip(from: components) else {
            return nil
        }
        return trip
    }

    private func decodeViewTrip(from components: URLComponents) -> URLType? {
        guard components.host == viewTripHost,
              let stopID = components.queryItem(named: "stop_id")?.value?.strip(), !stopID.isEmpty,
              let regionStr = components.queryItem(named: "region_id")?.value?.strip(),
              let regionID = Int(regionStr),
              let trip = Self.decodeTripQueryParameters(from: components, stopID: stopID, regionID: regionID) else {
            return nil
        }
        return .viewTrip(trip)
    }

    /// Earliest accepted trip `service_date` timestamp (`2000-01-01T00:00:00Z`).
    private static let minimumServiceDateTimestamp: TimeInterval = 946_684_800
    /// Latest accepted trip `service_date` timestamp (`2100-01-01T00:00:00Z`).
    private static let maximumServiceDateTimestamp: TimeInterval = 4_102_444_800

    /// Returns `true` when `timestamp` is finite and falls within `[2000-01-01T00:00:00Z, 2100-01-01T00:00:00Z]`.
    /// Shared by `URLSchemeRouter` and `AppLinksRouter` so extreme values like `1e300` cannot overflow
    /// `Int64(serviceDate.timeIntervalSince1970 * 1000)` when building API requests.
    public static func isValidServiceDateTimestamp(_ timestamp: TimeInterval) -> Bool {
        timestamp.isFinite && (minimumServiceDateTimestamp...maximumServiceDateTimestamp).contains(timestamp)
    }

    private static func decodeTripQueryParameters(
        from components: URLComponents,
        stopID: StopID,
        regionID: Int
    ) -> TripURLData? {
        guard let tripID = components.queryItem(named: "trip_id")?.value?.strip(), !tripID.isEmpty,
              let dateStr = components.queryItem(named: "service_date")?.value?.strip(),
              let dateSeconds = TimeInterval(dateStr), isValidServiceDateTimestamp(dateSeconds),
              let seqStr = components.queryItem(named: "stop_sequence")?.value?.strip(),
              let stopSequence = Int(seqStr) else {
            return nil
        }
        let vehicleID = nonEmptyQueryValue(named: "vehicle_id", in: components)
        let destinationStopID = nonEmptyQueryValue(named: "destination_stop_id", in: components)
        return TripURLData(
            stopID: stopID,
            regionID: regionID,
            tripID: tripID,
            serviceDate: Date(timeIntervalSince1970: dateSeconds),
            stopSequence: stopSequence,
            vehicleID: vehicleID,
            destinationStopID: destinationStopID
        )
    }

    private static func nonEmptyQueryValue(named name: String, in components: URLComponents) -> String? {
        guard let value = components.queryItem(named: name)?.value?.strip(), !value.isEmpty else {
            return nil
        }
        return value
    }

    /// Decodes a stop destination from either a matching custom-scheme URL
    /// (`<scheme>://stop?stop_id=...&region_id=...`) or an `http`/`https`
    /// universal link (`/regions/<regionID>/stops/<stopID>` or `/stop?stop_id=...`).
    public func decodeIncomingStopURL(from url: URL) -> StopURLData? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let urlScheme = components.scheme?.lowercased() else {
            return nil
        }

        if urlScheme == scheme.lowercased() {
            if case .viewStop(let stopData) = decodeURLType(from: url) {
                return stopData
            }
            return nil
        }

        if urlScheme == "https" || urlScheme == "http" {
            return Self.decodeUniversalStopLink(from: components)
        }

        return nil
    }

    /// Decodes a universal link pointing at a stop (`/regions/{regionID}/stops/{stopID}`
    /// or `/stop?stop_id=...&region_id=...`).
    public static func decodeUniversalStopLink(from url: URL) -> StopURLData? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let urlScheme = components.scheme?.lowercased(),
              urlScheme == "https" || urlScheme == "http" else {
            return nil
        }
        return decodeUniversalStopLink(from: components)
    }

    private static func decodeUniversalStopLink(from components: URLComponents) -> StopURLData? {
        // Split before decoding so an escaped slash inside a stop ID stays in its segment.
        let encodedSegments = components.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: true)
        let pathSegments = encodedSegments.compactMap { String($0).removingPercentEncoding }
        guard pathSegments.count == encodedSegments.count else { return nil }

        // Match /regions/<regionID>/stops/<stopID> (case-insensitive literals).
        if pathSegments.count == 4,
           pathSegments[0].caseInsensitiveCompare("regions") == .orderedSame,
           pathSegments[2].caseInsensitiveCompare("stops") == .orderedSame {
            let stopID = pathSegments[3].strip()
            guard !stopID.isEmpty,
                  let regionID = Int(pathSegments[1].strip()) else {
                return nil
            }
            return StopURLData(stopID: stopID, regionID: regionID)
        }

        // Match /stop?stop_id=...&region_id=...
        if pathSegments.count == 1,
           pathSegments[0].caseInsensitiveCompare("stop") == .orderedSame {
            return decodeStopQueryParameters(from: components, requireRegionID: false)
        }

        return nil
    }

    // MARK: - Rentals URLs

    /// Encodes a link that opens the map's bike and scooter layers around `coordinate`.
    public func encodeViewRentals(coordinate: CLLocationCoordinate2D) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = viewRentalsHost
        components.queryItems = [
            URLQueryItem(name: "lat", value: String(coordinate.latitude)),
            URLQueryItem(name: "lon", value: String(coordinate.longitude))
        ]
        return components.url!
    }

    /// Decodes `rentals?lat=…&lon=…`. Both are required, must parse as finite
    /// numbers, and must lie on the globe; anything else is not a rentals link
    /// (nil), so the app ignores it rather than flying the map to (0, 0) or to a
    /// coordinate MapKit would reject.
    private func decodeViewRentals(from components: URLComponents) -> URLType? {
        guard
            let latString = components.queryItem(named: "lat")?.value?.strip(),
            let lonString = components.queryItem(named: "lon")?.value?.strip(),
            let latitude = Double(latString),
            let longitude = Double(lonString),
            latitude.isFinite, longitude.isFinite,
            (-90.0...90.0).contains(latitude),
            (-180.0...180.0).contains(longitude) else {
            return nil
        }
        return .viewRentals(CLLocationCoordinate2D(latitude: latitude, longitude: longitude))
    }

    // MARK: - Stop URLs

    /// Encodes a bookmark's stop and preserves which bookmark the rider opened.
    public func encodeViewBookmark(_ bookmark: Bookmark) -> URL {
        encodeViewStop(stopID: bookmark.stopID, regionID: bookmark.regionIdentifier, bookmarkID: bookmark.id)
    }

    /// Encodes the ID for a Stop along with its Region ID into an URL with the scheme `extensionURLScheme`.
    /// - Parameters:
    ///   - stopID: The ID for the Stop.
    ///   - regionID: The ID for the Region that hosts the Stop.
    public func encodeViewStop(stopID: StopID, regionID: Int, bookmarkID: UUID? = nil, activityID: String? = nil) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = viewStopHost
        components.queryItems = [URLQueryItem(name: "stopID", value: stopID), URLQueryItem(name: "regionID", value: String(regionID))]
        if let bookmarkID {
            components.queryItems?.append(URLQueryItem(name: "bookmarkID", value: bookmarkID.uuidString))
        }
        if let activityID {
            components.queryItems?.append(URLQueryItem(name: "activityID", value: activityID))
        }

        return components.url!
    }

    /// Decodes a `StopURLData` struct from `url`, which can be used to display a stop.
    /// - Parameter url: An URL created from calling `URLSchemeRouter.encode()`
    private func decodeViewStop(from components: URLComponents) -> URLType? {
        let isStopHost = components.host == "stop"
        guard let data = Self.decodeStopQueryParameters(from: components, requireRegionID: !isStopHost) else {
            return nil
        }
        return .viewStop(data)
    }

    private static func decodeStopQueryParameters(from components: URLComponents, requireRegionID: Bool) -> StopURLData? {
        guard
            let rawStopID = components.queryItem(named: "stopID")?.value
                ?? components.queryItem(named: "stop_id")?.value
                ?? components.queryItem(named: "id")?.value
        else {
            return nil
        }
        let stopID = rawStopID.strip()
        guard !stopID.isEmpty else {
            return nil
        }
        let regionIDString = components.queryItem(named: "regionID")?.value
            ?? components.queryItem(named: "region_id")?.value
            ?? components.queryItem(named: "region")?.value

        let regionID: Int?
        if let regionIDString {
            guard let parsed = Int(regionIDString.strip()) else { return nil }
            regionID = parsed
        } else if !requireRegionID {
            regionID = nil
        } else {
            return nil
        }

        let bookmarkID = components.queryItem(named: "bookmarkID")?.value.flatMap(UUID.init(uuidString:))
        let activityID = components.queryItem(named: "activityID")?.value?.strip()
        return StopURLData(
            stopID: stopID,
            regionID: regionID,
            bookmarkID: bookmarkID,
            activityID: activityID?.isEmpty == false ? activityID : nil
        )
    }

    // MARK: - Add Region URLs
    /// Decodes an `AddRegionURLData` from `add-region` URL components. `name` and a valid
    /// `oba-url` are required; `region-id`, `otp-url`, `otp-graphql-url`,
    /// `otp-graphql-bikeshare`, `sidecar-url`, `umami-url`, and
    /// `umami-id` are optional, and invalid optional values degrade to `nil`.
    private func decodeAddRegion(from components: URLComponents) -> URLType? {
        guard
            let rawName = components.queryItem(named: "name")?.value,
            let obaUrlString = components.queryItem(named: "oba-url")?.value,
            let obaURL = validateAndCreateURL(from: obaUrlString) else {
            return .addRegion(nil)
        }
        let name = rawName.strip()
        guard !name.isEmpty else {
            return .addRegion(nil)
        }

        var umamiID: String?
        if let rawUmamiID = components.queryItem(named: "umami-id")?.value {
            let trimmed = rawUmamiID.strip()
            umamiID = trimmed.isEmpty ? nil : trimmed
        }

        // A malformed region-id degrades to nil rather than rejecting the link:
        // the region is still worth adding, it just loses sidecar features.
        var regionID: Int?
        if let rawRegionID = components.queryItem(named: "region-id")?.value {
            regionID = Int(rawRegionID.strip())
        }

        let bikeshareFlag = components.queryItem(named: "otp-graphql-bikeshare")?.value?.strip().lowercased()

        return .addRegion(AddRegionURLData(
            name: name,
            regionID: regionID,
            obaURL: obaURL,
            otpURL: optionalURL(named: "otp-url", in: components),
            otpGraphQLURL: optionalURL(named: "otp-graphql-url", in: components),
            supportsOTPGraphQLBikeshare: bikeshareFlag == "true" || bikeshareFlag == "1",
            sidecarURL: optionalURL(named: "sidecar-url", in: components),
            umamiURL: optionalURL(named: "umami-url", in: components),
            umamiID: umamiID))
    }

    /// Extracts and validates an optional URL query item; missing or invalid values become `nil`.
    private func optionalURL(named name: String, in components: URLComponents) -> URL? {
        guard let string = components.queryItem(named: name)?.value else {
            return nil
        }
        return validateAndCreateURL(from: string)
    }

    /// Validates that a URL string represents a proper URL with a scheme or is a valid path
    private func validateAndCreateURL(from urlString: String) -> URL? {
        // First check if the string is blank (empty or whitespace only)
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }

        // Try to create URL
        guard let url = URL(string: trimmed) else {
            return nil
        }

        // Validate the URL has either a scheme or is a path
        if url.scheme != nil || trimmed.hasPrefix("/") {
            return url
        }

        return nil
    }
}

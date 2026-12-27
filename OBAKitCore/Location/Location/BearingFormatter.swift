//
//  BearingFormatter.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation

/// Computes compass bearings, cardinal directions, and localized VoiceOver
/// transit summary announcements from geographic coordinates.
public enum BearingFormatter {

    /// Input describing a nearby-stops summary for VoiceOver.
    public struct TransitSummaryInput: Sendable {
        public let stopCount: Int
        public let nearestStopName: String?
        public let nearestStopCoordinate: CLLocationCoordinate2D?
        public let nearestStopRouteCount: Int
        public let referenceCoordinate: CLLocationCoordinate2D?

        public init(
            stopCount: Int,
            nearestStopName: String? = nil,
            nearestStopCoordinate: CLLocationCoordinate2D? = nil,
            nearestStopRouteCount: Int = 0,
            referenceCoordinate: CLLocationCoordinate2D? = nil
        ) {
            self.stopCount = stopCount
            self.nearestStopName = nearestStopName
            self.nearestStopCoordinate = nearestStopCoordinate
            self.nearestStopRouteCount = nearestStopRouteCount
            self.referenceCoordinate = referenceCoordinate
        }
    }

    /// Normalizes any finite angle in degrees to `[0, 360)`.
    public static func normalizedDegrees(_ degrees: CLLocationDirection) -> CLLocationDirection {
        guard degrees.isFinite else { return 0 }
        let remainder = degrees.truncatingRemainder(dividingBy: 360.0)
        return remainder < 0 ? remainder + 360.0 : remainder
    }

    /// Initial great-circle compass bearing from `origin` to `destination`,
    /// in degrees clockwise from true north (`[0, 360)`).
    public static func compassBearing(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D
    ) -> CLLocationDirection {
        let lat1 = origin.latitude * .pi / 180.0
        let lat2 = destination.latitude * .pi / 180.0
        let deltaLon = (destination.longitude - origin.longitude) * .pi / 180.0
        let y = sin(deltaLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(deltaLon)
        return normalizedDegrees(atan2(y, x) * 180.0 / .pi)
    }

    /// Maps a compass bearing in degrees to the nearest of the 8 cardinal /
    /// intercardinal directions, or `.unknown` when non-finite.
    public static func cardinalDirection(forBearing degrees: CLLocationDirection) -> Direction {
        guard degrees.isFinite else { return .unknown }
        let normalized = normalizedDegrees(degrees)
        let sector = Int(((normalized + 22.5) / 45.0).rounded(.down)) % 8
        switch sector {
        case 0: return .n
        case 1: return .ne
        case 2: return .e
        case 3: return .se
        case 4: return .s
        case 5: return .sw
        case 6: return .w
        case 7: return .nw
        default: return .unknown
        }
    }

    /// Returns the cardinal direction from `origin` to `destination`, or `nil`
    /// when either coordinate is invalid or the distance is below `minimumDistanceMeters`.
    public static func cardinalDirection(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D,
        minimumDistanceMeters: CLLocationDistance = 1.0
    ) -> Direction? {
        guard CLLocationCoordinate2DIsValid(origin), CLLocationCoordinate2DIsValid(destination) else {
            return nil
        }
        let distance = CLLocation(latitude: origin.latitude, longitude: origin.longitude)
            .distance(from: CLLocation(latitude: destination.latitude, longitude: destination.longitude))
        guard distance >= minimumDistanceMeters else {
            return nil
        }
        let bearing = compassBearing(from: origin, to: destination)
        let direction = cardinalDirection(forBearing: bearing)
        return direction == .unknown ? nil : direction
    }

    /// Localization key in `OBAKitCore` for the full name of `direction`.
    public static func localizationKey(for direction: Direction) -> String? {
        switch direction {
        case .n: return "formatters.cardinal_direction.north"
        case .ne: return "formatters.cardinal_direction.northeast"
        case .e: return "formatters.cardinal_direction.east"
        case .se: return "formatters.cardinal_direction.southeast"
        case .s: return "formatters.cardinal_direction.south"
        case .sw: return "formatters.cardinal_direction.southwest"
        case .w: return "formatters.cardinal_direction.west"
        case .nw: return "formatters.cardinal_direction.northwest"
        case .unknown: return nil
        }
    }

    /// Localized full cardinal direction name (e.g., `"Northeast"`), or `nil` for `.unknown`.
    public static func localizedDirectionName(
        _ direction: Direction,
        bundle: Bundle? = nil
    ) -> String? {
        guard let key = localizationKey(for: direction) else { return nil }
        let fallback = direction.canonicalAbbreviation ?? ""
        return (bundle ?? .obaKitCore).localizedString(forKey: key, value: fallback, table: nil)
    }

    /// Localized full cardinal direction name for a bearing in degrees.
    public static func localizedDirectionName(
        forBearing degrees: CLLocationDirection,
        bundle: Bundle? = nil
    ) -> String? {
        localizedDirectionName(cardinalDirection(forBearing: degrees), bundle: bundle)
    }

    /// Formats a directional phrase such as `"To the Northeast"`, or `nil` when
    /// `origin` and `destination` are coincident or invalid.
    public static func formattedBearingPhrase(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D,
        locale: Locale = .current,
        bundle: Bundle? = nil
    ) -> String? {
        guard let direction = cardinalDirection(from: origin, to: destination),
              let directionName = localizedDirectionName(direction, bundle: bundle) else {
            return nil
        }
        let format = (bundle ?? .obaKitCore).localizedString(
            forKey: "bearing_formatter.to_the_direction_fmt",
            value: "To the %@",
            table: nil
        )
        return String(format: format, locale: locale, directionName)
    }

    /// Formats a pluralized nearby-stop count (e.g., `"1 nearby stop"`, `"5 nearby stops"`).
    public static func formattedNearbyStopsCount(
        _ count: Int,
        locale: Locale = .current,
        bundle: Bundle? = nil
    ) -> String {
        let format = (bundle ?? .obaKitCore).localizedString(
            forKey: "bearing_formatter.nearby_stops_count_fmt",
            value: "%d nearby stops",
            table: nil
        )
        return String(format: format, locale: locale, count)
    }

    /// Formats a pluralized route count (e.g., `"1 route"`, `"4 routes"`).
    public static func formattedRoutesCount(
        _ count: Int,
        locale: Locale = .current,
        bundle: Bundle? = nil
    ) -> String {
        let format = (bundle ?? .obaKitCore).localizedString(
            forKey: "bearing_formatter.routes_count_fmt",
            value: "%d routes",
            table: nil
        )
        return String(format: format, locale: locale, count)
    }

    /// Formats a distance in meters using locale-appropriate natural units.
    public static func formattedDistance(
        meters: CLLocationDistance,
        locale: Locale = .current
    ) -> String {
        let formatter = MeasurementFormatter()
        formatter.locale = locale
        formatter.unitOptions = .naturalScale
        formatter.unitStyle = .medium
        formatter.numberFormatter.maximumFractionDigits = 0
        return formatter.string(from: Measurement(value: max(0, meters), unit: UnitLength.meters))
    }

    /// Formats a compass-bearing summary for a single stop relative to `origin`.
    public static func stopBearingSummary(
        stop: Stop,
        from origin: CLLocationCoordinate2D,
        locale: Locale = .current,
        bundle: Bundle? = nil
    ) -> String? {
        let destination = stop.location.coordinate
        guard CLLocationCoordinate2DIsValid(origin), CLLocationCoordinate2DIsValid(destination) else {
            return nil
        }

        var parts: [String] = [stop.name]
        if let bearingPhrase = formattedBearingPhrase(from: origin, to: destination, locale: locale, bundle: bundle) {
            parts.append(bearingPhrase)
        }

        let distance = CLLocation(latitude: origin.latitude, longitude: origin.longitude)
            .distance(from: CLLocation(latitude: destination.latitude, longitude: destination.longitude))
        if distance >= 1.0 {
            parts.append(formattedDistance(meters: distance, locale: locale))
        }

        let routeCount = max(stop.routes?.count ?? 0, stop.routeIDs.count)
        if routeCount > 0 {
            parts.append(formattedRoutesCount(routeCount, locale: locale, bundle: bundle))
        }

        return parts.joined(separator: ", ")
    }

    /// Builds a structured VoiceOver transit summary from the given `stops`
    /// and `referenceCoordinate`.
    public static func transitSummary(
        stops: [Stop],
        referenceCoordinate: CLLocationCoordinate2D?,
        locale: Locale = .current,
        bundle: Bundle? = nil
    ) -> String {
        let resolvedBundle = bundle ?? .obaKitCore
        guard !stops.isEmpty else {
            return resolvedBundle.localizedString(
                forKey: "bearing_formatter.no_nearby_stops",
                value: "No transit stops in this area",
                table: nil
            )
        }

        let nearestStop: Stop?
        if let referenceCoordinate, CLLocationCoordinate2DIsValid(referenceCoordinate) {
            nearestStop = stops.min {
                Stop.squaredDistance($0, to: referenceCoordinate) < Stop.squaredDistance($1, to: referenceCoordinate)
            }
        } else {
            nearestStop = stops.first
        }

        let routeCount = nearestStop.map { max($0.routes?.count ?? 0, $0.routeIDs.count) } ?? 0
        return transitSummary(
            input: TransitSummaryInput(
                stopCount: stops.count,
                nearestStopName: nearestStop?.name,
                nearestStopCoordinate: nearestStop?.location.coordinate,
                nearestStopRouteCount: routeCount,
                referenceCoordinate: referenceCoordinate
            ),
            locale: locale,
            bundle: resolvedBundle
        )
    }

    /// Builds a structured VoiceOver transit summary from `TransitSummaryInput`.
    public static func transitSummary(
        input: TransitSummaryInput,
        locale: Locale = .current,
        bundle: Bundle? = nil
    ) -> String {
        let resolvedBundle = bundle ?? .obaKitCore
        guard input.stopCount > 0 else {
            return resolvedBundle.localizedString(
                forKey: "bearing_formatter.no_nearby_stops",
                value: "No transit stops in this area",
                table: nil
            )
        }

        let countText = formattedNearbyStopsCount(input.stopCount, locale: locale, bundle: resolvedBundle)

        guard let nearestName = input.nearestStopName, !nearestName.isEmpty else {
            return countText
        }

        let nearestFormat = resolvedBundle.localizedString(
            forKey: "bearing_formatter.nearest_stop_fmt",
            value: "Nearest stop: %@",
            table: nil
        )
        var detailParts: [String] = [String(format: nearestFormat, locale: locale, nearestName)]

        if let origin = input.referenceCoordinate,
           let destination = input.nearestStopCoordinate,
           CLLocationCoordinate2DIsValid(origin),
           CLLocationCoordinate2DIsValid(destination) {
            if let bearingPhrase = formattedBearingPhrase(from: origin, to: destination, locale: locale, bundle: resolvedBundle) {
                detailParts.append(bearingPhrase)
            }
            let distance = CLLocation(latitude: origin.latitude, longitude: origin.longitude)
                .distance(from: CLLocation(latitude: destination.latitude, longitude: destination.longitude))
            if distance >= 1.0 {
                detailParts.append(formattedDistance(meters: distance, locale: locale))
            }
        }

        if input.nearestStopRouteCount > 0 {
            detailParts.append(formattedRoutesCount(input.nearestStopRouteCount, locale: locale, bundle: resolvedBundle))
        }

        return "\(countText). \(detailParts.joined(separator: ", "))"
    }
}

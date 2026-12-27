//
//  Formatters+TransitEntities.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

extension Formatters {
    // MARK: - Stops

    /// Generates a formatted title consisting of the stop name and direction.
    ///
    /// - Parameter stop: The `Stop` from which to generate a title.
    /// - Returns: A formatted title, including the stop's name and direction.
    public class func formattedTitle(stop: Stop) -> String {
        if let abbreviation = directionAbbreviation(stop.direction) {
            return "\(stop.name) (\(abbreviation))"
        }
        else {
            return stop.name
        }
    }

    /// Creates a string suitable for use as an accessibility label for a stop annotation view on the map.
    /// - Parameters:
    ///   - stop: The `Stop` object to generate an accessibility label from.
    ///   - bookmarkName: The user's name for this stop, when the pin is a bookmark.
    ///   Led with, so VoiceOver announces the name the user chose — the same thing
    ///   the pin's visible label shows — rather than only the stop's own name.
    /// - Returns: A localized string.
    public class func formattedAccessibilityLabel(stop: Stop, bookmarkName: String? = nil) -> String {
        var parts: [String] = []

        if let bookmarkName, !bookmarkName.isEmpty, bookmarkName != stop.name {
            parts.append(bookmarkName)
        }

        parts.append(stop.name)

        if let direction = directionString(stop.direction) {
            parts.append(direction)
        }

        if let routes = Formatters.formattedRoutes(stop.routes) {
            parts.append(routes)
        }

        if let wheelchairBoarding = wheelchairBoardingText(stop.wheelchairBoarding) {
            parts.append(wheelchairBoarding)
        }

        let fmt = OBALoc("formatters.stop_id_fmt", value: "Stop ID: %@", comment: "A string that prefixes a stop ID to tell the user what that value is.")
        parts.append(String(format: fmt, stop.code))

        return parts.joined(separator: "; ")
    }

    /// Whether a rider in a wheelchair can board at a stop, in words. Nil when the
    /// agency doesn't say: unknown is not the same as not accessible, so nothing is said.
    public class func wheelchairBoardingText(_ boarding: WheelchairBoarding) -> String? {
        switch boarding {
        case .accessible:
            return OBALoc("formatters.wheelchair_boarding.accessible", value: "Wheelchair accessible", comment: "Said about a transit stop where a rider in a wheelchair can board (GTFS wheelchair_boarding 1: some vehicles at the stop can be boarded in a wheelchair). Read by VoiceOver.")
        case .notAccessible:
            return OBALoc("formatters.wheelchair_boarding.not_accessible", value: "Not wheelchair accessible", comment: "Said about a transit stop where a rider in a wheelchair cannot board (GTFS wheelchair_boarding 2). Shown next to the wheelchair symbol on the stop page, and read by VoiceOver.")
        case .unknown:
            return nil
        }
    }

    /// Provides the a localized string representing the cardinal direction that is passed in. For example, `.n` returns `"North"`.
    /// - Parameter direction: The direction enum value.
    /// - Returns: A localized string representing the direction.
    public class func directionString(_ direction: Direction) -> String? {
        switch direction {
        case .n: return OBALoc("formatters.cardinal_direction.north", value: "North", comment: "North Direction")
        case .ne: return OBALoc("formatters.cardinal_direction.northeast", value: "Northeast", comment: "Northeast Direction")
        case .e: return OBALoc("formatters.cardinal_direction.east", value: "East", comment: "East Direction")
        case .se: return OBALoc("formatters.cardinal_direction.southeast", value: "Southeast", comment: "Southeast Direction")
        case .s: return OBALoc("formatters.cardinal_direction.south", value: "South", comment: "South Direction")
        case .sw: return OBALoc("formatters.cardinal_direction.southwest", value: "Southwest", comment: "Southwest Direction")
        case .w: return OBALoc("formatters.cardinal_direction.west", value: "West", comment: "West Direction")
        case .nw: return OBALoc("formatters.cardinal_direction.northwest", value: "Northwest", comment: "Northwest Direction")
        case .unknown: return nil
        }
    }

    /// Provides an abbreviation of the cardinal direction that is passed in. For example, `.n` returns `"N"`.
    /// - Parameter direction: The direction enum value.
    /// - Returns: A localized string representing the direction.
    public class func directionAbbreviation(_ direction: Direction) -> String? {
        switch direction {
        case .n: return OBALoc("formatters.cardinal_direction_abbrev.north", value: "N", comment: "Abbreviation for North")
        case .ne: return OBALoc("formatters.cardinal_direction_abbrev.northeast", value: "NE", comment: "Abbreviation for Northeast")
        case .e: return OBALoc("formatters.cardinal_direction_abbrev.east", value: "E", comment: "Abbreviation for East")
        case .se: return OBALoc("formatters.cardinal_direction_abbrev.southeast", value: "SE", comment: "Abbreviation for Southeast")
        case .s: return OBALoc("formatters.cardinal_direction_abbrev.south", value: "S", comment: "Abbreviation for South")
        case .sw: return OBALoc("formatters.cardinal_direction_abbrev.southwest", value: "SW", comment: "Abbreviation for Southwest")
        case .w: return OBALoc("formatters.cardinal_direction_abbrev.west", value: "W", comment: "Abbreviation for West")
        case .nw: return OBALoc("formatters.cardinal_direction_abbrev.northwest", value: "NW", comment: "Abbreviation for Northwest")
        case .unknown: return nil
        }
    }

    /// Creates a formatted string for a stop's stop ID/code plus direction (if available). e.g. "Stop #1234 — Southbound"
    ///
    /// - Parameter stop: The stop from which a formatted string will be created.
    /// - Returns: The formatted string representing code and direction.
    public class func formattedCodeAndDirection(stop: Stop) -> String {
        let formattedCode = formattedStopCode(stop: stop)

        if let adj = Formatters.adjectiveFormOfCardinalDirection(stop.direction) {
            return "\(formattedCode) — \(adj)"
        }
        else {
            return formattedCode
        }
    }

    /// Creates a formatted string for a stop's ID or code. e.g. "Stop #1234" or "Stop: 'Old Library'"
    ///
    /// - Parameter stop: The stop from which to generate a formatted stop code.
    /// - Returns: The formatted string, suitable for displaying to a user.
    public class func formattedStopCode(stop: Stop) -> String {
        let stopNumberFormat: String
        if stop.code.isNumeric {
            stopNumberFormat = OBALoc("formatters.stop.stop_code_numeric", value: "Stop #%@", comment: "Format string representing a numeric stop number. e.g. Stop #1234")
        }
        else {
            stopNumberFormat = OBALoc("formatters.stop.stop_code_non_numeric", value: "Stop: '%@'", comment: "Format string representing a non-numeric stop number. e.g. Stop: 'Old Library'")
        }

        return String(format: stopNumberFormat, stop.code)
    }

    // MARK: - Routes

    /// Sorted short names (or route-type labels when short names are absent) for display.
    private class func sortedRouteDisplayNames(from routes: [Route]) -> [String] {
        guard routes.count > 0 else { return [] }

        var routeNames = routes
            .map { $0.shortName }
            .filter { !$0.isEmpty && $0.count > 0 } // Some agencies may not provide a shortName (i.e. Washington State Ferries in Puget Sound)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }

        // If we don't have any shortNames (as is the case with WA State Ferries), then use route types instead.
        if routeNames.count == 0 {
            routeNames = routes.map { $0.routeType }.uniqued.compactMap { routeTypeToString($0) }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }

        return routeNames
    }

    /// Compact route list for map pin labels under stop icons.
    ///
    /// For example: "10, 12, 49…" — no "Routes:" prefix, and an explicit U+2026
    /// ellipsis when the list overflows so UIKit truncation doesn't silently drop
    /// the overflow hint (#132, #514). The glyph lives in `OBALoc` so translators
    /// can substitute locale-conventional marks (zh-Hans `……`).
    ///
    /// - Parameter routes: An array of `Route`s from which the string will be generated.
    /// - Parameter limit: The number of route names shown before appending "…".
    /// - Returns: A comma-separated list of route short names, or `nil` when none are available.
    public class func formattedMapRoutes(_ routes: [Route], limit: Int = 3) -> String? {
        guard let label = mapRouteLabel(routes, limit: limit) else {
            return nil
        }

        let names = label.routeNames.joined(separator: ", ")
        guard label.overflowCount > 0 else {
            return names
        }
        let fmt = OBALoc(
            "formatters.map_routes_overflow_fmt",
            value: "%@…",
            comment: "Overflowing map-pin route list. The argument is the visible names; U+2026 marks that more routes exist. e.g. '10, 12, 49…'"
        )
        return String(format: fmt, names)
    }

    /// The route pill for a stop pin on the panel map, e.g. `65 | 75 | 372 | +2`.
    ///
    /// The panel's counterpart to `formattedMapRoutes(_:limit:)`, which the
    /// classic map still uses. The two overflow styles ("…" there, "+N" here)
    /// are deliberate: each map keeps its own look.
    ///
    /// - Parameters:
    ///   - routes: The stop's routes.
    ///   - limit: How many route names to show before counting the rest.
    /// - Returns: The label, or `nil` when the stop has no displayable route names.
    public class func mapRouteLabel(_ routes: [Route], limit: Int = 3) -> MapRouteLabel? {
        let names = sortedRouteDisplayNames(from: routes)
        guard !names.isEmpty, limit > 0 else { return nil }
        let shown = Array(names.prefix(limit))
        return MapRouteLabel(routeNames: shown, overflowCount: names.count - shown.count)
    }

    /// Generates a formatted, human readable list of routes.
    ///
    /// For example: "Routes: 10, 12, 49, + 3 more".
    ///
    /// - Parameter routes: An array of `Route`s from which the string will be generated.
    /// - Parameter limit: The number of `Route`s that be displayed in the returned string. By default, this is `Int.max`.
    /// - Returns: A human-readable list of the passed-in `Route`s.
    public class func formattedRoutes(_ routes: [Route], limit: Int = .max, locale: Locale = .autoupdatingCurrent) -> String? {
        let routeNames = sortedRouteDisplayNames(from: routes)
        guard !routeNames.isEmpty else {
            return nil
        }

        if routeNames.count > limit {
            let fmt = OBALoc("formatters.routes_label_plus_more_fmt", value: "Routes: %@, + %d more", comment: "A format string used to denote the overflowing list of routes served by this stop. e.g. 'Routes: 10, 12, 49, + 3 more")
            // Route short names are identifiers; keep their Latin digits while localizing the overflow count.
            let shortList = isolateBidirectionalSegment(routeNames.prefix(limit).joined(separator: ", "), locale: locale)
            let overflowCount = routeNames.count - limit
            return isolateRTLString(String(format: fmt, locale: formattingLocale(for: locale), shortList, overflowCount), locale: locale)
        }
        else {
            let fmt = OBALoc("formatters.routes_label_fmt", value: "Routes: %@", comment: "A format string used to denote the list of routes served by this stop. e.g. 'Routes: 10, 12, 49'")
            let list = isolateBidirectionalSegment(routeNames.joined(separator: ", "), locale: locale)
            return isolateRTLString(String(format: fmt, locale: formattingLocale(for: locale), list), locale: locale)
        }
    }

    /// Returns a localized, human-readable string representation of the passed-in route type value.
    /// - Parameter routeType: A route type, like train, light rail, or bus.
    public class func routeTypeToString(_ routeType: Route.RouteType) -> String? {
        switch routeType {
        case .lightRail:
            return OBALoc("route_type.light_rail", value: "Light Rail", comment: "Tram, Streetcar, Light rail. Any light rail or street level system within a metropolitan area.")
        case .subway:
            return OBALoc("route_type.subway", value: "Subway", comment: "Subway, Metro. Any underground rail system within a metropolitan area.")
        case .rail:
            return OBALoc("route_type.rail", value: "Rail", comment: "Rail. Used for intercity or long-distance travel.")
        case .bus:
            return OBALoc("route_type.bus", value: "Bus", comment: "Bus. Used for short- and long-distance bus routes.")
        case .ferry:
            return OBALoc("route_type.ferry", value: "Ferry", comment: "Ferry. Used for short- and long-distance boat service.")
        case .cableCar:
            return OBALoc("route_type.cable_car", value: "Cable Car", comment: "Cable car. Used for street-level cable cars where the cable runs beneath the car.")
        case .gondola:
            return OBALoc("route_type.gondola", value: "Gondola", comment: "Gondola, Suspended cable car. Typically used for aerial cable cars where the car is suspended from the cable.")
        case .funicular:
            return OBALoc("route_type.funicular", value: "Funicular", comment: "Funicular. Any rail system designed for steep inclines.")
        case .trolleybus:
            return OBALoc("route_type.trolleybus", value: "Trolleybus", comment: "Electric bus powered from overhead wires.")
        case .monorail:
            return OBALoc("route_type.monorail", value: "Monorail", comment: "Train that runs on a single rail or beam.")
        default:
            return nil
        }
    }

    /// Generates an alphabetical-ordered, formatted, human readable unique list of agencies.
    ///
    /// For example: "Community Transit, Sound Transit".
    ///
    /// - Parameter routes: An array of `Route`s from which the string will be generated.
    /// - Returns: A human-readable list of the passed-in `Route`s.
    public class func formattedAgenciesForRoutes(_ routes: [Route]) -> String {
        return routes
            // `Route.agency` is an implicitly-unwrapped optional resolved by
            // `HasReferences`; a route whose agency reference is missing simply
            // contributes no agency name.
            .compactMap { $0.agency?.name }
            .uniqued
            .sorted()
            .joined(separator: ", ")
    }

    /// Returns an adjective form of the passed-in cardinal direction. For example `n` -> `Northbound`
    ///
    /// - Parameter direction: The cardinal direction
    /// - Returns: An adjective form of that direction
    public class func adjectiveFormOfCardinalDirection(_ direction: Direction) -> String? {
        switch direction {
        case .n: return OBALoc("formatters.cardinal_adjective.north", value: "Northbound", comment: "Headed in a northern direction")
        case .ne: return OBALoc("formatters.cardinal_adjective.northeast", value: "NE bound", comment: "Headed in a northeastern direction")
        case .e: return OBALoc("formatters.cardinal_adjective.east", value: "Eastbound", comment: "Headed in an eastern direction")
        case .se: return OBALoc("formatters.cardinal_adjective.southeast", value: "SE bound", comment: "Headed in an southeastern direction")
        case .s: return OBALoc("formatters.cardinal_adjective.south", value: "Southbound", comment: "Headed in a southern direction")
        case .sw: return OBALoc("formatters.cardinal_adjective.southwest", value: "SW bound", comment: "Headed in a southwestern direction")
        case .w: return OBALoc("formatters.cardinal_adjective.west", value: "Westbound", comment: "Headed in a western direction")
        case .nw: return OBALoc("formatters.cardinal_adjective.northwest", value: "NW bound", comment: "Headed in a northwestern direction")
        case .unknown: return nil
        }
    }

    // MARK: - Search

    /// Creates search bar placeholder text for the specified region. e.g. 'Search in Puget Sound'.
    /// - Parameter region: The region that will be specified in the placeholder text.
    public class func searchPlaceholderText(region: Region) -> String {
        let fmt = OBALoc("formatters.search_bar_placeholder_fmt", value: "Search in %@", comment: "Placeholder text for the search bar: 'Search in {REGION NAME}'")
        return String(format: fmt, region.name)
    }
}

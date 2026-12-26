//
//  TripDestinationEntity.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import AppIntents
import CoreLocation
import MapKit
import OBAKitCore

/// Where Plan Trip goes: one of the rider's stops, or a place found by search.
nonisolated enum TripDestination: Sendable, Equatable {
    /// `name` and `coordinate` are nil for a stop the app has no copy of;
    /// `Application` then looks the stop up.
    case stop(regionID: Int, stopID: StopID, name: String?, coordinate: Coordinate?)
    case place(regionID: Int, name: String, coordinate: Coordinate)

    /// `CLLocationCoordinate2D` isn't `Equatable`.
    struct Coordinate: Sendable, Equatable {
        let latitude: Double
        let longitude: Double

        var clCoordinate: CLLocationCoordinate2D {
            CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        }
    }

    var regionID: Int {
        switch self {
        case .stop(let regionID, _, _, _), .place(let regionID, _, _):
            return regionID
        }
    }

    /// For logs. A place stays unnamed there: it's what the rider searched for.
    var logDescription: String {
        switch self {
        case .stop(_, let stopID, _, _): return "stop \(stopID)"
        case .place: return "a place"
        }
    }
}

/// A trip destination, as Shortcuts and Siri see it: a bookmarked or recent
/// stop, or a place.
///
/// App Entity types are extracted off the main actor; OBAKit defaults to `@MainActor`.
/// Strings come from `AppIntents.strings`; see `TrackBookmarkIntent` for why.
nonisolated public struct TripDestinationEntity: AppEntity {
    public static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("trip_destination_entity.type_name", defaultValue: "Destination", table: "AppIntents")
    )
    public static let defaultQuery = TripDestinationEntityQuery()

    let destination: TripDestination
    /// A bookmarked stop's bookmark name, which is what riders say; otherwise
    /// the stop's or place's name.
    let title: String
    let subtitle: String?
    /// Matched by search, with `title`. Nil for a place.
    let stopName: String?
    let stopCode: String?

    public var id: String {
        TripDestinationMapping.identifier(for: destination)
    }

    public var displayRepresentation: DisplayRepresentation {
        let symbol: String
        switch destination {
        case .stop: symbol = "signpost.right"
        case .place: symbol = "mappin"
        }
        return DisplayRepresentation(
            title: "\(title)",
            subtitle: subtitle.map { "\($0)" },
            image: DisplayRepresentation.Image(systemName: symbol)
        )
    }
}

/// Reads bookmarks, recent stops and the region from the app-group suite, as
/// `StopEntityQuery` does, never `Application`. Search adds places, found with
/// MapKit inside the current region.
nonisolated public struct TripDestinationEntityQuery: EntityStringQuery {
    private let userDefaultsProvider: @Sendable () -> UserDefaults?
    private let placeSearch: any TripPlaceSearching

    public init() {
        self.userDefaultsProvider = Self.appGroupDefaults
        self.placeSearch = MapKitTripPlaceSearch()
    }

    init(userDefaultsProvider: @escaping @Sendable () -> UserDefaults?, placeSearch: any TripPlaceSearching) {
        self.userDefaultsProvider = userDefaultsProvider
        self.placeSearch = placeSearch
    }

    public func entities(for identifiers: [TripDestinationEntity.ID]) async throws -> [TripDestinationEntity] {
        guard let defaults = userDefaultsProvider() else { return [] }
        let store = UserDefaultsStore(userDefaults: defaults)
        return TripDestinationMapping.entities(forIdentifiers: identifiers, bookmarks: store.bookmarks, recentStops: store.recentStops)
    }

    /// Without these the Shortcuts picker is empty, and Siri has no stop names
    /// for the "Plan a trip to …" phrase.
    public func suggestedEntities() async throws -> [TripDestinationEntity] {
        guard let defaults = userDefaultsProvider() else { return [] }
        return suggested(defaults)
    }

    /// The rider's stops that match, then places that do.
    public func entities(matching string: String) async throws -> [TripDestinationEntity] {
        guard let defaults = userDefaultsProvider() else { return [] }
        let stops = TripDestinationMapping.matching(string, in: suggested(defaults))

        let query = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= TripDestinationMapping.minimumPlaceQueryLength else { return stops }
        guard let region = ResolvedRegionStore(userDefaults: defaults).region() else {
            Logger.warn("Plan Trip destination search: no current region; searching stops only.")
            return stops
        }

        do {
            let searchRegion = MKCoordinateRegion(LaunchMapCamera.safeSearchRect(for: region))
            let found = try await placeSearch.places(matching: query, near: searchRegion)
            return stops + TripDestinationMapping.places(found, in: region)
        } catch {
            // Each keystroke cancels the last search; that isn't a failure.
            if !(error is CancellationError), !Task.isCancelled {
                Logger.error("Plan Trip destination search: place search failed; offering stops only: \(error)")
            }
            return stops
        }
    }

    private func suggested(_ defaults: UserDefaults) -> [TripDestinationEntity] {
        let store = UserDefaultsStore(userDefaults: defaults)
        let regionID = defaults.object(forKey: RegionsService.currentRegionIdentifierUserDefaultsKey) as? Int
        return TripDestinationMapping.suggested(bookmarks: store.bookmarks, recentStops: store.recentStops, regionID: regionID)
    }

    private static func appGroupDefaults() -> UserDefaults? {
        guard let suite = Bundle.main.appGroup,
              let defaults = UserDefaults(suiteName: suite) else {
            Logger.error("Trip destination query: app group UserDefaults unavailable; offering no destinations.")
            return nil
        }
        return defaults
    }
}

/// The destination entity's rules, as pure functions so they can be tested
/// without the app-group suite or MapKit.
nonisolated enum TripDestinationMapping {
    /// The shortest query that searches places, as the app's own search does.
    static let minimumPlaceQueryLength = 2

    /// At most this many places, after the rider's stops.
    static let placeResultLimit = 10

    private static let stopPrefix = "stop_"
    private static let placePrefix = "place_"

    /// The entity's id. Saved shortcuts store it, and it decodes on its own,
    /// so changing it orphans them.
    ///
    /// - A stop: `stop_` and the stop entity's id, `stop_region_1_stop_1_75403`.
    /// - A place: `place_<region>_<latitude>_<longitude>_<name>`, the name
    ///   percent-encoded so it holds no `_`.
    static func identifier(for destination: TripDestination) -> String {
        switch destination {
        case .stop(let regionID, let stopID, _, _):
            return stopPrefix + StopEntityMapping.identifier(regionID: regionID, stopID: stopID)
        case .place(let regionID, let name, let coordinate):
            let encodedName = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
            let latitude = String(format: "%.6f", coordinate.latitude)
            let longitude = String(format: "%.6f", coordinate.longitude)
            return placePrefix + "\(regionID)_\(latitude)_\(longitude)_\(encodedName)"
        }
    }

    /// A place, decoded from its id alone. Nil for a stop's id, or one that doesn't parse.
    static func place(fromIdentifier identifier: String) -> TripDestination? {
        guard identifier.hasPrefix(placePrefix) else { return nil }
        let parts = identifier.dropFirst(placePrefix.count).split(separator: "_", maxSplits: 3, omittingEmptySubsequences: false)
        guard parts.count == 4,
              let regionID = Int(parts[0]),
              let latitude = Double(parts[1]),
              let longitude = Double(parts[2]),
              let name = String(parts[3]).removingPercentEncoding, !name.isEmpty,
              LaunchMapCamera.isValidCoordinate(CLLocationCoordinate2D(latitude: latitude, longitude: longitude)) else {
            return nil
        }
        return .place(regionID: regionID, name: name, coordinate: .init(latitude: latitude, longitude: longitude))
    }

    /// The stop entity id inside a stop's id. Nil for a place's id.
    static func stopEntityIdentifier(fromIdentifier identifier: String) -> String? {
        guard identifier.hasPrefix(stopPrefix) else { return nil }
        return String(identifier.dropFirst(stopPrefix.count))
    }

    /// Titled with the stop's bookmark name, when it has one that differs from
    /// the stop's name. The planner shows the stop's own title either way, as
    /// Directions to Here does.
    static func entity(for stop: Stop, regionID: Int, bookmarkName: String?) -> TripDestinationEntity {
        let coordinate = stop.location.coordinate
        let destination = TripDestination.stop(
            regionID: regionID,
            stopID: stop.id,
            name: Formatters.formattedTitle(stop: stop),
            coordinate: .init(latitude: coordinate.latitude, longitude: coordinate.longitude)
        )
        let stopEntity = StopEntityMapping.entity(for: stop, regionID: regionID)

        if let bookmarkName, !bookmarkName.isEmpty, bookmarkName != stop.name {
            return TripDestinationEntity(destination: destination, title: bookmarkName, subtitle: stop.name, stopName: stop.name, stopCode: stopEntity.code)
        }
        return TripDestinationEntity(destination: destination, title: stop.name, subtitle: stopEntity.subtitle, stopName: stop.name, stopCode: stopEntity.code)
    }

    /// Bookmarked stops in store order, then recent ones, each stop once, from
    /// `regionID` only, as Open Stop offers them. A trip bookmark contributes
    /// its stop, titled with the stop's name: its own name is a route's.
    static func suggested(bookmarks: [Bookmark], recentStops: [Stop], regionID: Int?) -> [TripDestinationEntity] {
        guard let regionID else { return [] }
        let byTier = StopEntityMapping.stopTiers(bookmarks: bookmarks, recentStops: recentStops, regionID: regionID)
        return (byTier.bookmarked + byTier.recent).map { stop in
            entity(for: stop, regionID: regionID, bookmarkName: bookmarkName(regionID: regionID, stopID: stop.id, bookmarks: bookmarks))
        }
    }

    /// Decodes each id. A stop is looked up among every bookmark and recent
    /// stop, in any region, so `Application` can say why one from another
    /// region won't open; one the app has no copy of still resolves, titled
    /// with its stop id. An id that doesn't parse is dropped.
    static func entities(forIdentifiers identifiers: [String], bookmarks: [Bookmark], recentStops: [Stop]) -> [TripDestinationEntity] {
        identifiers.compactMap { identifier in
            if let place = place(fromIdentifier: identifier), case .place(_, let name, _) = place {
                return TripDestinationEntity(destination: place, title: name, subtitle: nil, stopName: nil, stopCode: nil)
            }

            guard let stopEntityID = stopEntityIdentifier(fromIdentifier: identifier),
                  let stopDestination = StopEntityMapping.destination(fromIdentifier: stopEntityID),
                  let regionID = stopDestination.regionID else {
                Logger.warn("Trip destination id \(identifier) doesn't name a stop or a place; dropping it.")
                return nil
            }

            let stopID = stopDestination.stopID
            if let stored = StopEntityMapping.storedStop(regionID: regionID, stopID: stopID, bookmarks: bookmarks, recentStops: recentStops) {
                return entity(for: stored, regionID: regionID, bookmarkName: bookmarkName(regionID: regionID, stopID: stopID, bookmarks: bookmarks))
            }
            return TripDestinationEntity(
                destination: .stop(regionID: regionID, stopID: stopID, name: nil, coordinate: nil),
                title: StopEntityMapping.fallbackTitle(stopID: stopID),
                subtitle: nil,
                stopName: nil,
                stopCode: nil
            )
        }
    }

    /// A bookmark name or stop name matches anywhere, ignoring case and
    /// diacritics; a code matches from its start, as Open Stop's search does.
    static func matching(_ query: String, in entities: [TripDestinationEntity]) -> [TripDestinationEntity] {
        let hits = entities.filter { entity in
            if entity.title.localizedStandardContains(query) {
                return true
            }
            if let stopName = entity.stopName, stopName.localizedStandardContains(query) {
                return true
            }
            if let code = entity.stopCode, code.range(of: query, options: [.anchored, .caseInsensitive]) != nil {
                return true
            }
            return false
        }
        return Array(hits.prefix(StopEntityMapping.searchResultLimit))
    }

    /// The places inside `region`, as the app's own search keeps them: a
    /// region without usable bounds keeps everything.
    static func places(_ found: [TripPlace], in region: Region) -> [TripDestinationEntity] {
        let inside = LaunchMapCamera.isValidRegion(region)
            ? found.filter { region.contains(location: CLLocation(latitude: $0.latitude, longitude: $0.longitude)) }
            : found
        var results: [TripDestinationEntity] = []
        var identifiers: Set<String> = []
        for place in inside {
            let entity = TripDestinationEntity(
                destination: .place(regionID: region.regionIdentifier, name: place.name, coordinate: .init(latitude: place.latitude, longitude: place.longitude)),
                title: place.name,
                subtitle: place.address,
                stopName: nil,
                stopCode: nil
            )
            if identifiers.insert(entity.id).inserted {
                results.append(entity)
                if results.count == placeResultLimit { break }
            }
        }
        return results
    }

    /// A stop bookmark's name. A trip bookmark's name is a route's, so it isn't one.
    private static func bookmarkName(regionID: Int, stopID: StopID, bookmarks: [Bookmark]) -> String? {
        bookmarks.first { !$0.isTripBookmark && $0.regionIdentifier == regionID && $0.stopID == stopID }?.name
    }
}

// MARK: - Place search

/// A place a search found.
nonisolated struct TripPlace: Sendable, Equatable {
    let name: String
    let address: String?
    let latitude: Double
    let longitude: Double
}

/// Finds places by name. MapKit in the app; a fake in tests.
nonisolated protocol TripPlaceSearching: Sendable {
    func places(matching query: String, near searchRegion: MKCoordinateRegion) async throws -> [TripPlace]
}

/// `MKLocalSearch`, as the app's own search uses it.
nonisolated struct MapKitTripPlaceSearch: TripPlaceSearching {
    func places(matching query: String, near searchRegion: MKCoordinateRegion) async throws -> [TripPlace] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.region = searchRegion
        let response = try await MKLocalSearch(request: request).start()
        return response.mapItems.compactMap { item in
            guard let name = item.name, let location = item.placemark.location else { return nil }
            return TripPlace(name: name, address: item.placemark.title, latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
        }
    }
}

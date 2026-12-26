//
//  WatchRecentStops.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import Observation

/// A stop the rider opened on the watch, kept so Search can open it again.
///
/// It keeps only what the stop screen reads, the way ``WatchBookmark`` does,
/// so a change to `Stop`'s own coding can't make the list unreadable.
public struct WatchRecentStop: Codable, Sendable, Equatable, Identifiable {
    public let regionIdentifier: Int
    public let stopID: StopID
    public let name: String
    /// The rider-facing stop code; empty when the stop came from a bookmark,
    /// which doesn't carry one.
    public let code: String
    public let direction: String?
    public let latitude: Double
    public let longitude: Double
    public let wheelchairBoarding: WheelchairBoarding?

    public var id: StopID { stopID }

    public init(
        regionIdentifier: Int,
        stopID: StopID,
        name: String,
        code: String,
        direction: String?,
        latitude: Double,
        longitude: Double,
        wheelchairBoarding: WheelchairBoarding? = nil
    ) {
        self.regionIdentifier = regionIdentifier
        self.stopID = stopID
        self.name = name
        self.code = code
        self.direction = direction
        self.latitude = latitude
        self.longitude = longitude
        self.wheelchairBoarding = wheelchairBoarding
    }

    /// The stop for the stop screen, built the way `Stop(watchBookmark:)` builds one.
    public var stop: Stop {
        Stop(
            id: stopID,
            name: name,
            code: code,
            direction: direction,
            location: CLLocation(latitude: latitude, longitude: longitude),
            regionIdentifier: regionIdentifier,
            wheelchairBoarding: wheelchairBoarding ?? .unknown
        )
    }
}

/// The stops the rider opened on the watch, per region and newest first, for
/// the Search tab.
///
/// A stop is recorded once its stop screen has an answer from the server, so
/// a stop that never loaded isn't offered again. Stops bookmarked as stops in
/// their region are left out: Bookmarks already lists them. Every call names
/// its region, so a write never lands in another region's list.
@MainActor
@Observable
public final class WatchRecentStopsStore {
    /// Holds a JSON array of ``WatchRecentStop``, newest first within each region.
    public nonisolated static let defaultsKey = "OBAWatchRecentStops"
    /// How many of a region's recent stops Search lists.
    public nonisolated static let maxStopsPerRegion = 5
    /// How many the store keeps per region: more than Search lists, so a stop
    /// bookmarked after it was recorded doesn't take one of the listed places.
    nonisolated static let keptStopsPerRegion = 2 * maxStopsPerRegion

    /// Every region's recent stops, newest first within each region.
    public private(set) var recentStops: [WatchRecentStop]

    @ObservationIgnored private let userDefaults: UserDefaults

    public init(userDefaults: UserDefaults) {
        self.userDefaults = userDefaults
        self.recentStops = Self.load(from: userDefaults)
    }

    /// The region's newest recent stops, up to `maxStopsPerRegion`, without
    /// those bookmarked as stops there. Bookmarked stops are left out before
    /// the list is cut, so they don't take its places. None when there is no region.
    public func stops(in regionID: Int?, hiding bookmarks: [WatchBookmark]) -> [WatchRecentStop] {
        guard let regionID else { return [] }
        let listed = recentStops.filter {
            $0.regionIdentifier == regionID && !Self.isStopBookmarked($0.stopID, in: regionID, bookmarks: bookmarks)
        }
        return Array(listed.prefix(Self.maxStopsPerRegion))
    }

    /// Records the stop a stop screen shows, once that screen has an answer
    /// from the server.
    ///
    /// - Parameters:
    ///   - phase: the stop screen's phase. Only a fresh `.loaded` and `.empty`
    ///     record; a stop that is loading, offline, or failed may not exist.
    ///   - openedInRegion: the region when the screen opened. A screen left
    ///     over from another region polls the new region's server, so its
    ///     answer says nothing about this stop.
    ///   - currentRegion: the region now.
    ///   - bookmarks: a stop bookmarked as a stop in the region isn't recorded.
    /// - Returns: whether the stop screen is done recording: true once the
    ///   stop is recorded or is bookmarked, false while it should keep asking.
    @discardableResult
    public func record(
        _ stop: Stop,
        after phase: StopArrivalsModel.Phase,
        openedInRegion: Int?,
        currentRegion: Int?,
        bookmarks: [WatchBookmark]
    ) -> Bool {
        guard Self.isServerAnswer(phase), let regionID = openedInRegion, regionID == currentRegion else {
            return false
        }
        guard !Self.isStopBookmarked(stop.id, in: regionID, bookmarks: bookmarks) else {
            return true
        }

        let previous = recentStops.first { $0.regionIdentifier == regionID && $0.stopID == stop.id }
        let recent = WatchRecentStop(
            regionIdentifier: regionID,
            stopID: stop.id,
            name: stop.name,
            // A stop opened from a bookmark has no code; keep the one a search
            // or Nearby visit already found.
            code: stop.code.isEmpty ? (previous?.code ?? "") : stop.code,
            direction: stop.direction.canonicalAbbreviation,
            latitude: stop.location.coordinate.latitude,
            longitude: stop.location.coordinate.longitude,
            wheelchairBoarding: stop.wheelchairBoarding == .unknown ? nil : stop.wheelchairBoarding
        )

        var regionStops = recentStops.filter { $0.regionIdentifier == regionID && $0.stopID != stop.id }
        regionStops.insert(recent, at: 0)
        let otherRegions = recentStops.filter { $0.regionIdentifier != regionID }
        recentStops = Array(regionStops.prefix(Self.keptStopsPerRegion)) + otherRegions
        save()
        return true
    }

    /// Removes one stop from the region's recent stops.
    public func remove(stopID: StopID, regionID: Int?) {
        guard let regionID else { return }
        recentStops.removeAll { $0.regionIdentifier == regionID && $0.stopID == stopID }
        save()
    }

    /// Empties the region's recent stops, leaving other regions' alone.
    public func clear(regionID: Int?) {
        guard let regionID else { return }
        recentStops.removeAll { $0.regionIdentifier == regionID }
        save()
    }

    // MARK: - Rules

    /// True when the server answered for the stop: arrivals, or none.
    ///
    /// A stale list isn't an answer: the latest poll failed, and the list is
    /// one kept from an earlier answer. A screen opened in region A whose
    /// first answer came from B's server, while the rider was in B, keeps
    /// that list when the rider returns to A and A's first poll fails. A
    /// fresh list in this region has already recorded the stop, so a stale
    /// one never adds anything.
    static func isServerAnswer(_ phase: StopArrivalsModel.Phase) -> Bool {
        switch phase {
        case .loaded(_, _, let stale):
            !stale
        case .empty:
            true
        case .loading, .offline, .failed:
            false
        }
    }

    /// Trip bookmarks don't count: they show one route at the stop, not the stop.
    nonisolated static func isStopBookmarked(_ stopID: StopID, in regionID: Int, bookmarks: [WatchBookmark]) -> Bool {
        bookmarks.contains {
            !$0.isTripBookmark && $0.stopID == stopID && Int($0.regionIdentifier) == regionID
        }
    }

    // MARK: - Storage

    private func save() {
        guard !recentStops.isEmpty else {
            userDefaults.removeObject(forKey: Self.defaultsKey)
            return
        }
        do {
            userDefaults.set(try JSONEncoder().encode(recentStops), forKey: Self.defaultsKey)
        } catch {
            Logger.error("WatchRecentStopsStore: failed to encode recent stops: \(error.localizedDescription)")
        }
    }

    /// Unreadable data reads as no recent stops and is replaced on the next write.
    private nonisolated static func load(from userDefaults: UserDefaults) -> [WatchRecentStop] {
        guard let data = userDefaults.data(forKey: defaultsKey) else { return [] }
        do {
            return try JSONDecoder().decode([WatchRecentStop].self, from: data)
        } catch {
            Logger.error("WatchRecentStopsStore: discarding unreadable recent stops: \(error.localizedDescription)")
            return []
        }
    }
}

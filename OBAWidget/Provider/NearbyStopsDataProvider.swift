//
//  NearbyStopsDataProvider.swift
//  OBAWidget
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import OBAKitCore

/// Loads the stops near the rider and their departures for the nearby stops
/// widget.
///
/// Like `WidgetDataProvider`, it builds no `CoreApplication`: the region and
/// the client ID come from the app-group suite. The rider's coordinate goes to
/// the region's server, to find the stops, and nowhere else: it is neither
/// saved nor logged.
@MainActor
final class NearbyStopsDataProvider {
    static let shared = NearbyStopsDataProvider()

    private let userDefaults = UserDefaults(suiteName: Bundle.main.appGroup!)!

    let formatters = Formatters(
        locale: Locale.autoupdatingCurrent,
        calendar: Calendar.autoupdatingCurrent,
        themeColors: ThemeColors.shared
    )

    func load() async -> NearbyStopsWidgetState {
        let regionStore = ResolvedRegionStore(userDefaults: userDefaults)
        guard let region = regionStore.region(bundledRegionsFilePath: Bundle.main.path(forResource: "regions", ofType: "json")) else {
            return .noRegion
        }

        let reader = WidgetLocationReader()
        let isAuthorized = reader.isAuthorizedForWidgetUpdates
        let fix = isAuthorized ? await reader.location() : nil
        let saved = NearbyStopsWidgetSavedStops.load(from: userDefaults)
        let choice = NearbyStopsWidgetLocation.choose(isAuthorized: isAuthorized, fix: fix, saved: saved, region: region, now: Date())

        guard let apiKey = Bundle.main.restServerAPIKey else {
            Logger.error("Nearby stops widget: no REST API key in the extension's Info.plist.")
            return .failed
        }
        let service = RESTAPIService.standalone(
            region: region,
            apiKey: apiKey,
            appVersion: Bundle.main.appVersion,
            uuid: UserUUID.value(in: userDefaults)
        )

        let stops: NearbyStopsWidgetSavedStops
        switch choice {
        case .notAllowed:
            return .locationNotAllowed
        case .outsideRegion:
            return .outsideRegion(regionName: region.name)
        case .noLocation:
            return .noLocation
        case .saved(let saved):
            stops = saved
        case .fix(let fix):
            do {
                let found = try await NearbyStopsLoader(limit: NearbyDepartures.stopLimit)
                    .stops(near: fix.coordinate, using: service)
                stops = NearbyStopsWidgetSavedStops(
                    regionID: region.regionIdentifier,
                    stops: found.map(NearbyStopsWidgetStop.init(stop:)),
                    locatedAt: fix.timestamp
                )
                stops.save(to: userDefaults)
            } catch {
                // The error's text could carry the request's URL, and so the coordinate.
                Logger.error("Nearby stops widget: stops failed: \(ErrorClassifier.category(for: error))")
                // Offline, the stops saved last, as a reload without a location would show them.
                guard case .saved(let saved) = NearbyStopsWidgetLocation.choose(isAuthorized: true, fix: nil, saved: saved, region: region, now: Date()) else {
                    return .failed
                }
                stops = saved
            }
        }

        return await departures(at: stops, isApproximate: reader.isApproximate, using: service)
    }

    /// The arrivals of `stops`, live, or saved when the server can't be reached.
    private func departures(
        at stops: NearbyStopsWidgetSavedStops,
        isApproximate: Bool,
        using service: RESTAPIService
    ) async -> NearbyStopsWidgetState {
        // 90 minutes, as the bookmarks widget asks: entries run up to 30 minutes
        // past the fetch, and each still knows the hour that "no departures in
        // the next 60 min" claims.
        let loader = BookmarkArrivalsLoader(minutesAfter: 90, savedArrivals: .appDefault, savesTimetables: false)
        var arrivals = [StopID: [ArrivalDeparture]]()
        var savedAt: Date?
        for await (stopID, result) in loader.arrivals(for: stops.stops.map { BookmarkArrivalsRequest(stopID: $0.id) }, using: service) {
            switch result {
            case .success(let loaded):
                arrivals[stopID] = loaded
            case .failure(let fallback as SavedArrivalsFallback):
                arrivals[stopID] = fallback.arrivals
                savedAt = min(savedAt ?? fallback.savedAt, fallback.savedAt)
            case .failure(let error):
                Logger.error("Nearby stops widget: arrivals for stop \(stopID) failed: \(error.localizedDescription)")
            }
        }

        if arrivals.isEmpty, !stops.stops.isEmpty {
            return .failed
        }
        return .loaded(NearbyStopsWidgetData(
            regionID: stops.regionID,
            stops: stops.stops,
            arrivals: arrivals,
            loadedAt: Date(),
            savedAt: savedAt,
            locatedAt: stops.locatedAt,
            isApproximate: isApproximate
        ))
    }
}

/// One location for one timeline reload.
///
/// WidgetKit lets a widget find the rider only for a short while after it was
/// on screen, so most reloads get none. Then this hands back what Core Location
/// last had, or nil, and `NearbyStopsWidgetLocation` decides whether it is
/// recent enough.
@MainActor
final class WidgetLocationReader: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLLocation?, Never>?

    /// True with Always, or with When In Use that the rider extended to widgets.
    var isAuthorizedForWidgetUpdates: Bool {
        manager.isAuthorizedForWidgetUpdates
    }

    /// True while the rider has Precise Location off.
    var isApproximate: Bool {
        manager.accuracyAuthorization == .reducedAccuracy
    }

    func location(timeout: Duration = .seconds(10)) async -> CLLocation? {
        // A fix this recent is as good as a new one, and costs nothing.
        if let cached = manager.location, cached.timestamp.timeIntervalSinceNow > -120 {
            return cached
        }

        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            manager.requestLocation()
            Task { [weak self] in
                try? await Task.sleep(for: timeout)
                self?.finish(self?.manager.location)
            }
        }
    }

    private func finish(_ location: CLLocation?) {
        continuation?.resume(returning: location)
        continuation = nil
    }

    // Core Location calls back on the thread that made the manager: the main one.
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let location = locations.last
        MainActor.assumeIsolated { finish(location) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        MainActor.assumeIsolated { finish(self.manager.location) }
    }
}

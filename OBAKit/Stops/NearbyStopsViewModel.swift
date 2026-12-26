//
//  NearbyStopsViewModel.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import CoreLocation
import MapKit
import OBAKitCore

@MainActor
final class NearbyStopsViewModel: ObservableObject {

    @Published private(set) var stops: [Stop] = []
    @Published private(set) var isLoading: Bool = false
    @Published private(set) var operationError: Error?
    @Published private(set) var showsSavedStops = false

    private let coordinate: CLLocationCoordinate2D
    private let apiService: RESTAPIService?
    private let stopCache: StopCacheRepository?
    private let regionName: () -> String?
    private let isCellularDataRestricted: () -> Bool

    convenience init(coordinate: CLLocationCoordinate2D, application: Application) {
        self.init(
            coordinate: coordinate,
            apiService: application.apiService,
            stopCache: application.stopCacheRepository,
            regionName: { [weak application] in application?.currentRegionName },
            isCellularDataRestricted: { [weak application] in application?.isCellularDataRestricted ?? false }
        )
    }

    init(
        coordinate: CLLocationCoordinate2D,
        apiService: RESTAPIService?,
        stopCache: StopCacheRepository? = nil,
        regionName: @escaping () -> String? = { nil },
        isCellularDataRestricted: @escaping () -> Bool = { false }
    ) {
        self.coordinate = coordinate
        self.apiService = apiService
        self.stopCache = stopCache
        self.regionName = regionName
        self.isCellularDataRestricted = isCellularDataRestricted
    }

    /// `operationError` as the rider should read it — classified the same way as
    /// `StopViewModel.operationErrorMessage`, so a raw `URLError` or decoding failure
    /// reads as an explanation rather than a code.
    var operationErrorMessage: String? {
        guard let operationError else { return nil }
        return ErrorClassifier.classify(
            operationError,
            regionName: regionName(),
            isCellularDataRestricted: isCellularDataRestricted()
        ).localizedDescription
    }

    func loadStops() async {
        guard !Task.isCancelled, !isLoading else { return }
        guard let apiService else {
            // Misconfiguration (no API service available, e.g. region not selected). Surface
            // it through the same error channel as a load failure so the screen doesn't
            // sit silently empty with no signal to the user or in the logs.
            operationError = UnstructuredError(OBALoc(
                "nearby_stops_controller.no_api_service_error",
                value: "No transit data service is available. Please choose a region in Settings.",
                comment: "Error shown on the Nearby Stops screen when no API service is configured (e.g. no region selected)."
            ))
            return
        }

        isLoading = true
        operationError = nil

        defer { isLoading = false }

        do {
            let fetchedStops = try await apiService.getStops(coordinate: coordinate).list
            guard !Task.isCancelled else { return }
            stops = fetchedStops
            showsSavedStops = false
            if let stopCache, let regionID = apiService.regionIdentifier, !fetchedStops.isEmpty {
                await Task.detached(priority: .utility) {
                    stopCache.saveStops(fetchedStops, regionId: regionID)
                }.value
            }
        } catch {
            // The task's flag, not the error: a `URLError.cancelled` this task
            // didn't ask for is an ordinary failure. Returning on it would leave
            // Nearby Stops empty with no error or Retry.
            if Task.isCancelled { return }
            if let stopCache, let regionID = apiService.regionIdentifier,
               [.offline, .timeout].contains(ErrorClassifier.category(for: error)) {
                let coordinate = coordinate
                let cached = await Task.detached(priority: .userInitiated) {
                    Self.savedStops(near: coordinate, in: regionID, repository: stopCache)
                }.value
                guard !Task.isCancelled else { return }
                if !cached.isEmpty {
                    stops = cached
                    showsSavedStops = true
                    return
                }
            }
            showsSavedStops = false
            operationError = error
        }
    }

    /// The live endpoint chooses its own defaults. Offline discovery keeps
    /// stops within 500 m and uses only the selected region's data.
    private nonisolated static func savedStops(
        near coordinate: CLLocationCoordinate2D,
        in regionID: RegionIdentifier,
        repository: StopCacheRepository
    ) -> [Stop] {
        guard CLLocationCoordinate2DIsValid(coordinate) else { return [] }
        let radius = 500.0
        let span = MKCoordinateRegion(center: coordinate, latitudinalMeters: radius * 2, longitudinalMeters: radius * 2).span
        let south = max(-90, coordinate.latitude - span.latitudeDelta / 2)
        let north = min(90, coordinate.latitude + span.latitudeDelta / 2)
        let longitudeDelta = min(180, span.longitudeDelta / 2)
        let west = coordinate.longitude - longitudeDelta
        let east = coordinate.longitude + longitudeDelta
        var intervals = [max(-180, west)...min(180, east)]
        if west < -180 {
            intervals.append((west + 360)...180)
        } else if east > 180 {
            intervals.append(-180...(east - 360))
        }

        let origin = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        let candidates = intervals.flatMap { interval in
            repository.stopsInRegion(
                minLat: south, maxLat: north,
                minLon: interval.lowerBound, maxLon: interval.upperBound,
                regionId: regionID, limit: 100
            )
        }
        var seen: Set<StopID> = []
        return candidates.filter { seen.insert($0.id).inserted && $0.location.distance(from: origin) <= radius }
    }
}

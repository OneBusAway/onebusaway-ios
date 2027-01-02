//
//  VehiclesViewModel.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import MapKit
import Observation
import SwiftUI
import OBAKitCore
import SwiftProtobuf

/// View model that manages vehicle positions state and auto-refresh
///
/// Subclasses `NSObject` to conform to `RegionsServiceDelegate`: a region change
/// has to clear the previous region's agency IDs as soon as it lands, not at
/// the next 30-second refresh.
@Observable
@MainActor
final class VehiclesViewModel: NSObject, RegionsServiceDelegate {

    // MARK: - Observed Properties

    var vehicles: [RealtimeVehicle] = []
    var feedStatuses: [AgencyFeedStatus] = []
    var isLoading: Bool = false
    var error: Error?
    var lastUpdated: Date?
    var cameraPosition: MapCameraPosition = .automatic

    // MARK: - Agency Filter Properties

    /// Total number of agencies available
    var totalAgencyCount: Int {
        feedStatuses.count
    }

    /// Number of enabled agencies
    var enabledAgencyCount: Int {
        feedStatuses.filter { isAgencyEnabled($0.id) }.count
    }

    /// Whether all agencies are currently enabled
    var allAgenciesEnabled: Bool {
        _ = agencyFilterRevision
        guard !allAgencyIDs.isEmpty else {
            return application.userDataStore.disabledVehicleFeedAgencyIDs.isEmpty
        }
        return allAgencyIDs.allSatisfy { isAgencyEnabled($0) }
    }

    /// Whether the agencies-with-coverage fetch for the current region has
    /// completed. False until the first fetch lands — and false again after a
    /// region change until the new region's fetch lands. The bulk toggle must
    /// not run while this is false: with no loaded IDs it would act on the
    /// wrong (empty, or previous region's) set.
    var hasLoadedAgencies: Bool {
        !allAgencyIDs.isEmpty
    }

    // MARK: - Internal Properties

    @ObservationIgnored let application: Application

    // MARK: - Private Properties

    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var scheduledFilterRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var pendingFilterRefresh = false
    private var allAgencyIDs: [String] = []
    /// Bumped when agency filter preferences change in `UserDataStore` so views
    /// reading `isAgencyEnabled(_:)`, `enabledAgencyCount`, or `allAgenciesEnabled`
    /// redraw immediately without notifying unrelated map/vehicle observers.
    private var agencyFilterRevision: UInt64 = 0

    /// Auto-refresh interval in seconds
    @ObservationIgnored private let refreshInterval: TimeInterval = 30

    // MARK: - Initialization

    init(application: Application) {
        self.application = application
        super.init()
        application.regionsService.addDelegate(self)
    }

    isolated deinit {
        application.regionsService.removeDelegate(self)
        refreshTask?.cancel()
        scheduledFilterRefreshTask?.cancel()
    }

    // MARK: - Public Methods

    /// Fetches vehicle positions for all agencies in the current region
    func fetchVehicles() async {
        guard
            application.apiService != nil,
            application.currentRegion?.OBABaseURL != nil
        else {
            pendingFilterRefresh = false
            return
        }

        guard !isLoading else { return }

        isLoading = true
        defer { isLoading = false }

        repeat {
            guard
                let apiService = application.apiService,
                let baseURL = application.currentRegion?.OBABaseURL
            else {
                pendingFilterRefresh = false
                break
            }

            pendingFilterRefresh = false
            if error != nil {
                error = nil
            }
            await performVehicleFetch(apiService: apiService, baseURL: baseURL)
        } while pendingFilterRefresh && !Task.isCancelled
    }

    private func performVehicleFetch(apiService: RESTAPIService, baseURL: URL) async {
        // The region can change while this fetch is in flight. The region-change
        // handler clears the previous region's IDs when that happens; don't let
        // this stale fetch put them back.
        let fetchRegionID = application.currentRegion?.regionIdentifier
        do {
            let agencies = try await apiService.getAgenciesWithCoverage().list
            guard !Task.isCancelled, fetchRegionID == application.currentRegion?.regionIdentifier else { return }
            self.allAgencyIDs = agencies.map { $0.agencyID }

            let (allVehicles, allStatuses) = await fetchAgencyFeeds(
                for: agencies,
                baseURL: baseURL,
                dataLoader: apiService.dataLoader
            )

            guard !Task.isCancelled, fetchRegionID == application.currentRegion?.regionIdentifier else { return }
            withAnimation(.easeInOut(duration: 0.5)) {
                self.vehicles = allVehicles
            }
            self.feedStatuses = allStatuses.sorted { $0.agencyName < $1.agencyName }
            self.lastUpdated = Date()
        } catch {
            guard !Task.isCancelled, !error.isCancellation else { return }
            guard fetchRegionID == application.currentRegion?.regionIdentifier else { return }
            self.error = error
        }
    }

    private func fetchAgencyFeeds(
        for agencies: [AgencyWithCoverage],
        baseURL: URL,
        dataLoader: URLDataLoader
    ) async -> ([RealtimeVehicle], [AgencyFeedStatus]) {
        typealias FetchResult = (vehicles: [RealtimeVehicle], status: AgencyFeedStatus)
        var allStatuses: [AgencyFeedStatus] = []

        let results = await withTaskGroup(of: FetchResult?.self) { group -> [FetchResult] in
            for agencyWithCoverage in agencies {
                let agencyID = agencyWithCoverage.agencyID
                let agencyName = agencyWithCoverage.agency?.name ?? "Unknown"

                if isAgencyEnabled(agencyID) {
                    // Fetch vehicles for enabled agencies
                    group.addTask {
                        await self.fetchVehiclesForAgency(
                            agencyID,
                            agencyName: agencyName,
                            agency: agencyWithCoverage.agency,
                            baseURL: baseURL,
                            dataLoader: dataLoader
                        )
                    }
                } else {
                    // Create a skipped status for disabled agencies (no network call)
                    var status = AgencyFeedStatus(id: agencyID, agencyName: agencyName)
                    status.isSkipped = true
                    allStatuses.append(status)
                }
            }

            var results: [FetchResult] = []
            for await result in group {
                if let result {
                    results.append(result)
                }
            }
            return results
        }

        let allVehicles = results.flatMap { $0.vehicles }
        allStatuses.append(contentsOf: results.map { $0.status })
        return (allVehicles, allStatuses)
    }

    /// Starts automatic refresh of vehicle positions
    func startAutoRefresh() {
        stopAutoRefresh()

        let interval = refreshInterval
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.fetchVehicles()
                guard !Task.isCancelled, self != nil else { return }
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    /// Stops automatic refresh
    func stopAutoRefresh() {
        refreshTask?.cancel()
        refreshTask = nil
    }

    /// Manually triggers a refresh
    func refresh() async {
        await fetchVehicles()
    }

    /// Centers the map on the user's current location
    func centerOnUserLocation() {
        cameraPosition = .userLocation(fallback: .automatic)
    }

    // MARK: - Agency Filter Methods

    /// Returns whether the specified agency is enabled for vehicle display
    func isAgencyEnabled(_ agencyID: String) -> Bool {
        _ = agencyFilterRevision
        return application.userDataStore.isAgencyEnabledForVehicleFeed(agencyID: agencyID)
    }

    /// Sets whether the specified agency is enabled for vehicle display
    func setAgencyEnabled(_ enabled: Bool, agencyID: String) {
        application.userDataStore.setAgencyEnabledForVehicleFeed(enabled, agencyID: agencyID)
        agencyFilterRevision &+= 1
        scheduleFilterRefresh()
    }

    /// Toggles all agencies on or off. A no-op until the current region's
    /// agencies have loaded: with an empty agency list the toggle would hand
    /// an empty set to the store and wipe every region's choices.
    func toggleAllAgencies() {
        guard hasLoadedAgencies else { return }
        let newState = !allAgenciesEnabled
        application.userDataStore.setAllAgenciesEnabledForVehicleFeed(newState, agencyIDs: allAgencyIDs)
        agencyFilterRevision &+= 1
        scheduleFilterRefresh()
    }

    // MARK: - RegionsServiceDelegate

    func regionsService(_ service: RegionsService, updatedRegion region: Region) {
        // The previous region's agency IDs are stale the moment the region
        // changes; a bulk toggle before the next fetch completes would act on
        // them. Its vehicles are too: if the refetch fails they would stay on
        // the map. Clear them now and refetch for the new region.
        allAgencyIDs = []
        feedStatuses = []
        vehicles = []
        scheduleFilterRefresh()
    }

    // MARK: - Private Methods

    private func scheduleFilterRefresh() {
        if isLoading {
            pendingFilterRefresh = true
            return
        }

        guard scheduledFilterRefreshTask == nil else {
            return
        }

        scheduledFilterRefreshTask = Task { [weak self] in
            guard let self else { return }
            self.scheduledFilterRefreshTask = nil
            if self.isLoading {
                self.pendingFilterRefresh = true
                return
            }
            await self.fetchVehicles()
        }
    }

    private nonisolated func fetchVehiclesForAgency(
        _ agencyID: String,
        agencyName: String,
        agency: Agency?,
        baseURL: URL,
        dataLoader: URLDataLoader
    ) async -> (vehicles: [RealtimeVehicle], status: AgencyFeedStatus) {
        var status = AgencyFeedStatus(id: agencyID, agencyName: agencyName)

        let apiKey = Bundle.main.restServerAPIKey ?? "org.onebusaway.iphone"
        var urlComponents = URLComponents(url: baseURL.appendingPathComponent("api/gtfs_realtime/vehicle-positions-for-agency/\(agencyID).pb"), resolvingAgainstBaseURL: false)
        urlComponents?.queryItems = [URLQueryItem(name: "key", value: apiKey)]

        guard let url = urlComponents?.url else {
            status.error = .invalidURL
            status.lastFetchedAt = Date()
            return ([], status)
        }

        do {
            let (data, response) = try await dataLoader.data(for: URLRequest(url: url))

            status.dataSize = data.count
            status.lastFetchedAt = Date()

            // Log HTTP response details
            if let httpResponse = response as? HTTPURLResponse {
                status.httpStatusCode = httpResponse.statusCode

                if httpResponse.statusCode != 200 {
                    status.error = .httpError(httpResponse.statusCode)
                    return ([], status)
                }
            }

            let message: TransitRealtime_FeedMessage
            do {
                message = try GTFSRealtimeFeedParser.standard.parse(data: data)
            } catch GTFSRealtimeError.malformedData(let underlying) {
                status.error = .decodingError(underlying)
                return ([], status)
            } catch {
                status.error = .decodingError(error)
                return ([], status)
            }

            let withPosition = message.entity.filter { $0.hasVehicle && $0.vehicle.hasPosition }

            let vehicles = withPosition.compactMap { RealtimeVehicle(from: $0, agency: agency) }
            status.vehicleCount = vehicles.count
            return (vehicles, status)
        } catch {
            status.lastFetchedAt = Date()
            status.error = .networkError(error)
            return ([], status)
        }
    }
}

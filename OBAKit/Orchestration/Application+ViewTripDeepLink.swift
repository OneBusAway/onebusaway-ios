//
//  Application+ViewTripDeepLink.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OBAKitCore
import UIKit

extension Application {
    /// Routes a `TripURLData` universal link or custom-scheme deep link into the trip view.
    @MainActor
    func openViewTripDeepLink(_ tripData: TripURLData) {
        let deepLink = ArrivalDepartureDeepLink(
            title: "",
            regionID: tripData.regionID,
            stopID: tripData.stopID,
            tripID: tripData.tripID,
            serviceDate: tripData.serviceDate,
            stopSequence: tripData.stopSequence,
            vehicleID: tripData.vehicleID,
            destinationStopID: tripData.destinationStopID
        )
        queueOrOpenTrip(deepLink)
    }

    /// Opens the trip in `deepLink` now, or stashes it until the root UI, the
    /// trip's region, and its API service exist. Does not fetch this trip against
    /// a different region's API.
    func queueOrOpenTrip(_ deepLink: ArrivalDepartureDeepLink) {
        if let current = currentRegion?.regionIdentifier, current != deepLink.regionID {
            Logger.warn("Trip \(deepLink.tripID) belongs to region \(deepLink.regionID) but region \(current) is selected; dropping it.")
            return
        }

        if topViewController != nil, !isOnboardingRoot, currentRegion?.regionIdentifier == deepLink.regionID, let apiService {
            openTrip(deepLink, apiService: apiService)
            return
        }

        pendingTripDeepLink = deepLink
    }

    /// Loads the trip in `deepLink` and pushes it. Needs an API service and a
    /// root UI to push from; `queueOrOpenTrip(_:)` stashes it until both exist.
    @MainActor
    func openTrip(_ deepLink: ArrivalDepartureDeepLink, apiService: RESTAPIService) {
        Task(priority: .userInitiated) { @MainActor in
            let loadingToken = LoadingOverlayPresenter.show()
            defer { LoadingOverlayPresenter.dismiss(token: loadingToken) }

            do {
                guard let trip = try await self.loadTrip(deepLink, apiService: apiService) else { return }
                self.viewRouter.navigate(
                    to: .tripDetails(trip, destinationStopID: deepLink.destinationStopID),
                    popToRootFirst: false
                )
            } catch {
                await self.displayError(error)
            }
        }
    }

    /// The trip in `deepLink`, from the current region's server. `nil` without
    /// an API service, or when the rider switched regions while it loaded: a
    /// trip from the old server mustn't open.
    @MainActor
    func loadTrip(_ deepLink: ArrivalDepartureDeepLink) async throws -> TripConvertible? {
        guard let apiService else { return nil }
        return try await loadTrip(deepLink, apiService: apiService)
    }

    @MainActor
    private func loadTrip(_ deepLink: ArrivalDepartureDeepLink, apiService: RESTAPIService) async throws -> TripConvertible? {
        let arrival = try await apiService.getTripArrivalDepartureAtStop(deepLink: deepLink).entry
        guard currentRegion?.regionIdentifier == deepLink.regionID else {
            Logger.warn("Dropping trip \(deepLink.tripID) because the selected region changed before it loaded.")
            return nil
        }
        return TripConvertible(arrivalDeparture: arrival)
    }
}

//
//  TripMapFocusDriver.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import OBAKitCore
import Observation

/// Bridges `TripViewModel` state into `TripMapFocus` and `VehicleEstimationDriver`.
///
/// Shared by `TripPageSheetView` (MapPanel sheet) and `TripPageViewController` (ClassicUI)
/// so both hosts keep the map focus, route shape split, and live vehicle position estimation
/// in lockstep without duplicating the observation.
@MainActor
@Observable
final class TripMapFocusDriver {

    /// What the map draws while the trip page is visible.
    let mapFocus = TripMapFocus()

    /// Whether the map is currently showing an estimated vehicle position rather than a raw feed fix.
    private(set) var isVehiclePositionEstimated = false

    @ObservationIgnored private let vehicleEstimation: VehicleEstimationDriver
    @ObservationIgnored private var observationTasks: [Task<Void, Never>] = []
    @ObservationIgnored private weak var boundViewModel: TripViewModel?

    /// Creates a map focus driver gated by the given estimation preference closure.
    init(isEstimationEnabled: @escaping () -> Bool) {
        self.vehicleEstimation = VehicleEstimationDriver(isEnabled: isEstimationEnabled)
    }

    isolated deinit {
        observationTasks.forEach { $0.cancel() }
    }

    /// Observes `viewModel` and publishes map focus + vehicle estimation changes.
    ///
    /// Idempotent for the same `viewModel` instance so repeated `onAppear` calls do not
    /// re-subscribe.
    func bind(to viewModel: TripViewModel, userDefaults: UserDefaults) {
        guard boundViewModel !== viewModel else { return }
        boundViewModel = viewModel
        observationTasks.forEach { $0.cancel() }

        let destinationStopID = viewModel.destinationStopID

        // Each `apply` runs after the change is stored, so it reads the view
        // model's current values. Only what `track` reads triggers it.
        let focusTask = observeTracking(
            track: { [weak viewModel] in
                _ = viewModel?.tripConvertible
                _ = viewModel?.tripDetails
                _ = viewModel?.routePolylineCoordinates
            },
            apply: { [weak self, weak viewModel] _ in
                guard let self, let viewModel else { return }
                publishMapFocus(
                    convertible: viewModel.tripConvertible,
                    details: viewModel.tripDetails,
                    shape: viewModel.routePolylineCoordinates,
                    destinationStopID: destinationStopID,
                    userDefaults: userDefaults
                )
            }
        )

        // Set last in a load, after the statuses they date, so the estimate is
        // fed once per load rather than once per field. Not the value already
        // there: no load has brought it yet.
        let estimationTask = observeTracking(
            appliesInitial: false,
            track: { [weak viewModel] in viewModel?.serverClocks ?? [] },
            apply: { [weak self, weak viewModel] clocks in
                guard let self, let viewModel else { return }
                updateVehicleEstimation(
                    convertible: viewModel.tripConvertible,
                    details: viewModel.tripDetails,
                    shape: viewModel.routePolylineCoordinates,
                    serverClocks: clocks
                )
            }
        )
        observationTasks = [focusTask, estimationTask]

        vehicleEstimation.onEstimate = { [weak self] estimate in
            self?.applyVehicleEstimate(estimate)
        }
    }

    /// Applies an updated vehicle position estimate to `mapFocus` and updates `isVehiclePositionEstimated`.
    func applyVehicleEstimate(_ estimate: VehicleEstimate?) {
        mapFocus.applyVehicleEstimate(estimate)
        let isEstimated = estimate?.isEstimatedPosition ?? false
        if isEstimated != isVehiclePositionEstimated {
            isVehiclePositionEstimated = isEstimated
        }
    }

    /// Starts or resumes the 1-second vehicle position estimation timer.
    func resume() {
        vehicleEstimation.resume()
    }

    /// Pauses the 1-second vehicle position estimation timer.
    func pause() {
        vehicleEstimation.pause()
    }

    private func updateVehicleEstimation(
        convertible: TripConvertible,
        details: TripDetails?,
        shape: [CLLocationCoordinate2D]?,
        serverClocks: [ServerClockSample]
    ) {
        let tripID = convertible.tripID
        let statuses = [convertible.tripStatus, details?.status].compactMap { $0 }
        let vehicleID = String.nilifyBlankValue(convertible.tripStatus?.vehicleID)
            ?? String.nilifyBlankValue(details?.status?.vehicleID)
        vehicleEstimation.update(VehicleEstimationDriver.Input(
            vehicleKey: tripID,
            tripID: tripID,
            vehicleID: vehicleID,
            shape: shape ?? [],
            stopTimes: (details?.stopTimes ?? []).compactMap(TripGeometry.StopTime.init),
            serverTripLength: statuses.first?.totalDistanceAlongTrip,
            fixes: statuses.compactMap { VehicleFix(tripStatus: $0, tripID: tripID) }
        ), serverClocks: serverClocks)
    }

    private func publishMapFocus(
        convertible: TripConvertible,
        details: TripDetails?,
        shape: [CLLocationCoordinate2D]?,
        destinationStopID: StopID?,
        userDefaults: UserDefaults
    ) {
        let status = convertible.tripStatus

        // The list's own rows, shared destination included, so a shared trip's
        // map marks the same stop as the rider's that the list does.
        let stops = TripStopListModel.make(
            convertible: convertible,
            details: details,
            sharedDestinationStopID: destinationStopID
        ).rows

        mapFocus.apply(
            TripMapFocus.Content(
                tripID: convertible.tripID,
                routeColor: convertible.trip?.route?.color ?? ThemeColors.shared.brand,
                routeType: convertible.trip?.route?.routeType ?? .unknown,
                shape: shape ?? [],
                // No status means no reported progress, so the whole shape draws
                // as ahead rather than the map inventing a split point.
                progress: status.flatMap {
                    TripShapeSplit.fraction(
                        distanceAlongTrip: $0.distanceAlongTrip,
                        totalDistanceAlongTrip: $0.totalDistanceAlongTrip
                    )
                },
                stops: stops,
                vehicle: status,
                delay: boundViewModel?.mapDelay(status: status, refreshed: details?.status),
                showsReportedPositions: FeatureFlags.showsRawVehicleFix(userDefaults: userDefaults)
            )
        )
    }
}

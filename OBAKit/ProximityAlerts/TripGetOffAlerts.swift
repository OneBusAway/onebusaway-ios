//
//  TripGetOffAlerts.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import MapKit
import Observation
import OTPKit
import OBAKitCore

/// Offers an alert as the rider nears the stop where each leg of a planned trip
/// ends. The planner draws the button; the alert is the Stop page's own, set
/// through ``ProximityAlertFlow``, so it fires, expires and shows on that
/// stop's page like any other.
///
/// Which alerts are on comes from the store, not from a copy kept here: its
/// alerts are re-read on every `.proximityAlertsDidChange`, so one set or
/// cancelled on a Stop page shows here too. What this keeps is which alerts it
/// armed itself: End Trip cancels those and leaves the rider's others alone.
/// Closing the planner cancels nothing. A missed stop is worse than an extra
/// alert, and an alert expires on its own after a day.
@MainActor
@Observable
final class TripGetOffAlerts: NSObject, GetOffAlertProvider {

    /// Finds the OneBusAway stops in a region.
    typealias StopLookup = @MainActor (MKCoordinateRegion) async throws -> [Stop]

    enum StopLookupError: Error {
        /// The region has no OneBusAway server to ask.
        case noAPIService
    }

    /// Side of the box searched for a planner stop. Holds every stop within
    /// ``PlannedStopMatcher/maximumDistanceMeters`` of it, and few others.
    static let lookupSpanMeters: CLLocationDistance = 300

    // MARK: - Observed state

    /// The store's alerts, as of its last change.
    private var storedAlerts: [ProximityAlert]

    /// Planner stop IDs with a tap still running.
    private var workingStopIDs: Set<String> = []

    /// The rider's last known location. Inside a leg's radius, its alert is too
    /// late to set: iOS sends no entry for a region the device is already in.
    private var riderLocation: CLLocation?

    // MARK: - Dependencies

    @ObservationIgnored private let proximityAlertManager: ProximityAlertManager
    @ObservationIgnored private let flow: ProximityAlertFlow
    @ObservationIgnored private let locationService: LocationService
    @ObservationIgnored private let findStops: StopLookup
    @ObservationIgnored private let showNotice: (String) -> Void

    // MARK: - Bookkeeping

    /// The OneBusAway stop each looked-up planner stop matched, so an alert on a
    /// stop matched by code, which the alert itself can't show, still reads as on.
    @ObservationIgnored private var matchedStopIDs: [String: StopID] = [:]

    /// The alerts this trip armed. End Trip cancels these, and only these.
    @ObservationIgnored private var armedAlertIDs: Set<UUID> = []

    /// The running taps, by planner stop ID. `id` tells a tap apart from a
    /// later one on the same stop, so a cancelled tap finishing late can't
    /// clear the newer one's entry.
    @ObservationIgnored private var taps: [String: (id: UUID, task: Task<Void, Never>)] = [:]

    // MARK: - Init

    /// - Parameters:
    ///   - flow: Runs the permission prompts and arms the alert.
    ///   - locationService: Reports the rider's location.
    ///   - findStops: Finds the OneBusAway stops near a planner stop.
    ///   - showNotice: Tells the rider what happened in a few words.
    ///   - notificationCenter: Carries the planner's `Notifications.tripEnded`.
    ///     Store changes arrive on `.default`, where `UserDataStore` posts them.
    init(
        proximityAlertManager: ProximityAlertManager,
        flow: ProximityAlertFlow,
        locationService: LocationService,
        findStops: @escaping StopLookup,
        showNotice: @escaping (String) -> Void,
        notificationCenter: NotificationCenter
    ) {
        self.proximityAlertManager = proximityAlertManager
        self.flow = flow
        self.locationService = locationService
        self.findStops = findStops
        self.showNotice = showNotice
        self.storedAlerts = proximityAlertManager.proximityAlerts
        self.riderLocation = locationService.currentLocation

        super.init()

        // Selector observers, like `ProximityAlertManager`'s: the center holds
        // them weakly, so there is nothing to remove in a `deinit`.
        NotificationCenter.default.addObserver(self, selector: #selector(proximityAlertsDidChange), name: .proximityAlertsDidChange, object: nil)
        notificationCenter.addObserver(self, selector: #selector(tripEnded), name: Notifications.tripEnded, object: nil)

        // Held weakly too.
        locationService.addDelegate(self)
    }

    convenience init(application: Application) {
        self.init(
            proximityAlertManager: application.proximityAlertManager,
            // `topViewController` walks up to the planner's directions sheet, so a
            // permission alert shows above it, not behind it.
            flow: ProximityAlertFlow(application: application) { [weak application] action in
                guard let controller = application?.topViewController else {
                    Logger.error("TripGetOffAlerts: dropping \(action), no controller to present from.")
                    return nil
                }
                return controller
            },
            locationService: application.locationService,
            findStops: { [weak application] region in
                guard let apiService = application?.apiService else {
                    throw StopLookupError.noAPIService
                }
                return try await apiService.getStops(region: region).list
            },
            showNotice: { [weak application] message in
                application?.showNotice(message)
            },
            notificationCenter: application.notificationCenter
        )
    }

    // MARK: - GetOffAlertProvider

    func getOffAlertState(for leg: Leg) -> GetOffAlertState {
        guard leg.transitLeg == true, let plannerStopID = leg.to.stopId else {
            return .unavailable
        }
        if alert(at: leg.to) != nil {
            return .on
        }
        if workingStopIDs.contains(plannerStopID) {
            return .working
        }
        if isRiderNear(leg) {
            return .unavailable
        }
        return .off
    }

    func toggleGetOffAlert(for leg: Leg) {
        toggle(for: leg)
    }

    /// Sets or cancels the alert at `leg.to`.
    ///
    /// - Returns: the tap, when it has to look the stop up and so outlives this
    ///   call. It finishes once the alert is set, refused or given up on.
    @discardableResult
    func toggle(for leg: Leg) -> Task<Void, Never>? {
        guard leg.transitLeg == true, let plannerStopID = leg.to.stopId else {
            Logger.warn("Ignoring a get-off alert tap on a leg with no stop to get off at.")
            return nil
        }
        guard !workingStopIDs.contains(plannerStopID) else {
            Logger.info("Ignoring a get-off alert tap on planner stop \(plannerStopID): the last one is still running.")
            return nil
        }

        // Off needs no lookup and no permission.
        if let alert = alert(at: leg.to) {
            flow.cancel(alert, showMessage: showNotice)
            return nil
        }

        if isRiderNear(leg) {
            Logger.info("Not setting a get-off alert on planner stop \(plannerStopID): the rider is already inside its radius.")
            showNotice(Self.alreadyNearText)
            return nil
        }

        let id = UUID()
        workingStopIDs.insert(plannerStopID)
        let task = Task { [weak self] in
            await self?.setAlert(for: leg, plannerStopID: plannerStopID)
            self?.finishTap(id: id, plannerStopID: plannerStopID)
        }
        taps[plannerStopID] = (id, task)
        return task
    }

    // MARK: - Setting

    /// Finds the OneBusAway stop for `leg.to` and hands it to the flow.
    ///
    /// The trip can end at any `await` here. Cancellation stops the lookup from
    /// going on, and reaches the flow's own tap, which then arms nothing.
    private func setAlert(for leg: Leg, plannerStopID: String) async {
        let region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: leg.to.lat, longitude: leg.to.lon),
            latitudinalMeters: Self.lookupSpanMeters,
            longitudinalMeters: Self.lookupSpanMeters
        )

        let stops: [Stop]
        do {
            stops = try await findStops(region)
        } catch {
            guard !Task.isCancelled else {
                Logger.info("The trip ended while looking up planner stop \(plannerStopID); setting no alert.")
                return
            }
            Logger.error("Looking up the stop for a get-off alert on planner stop \(plannerStopID) failed: \(error)")
            showNotice(ProximityAlertFlow.proximityAlertSetFailedText)
            return
        }

        guard !Task.isCancelled else {
            Logger.info("The trip ended while looking up planner stop \(plannerStopID); setting no alert.")
            return
        }

        guard let stop = PlannedStopMatcher.stop(for: leg.to, in: stops) else {
            showNotice(ProximityAlertFlow.proximityAlertSetFailedText)
            return
        }
        matchedStopIDs[plannerStopID] = stop.id

        let screen = ProximityAlertFlow.Screen(
            // This path only ever sets: turning off returned early in `toggle`.
            // Reporting an alert here would make the flow cancel it, and the
            // button can read off while one is set, on a stop matched by code
            // or one set elsewhere during the lookup. With none reported, the
            // manager answers `.alreadyActive`, the flow refreshes, and the
            // stop matched above makes the button read on.
            existingAlert: { nil },
            showMessage: { [weak self] message in self?.showNotice(message) },
            refresh: { [weak self] in self?.refreshStoredAlerts() },
            armed: { [weak self] alert in self?.noteArmed(alert) },
            shouldArm: { [weak self] stop in self?.canStillArm(at: stop, for: leg) ?? false }
        )
        guard let flowTap = flow.toggle(for: stop, radiusMeters: GetOffAlertRadius.meters(for: leg), screen: screen) else {
            return
        }
        await withTaskCancellationHandler {
            await flowTap.value
        } onCancel: {
            flowTap.cancel()
        }
    }

    private func noteArmed(_ alert: ProximityAlert) {
        armedAlertIDs.insert(alert.id)
    }

    private func finishTap(id: UUID, plannerStopID: String) {
        guard taps[plannerStopID]?.id == id else { return }
        taps[plannerStopID] = nil
        workingStopIDs.remove(plannerStopID)
    }

    // MARK: - Reading

    /// The unexpired alert set on the planner's `place`, if any.
    private func alert(at place: Place) -> ProximityAlert? {
        let active = storedAlerts.filter { !$0.isExpired }
        if let plannerStopID = place.stopId,
           let stopID = matchedStopIDs[plannerStopID],
           let alert = active.first(where: { $0.stopID == stopID }) {
            return alert
        }
        return PlannedStopMatcher.alert(for: place, in: active)
    }

    /// The radius the device will really monitor for `leg`'s alert, which can be
    /// smaller than the one asked for.
    private func monitoredRadius(for leg: Leg) -> CLLocationDistance {
        locationService.monitoredProximityRadius(for: GetOffAlertRadius.meters(for: leg))
    }

    private func isRiderNear(_ leg: Leg) -> Bool {
        guard let riderLocation else { return false }
        let stop = CLLocation(latitude: leg.to.lat, longitude: leg.to.lon)
        return riderLocation.distance(from: stop) <= monitoredRadius(for: leg)
    }

    /// Asked by the flow just before it arms. The rider may have come inside the
    /// radius during the stop lookup or a prompt, and the tap-time check can't
    /// see that. Measured to `stop`, where the region is centred.
    private func canStillArm(at stop: Stop, for leg: Leg) -> Bool {
        guard let riderLocation, riderLocation.distance(from: stop.location) <= monitoredRadius(for: leg) else {
            return true
        }
        Logger.info("Not setting a get-off alert on stop \(stop.id): the rider came inside its radius while it was being set.")
        showNotice(Self.alreadyNearText)
        return false
    }

    private func refreshStoredAlerts() {
        storedAlerts = proximityAlertManager.proximityAlerts
    }

    // MARK: - Notifications

    /// Delivered on whichever thread changed the store; every change the app
    /// makes is on the main actor.
    @objc private func proximityAlertsDidChange() {
        refreshStoredAlerts()
    }

    /// The rider tapped End Trip. Stops every running tap, then cancels the
    /// alerts this trip armed.
    @objc private func tripEnded() {
        for tap in taps.values {
            tap.task.cancel()
        }
        taps.removeAll()
        workingStopIDs.removeAll()

        let ours = proximityAlertManager.proximityAlerts.filter { armedAlertIDs.contains($0.id) }
        for alert in ours where !proximityAlertManager.cancelProximityAlert(alert) {
            Logger.error("End Trip couldn't cancel the get-off alert on stop \(alert.stopID); it stays set until it expires.")
        }
        armedAlertIDs.removeAll()
    }

    // MARK: - Strings

    static var alreadyNearText: String {
        OBALoc(
            "trip_get_off_alerts.already_near",
            value: "You're already near this stop",
            comment: "Shown when the rider asks for an alert as they near the stop where they get off, but they are already close enough that the alert could not fire."
        )
    }
}

// MARK: - LocationServiceDelegate

extension TripGetOffAlerts: LocationServiceDelegate {
    func locationService(_ service: LocationService, locationChanged location: CLLocation) {
        riderLocation = location
    }
}

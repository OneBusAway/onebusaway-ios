//
//  StopAlarmsCoordinator.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Observation
import UserNotifications
import OBAKitCore

/// Manages departure alarms and the destination proximity alert for a stop.
@MainActor
@Observable
final class StopAlarmsCoordinator {

    /// Why an alarm couldn't be cancelled. Surfaced through `alarmError`.
    enum AlarmCancellationError: LocalizedError {
        /// No Obaco service for the current region, so the server alarm can't be deleted.
        case serviceUnavailable

        var errorDescription: String? {
            OBALoc(
                "stop_page.alarm_cancel_unavailable",
                value: "This alarm couldn't be cancelled because the alarm service isn't available right now. Please try again later.",
                comment: "Error shown when a departure alarm can't be cancelled because the region's alarm service is unreachable."
            )
        }
    }

    // MARK: - Observable State

    /// Alarms owned by this stop's departures, keyed by `ArrivalDeparture.id`.
    private(set) var alarmsByDepartureID: [String: Alarm] = [:]

    /// Non-nil after the latest alarm create/cancel failure; cleared on the next success.
    private(set) var alarmError: Error?

    /// Set `true` when notification permission is already `.denied`.
    private(set) var alarmPermissionDenied = false

    /// The unexpired destination proximity alert set on this stop, or `nil`.
    private(set) var proximityAlert: ProximityAlert?

    // MARK: - Untracked Internals

    /// Replaced in tests so the simulator host's permission state doesn't interfere.
    @ObservationIgnored
    var notificationAuthorizationStatus: () async -> UNAuthorizationStatus = {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    @ObservationIgnored private let environment: any StopViewModelEnvironment
    @ObservationIgnored private let stopID: StopID
    @ObservationIgnored private let departuresProvider: () -> [ArrivalDeparture]?
    @ObservationIgnored private var alarmSetsInFlight: Set<String> = []
    @ObservationIgnored private var alarmCancelsInFlight: Set<String> = []
    @ObservationIgnored private var alarmFiredTask: Task<Void, Never>?
    @ObservationIgnored private var proximityAlertsTask: Task<Void, Never>?
    @ObservationIgnored private var alarmRemovedObserver: (any NSObjectProtocol)?
    @ObservationIgnored private let alarmErrorBroadcaster = AsyncEventBroadcaster<Error>()

    // MARK: - Init & Deinit

    init(
        environment: any StopViewModelEnvironment,
        stopID: StopID,
        departuresProvider: @escaping () -> [ArrivalDeparture]?
    ) {
        self.environment = environment
        self.stopID = stopID
        self.departuresProvider = departuresProvider

        let alarmFiredStream = NotificationCenter.default.notifications(named: .alarmFired)
        alarmFiredTask = Task { [weak self] in
            for await _ in alarmFiredStream {
                guard !Task.isCancelled, let self else { return }
                self.rebuildAlarmIndex()
            }
        }

        // `AlarmRemover` posts `.alarmRemoved` synchronously on the main actor.
        alarmRemovedObserver = environment.notificationCenter.addObserver(
            forName: .alarmRemoved,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            guard let url = notification.userInfo?[AlarmRemover.alarmURLKey] as? URL else { return }
            MainActor.assumeIsolated {
                self?.dropAlarm(url: url)
            }
        }

        let proximityAlertsStream = NotificationCenter.default.notifications(named: .proximityAlertsDidChange)
        proximityAlertsTask = Task { [weak self] in
            for await _ in proximityAlertsStream {
                guard !Task.isCancelled, let self else { return }
                self.refreshProximityAlert()
            }
        }

        refreshProximityAlert()
    }

    isolated deinit {
        alarmFiredTask?.cancel()
        proximityAlertsTask?.cancel()
        if let alarmRemovedObserver {
            environment.notificationCenter.removeObserver(alarmRemovedObserver)
        }
        alarmErrorBroadcaster.finish()
    }

    /// Streams each alarm create/cancel error directly with the event so a
    /// subsequent success cannot clear it before an alert presents.
    func alarmErrors() -> AsyncStream<Error> {
        alarmErrorBroadcaster.stream()
    }

    // MARK: - Alarm Queries & Registration

    var defaultAlarmLeadTime: Int {
        environment.defaultAlarmLeadTimeMinutes
    }

    func alarm(for arrivalDeparture: ArrivalDeparture) -> Alarm? {
        alarmsByDepartureID[arrivalDeparture.id]
    }

    /// Whether a cancellation request for this departure has not settled yet.
    func isCancelInFlight(for arrivalDeparture: ArrivalDeparture) -> Bool {
        alarmCancelsInFlight.contains(arrivalDeparture.id)
    }

    /// Minutes-before-departure for a persisted alarm, derived from its dates.
    func alarmLeadTimeMinutes(_ alarm: Alarm) -> Int {
        guard let tripDate = alarm.tripDate, let alarmDate = alarm.alarmDate else {
            return AlarmLeadTime.defaultMinutes
        }
        return max(AlarmLeadTime.minimumMinutes, Int(round(tripDate.timeIntervalSince(alarmDate) / 60.0)))
    }

    func canCreateAlarm(for arrivalDeparture: ArrivalDeparture) -> Bool {
        guard
            environment.obacoFeatureStatus == .running,
            environment.pushFeatureStatus == .running
        else { return false }
        return AlarmLeadTime.canSchedule(for: arrivalDeparture)
    }

    func recordAlarmCreated(_ alarm: Alarm) {
        environment.addAlarm(alarm)
    }

    func registerAlarm(_ alarm: Alarm, for arrivalDeparture: ArrivalDeparture) {
        recordAlarmCreated(alarm)
        alarmsByDepartureID[arrivalDeparture.id] = alarm
    }

    func clearAlarmPermissionDenied() {
        alarmPermissionDenied = false
    }

    // MARK: - Alarm Mutations

    func setAlarm(for arrivalDeparture: ArrivalDeparture, leadTimeMinutes: Int) async {
        guard
            canCreateAlarm(for: arrivalDeparture),
            !alarmSetsInFlight.contains(arrivalDeparture.id),
            !alarmCancelsInFlight.contains(arrivalDeparture.id),
            let obacoService = environment.obacoService,
            let pushService = environment.pushService,
            let region = environment.currentRegion,
            let minutes = AlarmLeadTime.clamped(leadTimeMinutes, minutesUntilDeparture: arrivalDeparture.arrivalDepartureMinutes)
        else { return }

        alarmSetsInFlight.insert(arrivalDeparture.id)
        defer { alarmSetsInFlight.remove(arrivalDeparture.id) }

        if await notificationAuthorizationStatus() == .denied {
            alarmPermissionDenied = true
            return
        }

        do {
            let userPushID = try await pushService.pushID()
            let alarm = try await obacoService.postAlarm(minutesBefore: minutes, arrivalDeparture: arrivalDeparture, userPushID: userPushID)
            alarm.deepLink = ArrivalDepartureDeepLink(arrivalDeparture: arrivalDeparture, regionID: region.regionIdentifier)
            alarm.set(tripDate: arrivalDeparture.arrivalDepartureDate, alarmOffset: minutes)
            recordAlarmCreated(alarm)
            alarmsByDepartureID[arrivalDeparture.id] = alarm
            alarmError = nil
        } catch PushErrors.authorizationDenied {
            alarmPermissionDenied = true
        } catch {
            Logger.error("Alarm create failed for \(arrivalDeparture.id): \(error)")
            alarmError = error
            alarmErrorBroadcaster.send(error)
        }
    }

    /// Cancels an existing alarm on the server and local store.
    @discardableResult
    func cancelAlarm(for arrivalDeparture: ArrivalDeparture) async -> Bool {
        guard
            !alarmSetsInFlight.contains(arrivalDeparture.id),
            !alarmCancelsInFlight.contains(arrivalDeparture.id),
            let alarm = alarm(for: arrivalDeparture)
        else { return false }

        alarmCancelsInFlight.insert(arrivalDeparture.id)
        defer { alarmCancelsInFlight.remove(arrivalDeparture.id) }

        alarmsByDepartureID[arrivalDeparture.id] = nil
        do {
            try await alarmRemover.remove(alarm)
            alarmsByDepartureID[arrivalDeparture.id] = nil
            alarmError = nil
            return true
        } catch {
            Logger.error("Alarm cancel failed for \(arrivalDeparture.id): \(error)")
            alarmsByDepartureID[arrivalDeparture.id] = alarm
            alarmError = error
            alarmErrorBroadcaster.send(error)
            return false
        }
    }

    func toggleAlarm(for arrivalDeparture: ArrivalDeparture) async {
        if alarm(for: arrivalDeparture) != nil {
            await cancelAlarm(for: arrivalDeparture)
        } else {
            await setAlarm(for: arrivalDeparture, leadTimeMinutes: defaultAlarmLeadTime)
        }
    }

    /// Replaces the departure's existing alarm with one created outside this coordinator.
    func replaceAlarm(with newAlarm: Alarm, for arrivalDeparture: ArrivalDeparture) async {
        let oldAlarm = alarm(for: arrivalDeparture)
        registerAlarm(newAlarm, for: arrivalDeparture)

        guard let oldAlarm, oldAlarm.url != newAlarm.url else { return }

        if let obacoService = environment.obacoService {
            do {
                try await obacoService.deleteAlarm(url: oldAlarm.url)
            } catch {
                Logger.error("Failed to delete replaced alarm \(oldAlarm.url) from the server: \(error)")
            }
        } else {
            Logger.error("Replaced alarm locally but obacoService is unavailable; server alarm \(oldAlarm.url) may still fire")
        }

        environment.deleteAlarm(oldAlarm)
    }

    /// Re-reads this stop's active proximity alert from the manager.
    func refreshProximityAlert() {
        proximityAlert = environment.activeProximityAlert(for: stopID)
    }

    /// Rebuilds the departure-id → alarm index from persisted user alarms.
    func rebuildAlarmIndex() {
        guard let region = environment.currentRegion,
              let departures = departuresProvider()
        else {
            alarmsByDepartureID = [:]
            return
        }
        guard !environment.userAlarms.isEmpty else {
            alarmsByDepartureID = [:]
            return
        }
        environment.deleteExpiredAlarms()
        let alarms = environment.userAlarms
        var alarmsByVisit: [AlarmVisitIdentity: Alarm] = [:]
        for alarm in alarms {
            guard let deepLink = alarm.deepLink else { continue }
            alarmsByVisit[AlarmVisitIdentity(deepLink)] = alarm
        }

        var index: [String: Alarm] = [:]
        for departure in departures {
            guard !alarmCancelsInFlight.contains(departure.id) else { continue }
            if let match = alarmsByVisit[AlarmVisitIdentity(departure, regionID: region.regionIdentifier)] {
                index[departure.id] = match
            }
        }
        alarmsByDepartureID = index
    }

    // MARK: - Private Helpers

    private var alarmRemover: AlarmRemover {
        AlarmRemover(
            obacoService: environment.obacoService,
            deleteLocalCopy: { [environment] in environment.deleteAlarm($0) },
            notificationCenter: environment.notificationCenter
        )
    }

    private func dropAlarm(url: URL) {
        let remaining = alarmsByDepartureID.filter { $0.value.url != url }
        guard remaining.count != alarmsByDepartureID.count else { return }
        alarmsByDepartureID = remaining
    }
}

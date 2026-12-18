//
//  WatchAlightingMonitor.swift
//  OBAKitWatch
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import Observation
import UserNotifications
import OBAKitCore

/// Abstracts `UNUserNotificationCenter` for watch alighting reminders.
public protocol WatchAlightingNotificationClient: Sendable {
    func authorizationStatus() async -> UNAuthorizationStatus
    func requestAuthorization() async -> Bool
    func add(_ request: UNNotificationRequest) async throws
    func removePendingNotificationRequests(withIdentifiers identifiers: [String])
}

public struct SystemWatchAlightingNotificationClient: WatchAlightingNotificationClient {
    public init() {}

    public func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    public func requestAuthorization() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    public func add(_ request: UNNotificationRequest) async throws {
        try await UNUserNotificationCenter.current().add(request)
    }

    public func removePendingNotificationRequests(withIdentifiers identifiers: [String]) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
    }
}

/// Monitors the rider's location on Apple Watch against a destination stop and delivers
/// escalating wrist haptics and local notifications when approaching or arriving.
@MainActor
@Observable
public final class WatchAlightingMonitor {
    public enum PermissionIssue: Equatable, Sendable {
        case locationDenied
        case notificationsDenied
    }

    public private(set) var activeTarget: WatchAlightingTarget?
    public private(set) var stage: WatchAlightingStage = .idle
    public private(set) var permissionIssue: PermissionIssue?
    public private(set) var lastHapticTrigger: WatchHapticTrigger?
    public private(set) var lastArrivedStopName: String?

    @ObservationIgnored private let locationService: LocationService
    @ObservationIgnored private let notificationClient: any WatchAlightingNotificationClient
    @ObservationIgnored private let configuration: WatchAlightingConfiguration
    @ObservationIgnored private var monitorTask: Task<Void, Never>?
    @ObservationIgnored private var hapticGeneration: UInt64 = 0
    @ObservationIgnored private var pendingNotificationIdentifiers: [String] = []

    public init(
        locationService: LocationService,
        notificationClient: any WatchAlightingNotificationClient = SystemWatchAlightingNotificationClient(),
        configuration: WatchAlightingConfiguration = .standard
    ) {
        self.locationService = locationService
        self.notificationClient = notificationClient
        self.configuration = configuration
    }

    deinit {
        monitorTask?.cancel()
    }

    public func isMonitoring(stopID: StopID) -> Bool {
        activeTarget?.stopID == stopID
    }

    /// Starts proximity monitoring for `stop`, prompting for Location and Notification
    /// permissions if undecided and surfacing denied permissions cleanly.
    public func startMonitoring(stop: Stop) async {
        stopMonitoring()
        lastArrivedStopName = nil
        permissionIssue = nil

        let status = await resolveLocationAuthorization()
        guard status == .authorizedWhenInUse || status == .authorizedAlways else {
            if status == .denied || status == .restricted {
                permissionIssue = .locationDenied
            }
            return
        }

        let notificationsAllowed = await resolveNotificationAuthorization()
        if !notificationsAllowed {
            permissionIssue = .notificationsDenied
        }

        let target = WatchAlightingTarget(stop: stop)
        var policy = WatchAlightingPolicy(target: target, configuration: configuration)
        activeTarget = target
        stage = .monitoring(
            distanceMeters: locationService.currentLocation?.distance(from: target.location) ?? .greatestFiniteMagnitude
        )

        if let current = locationService.currentLocation, let initialAction = policy.evaluate(location: current) {
            await handleAction(initialAction, target: target)
            if case .arrivedAlert = initialAction {
                return
            }
        } else {
            stage = policy.stage
        }

        let stream = locationService.locationStream(bufferingPolicy: .bufferingNewest(1))
        monitorTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for await location in stream {
                guard !Task.isCancelled else { break }
                if let action = policy.evaluate(location: location) {
                    self.stage = policy.stage
                    await self.handleAction(action, target: target)
                    if case .arrivedAlert = action {
                        break
                    }
                } else {
                    self.stage = policy.stage
                }
            }
        }
    }

    /// Cancels active alighting monitoring and clears any pending notifications.
    public func stopMonitoring() {
        monitorTask?.cancel()
        monitorTask = nil
        if !pendingNotificationIdentifiers.isEmpty {
            notificationClient.removePendingNotificationRequests(withIdentifiers: pendingNotificationIdentifiers)
            pendingNotificationIdentifiers.removeAll()
        }
        activeTarget = nil
        stage = .idle
        permissionIssue = nil
    }

    public func dismissArrivedConfirmation() {
        lastArrivedStopName = nil
    }

    private func handleAction(_ action: WatchAlightingAction, target: WatchAlightingTarget) async {
        switch action {
        case .approachingAlert(let stopName, _):
            emitHaptic(.alightingApproaching)
            await postLocalNotification(
                identifier: "alighting.approaching.\(target.stopID)",
                title: OBALoc(
                    "alighting.notification.approaching.title",
                    value: "Approaching Your Stop",
                    comment: "Local notification title when nearing the alighting stop on Apple Watch"
                ),
                body: String(
                    format: OBALoc(
                        "alighting.notification.approaching.body_fmt",
                        value: "Almost at %@. Get ready to get off.",
                        comment: "Local notification body when nearing the alighting stop. %@ is the stop name."
                    ),
                    stopName
                )
            )
        case .arrivedAlert(let stopName, _):
            emitHaptic(.alightingArrived)
            await postLocalNotification(
                identifier: "alighting.arrived.\(target.stopID)",
                title: OBALoc(
                    "alighting.notification.arrived.title",
                    value: "Get Off Now",
                    comment: "Local notification title when arriving at the alighting stop on Apple Watch"
                ),
                body: String(
                    format: OBALoc(
                        "alighting.notification.arrived.body_fmt",
                        value: "You have arrived at %@.",
                        comment: "Local notification body when arriving at the alighting stop. %@ is the stop name."
                    ),
                    stopName
                )
            )
            monitorTask?.cancel()
            monitorTask = nil
            activeTarget = nil
            stage = .idle
            lastArrivedStopName = stopName
        }
    }

    private func emitHaptic(_ cue: WatchHapticCue) {
        hapticGeneration &+= 1
        lastHapticTrigger = WatchHapticTrigger(generation: hapticGeneration, cue: cue)
    }

    private func postLocalNotification(identifier: String, title: String, body: String) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        pendingNotificationIdentifiers.append(identifier)
        try? await notificationClient.add(request)
    }

    private func resolveLocationAuthorization() async -> CLAuthorizationStatus {
        let current = locationService.authorizationStatus
        guard current == .notDetermined else { return current }

        locationService.requestInUseAuthorization()
        // Wait briefly for the system authorization callback when prompted interactively.
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(250))
            let updated = locationService.authorizationStatus
            if updated != .notDetermined {
                return updated
            }
        }
        return locationService.authorizationStatus
    }

    private func resolveNotificationAuthorization() async -> Bool {
        let status = await notificationClient.authorizationStatus()
        switch status {
        case .authorized, .provisional, .ephemeral:
            return true
        case .notDetermined:
            return await notificationClient.requestAuthorization()
        case .denied:
            return false
        @unknown default:
            return false
        }
    }
}

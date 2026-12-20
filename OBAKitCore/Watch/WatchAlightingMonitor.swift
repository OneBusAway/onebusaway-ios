//
//  WatchAlightingMonitor.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import Observation
import UserNotifications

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

/// Presents watch alighting local notifications as banners with sound even when
/// the watch app is currently active in the foreground.
public final class WatchAlightingNotificationDelegate: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    public override init() {
        super.init()
    }

    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}

/// Localized copy builder for `WatchAlightingMonitor` local notifications.
///
/// `OBAKitWatch` injects strings from its own bundle while `OBAKitCore` keeps an
/// English fallback so unit tests run on iOS without `OBAKitWatch`.
public struct WatchAlightingNotificationCopy: Sendable {
    public let approachingTitle: String
    public let approachingBody: @Sendable (String) -> String
    public let arrivedTitle: String
    public let arrivedBody: @Sendable (String) -> String

    public init(
        approachingTitle: String,
        approachingBody: @escaping @Sendable (String) -> String,
        arrivedTitle: String,
        arrivedBody: @escaping @Sendable (String) -> String
    ) {
        self.approachingTitle = approachingTitle
        self.approachingBody = approachingBody
        self.arrivedTitle = arrivedTitle
        self.arrivedBody = arrivedBody
    }

    public static let englishDefault = WatchAlightingNotificationCopy(
        approachingTitle: "Approaching Your Stop",
        approachingBody: { "Almost at \($0). Get ready to get off." },
        arrivedTitle: "Get Off Now",
        arrivedBody: { "You have arrived at \($0)." }
    )
}

@MainActor
private final class AlightingAuthorizationWaiter: NSObject, LocationServiceDelegate {
    private var onResolve: ((CLAuthorizationStatus) -> Void)?

    init(onResolve: @escaping (CLAuthorizationStatus) -> Void) {
        self.onResolve = onResolve
    }

    func resolveIfDetermined(_ status: CLAuthorizationStatus) {
        guard status != .notDetermined, let callback = onResolve else { return }
        onResolve = nil
        callback(status)
    }

    func cancel(with status: CLAuthorizationStatus) {
        guard let callback = onResolve else { return }
        onResolve = nil
        callback(status)
    }

    func locationService(_ service: LocationService, authorizationStatusChanged status: CLAuthorizationStatus) {
        resolveIfDetermined(status)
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
    @ObservationIgnored private let notificationCopy: WatchAlightingNotificationCopy
    @ObservationIgnored private var monitorTask: Task<Void, Never>?
    @ObservationIgnored private var authorizationWaiter: AlightingAuthorizationWaiter?
    @ObservationIgnored private var monitoringGeneration: UInt64 = 0
    @ObservationIgnored private var hapticGeneration: UInt64 = 0
    @ObservationIgnored private var pendingNotificationIdentifiers: [String] = []

    public init(
        locationService: LocationService,
        notificationClient: any WatchAlightingNotificationClient = SystemWatchAlightingNotificationClient(),
        configuration: WatchAlightingConfiguration = .standard,
        notificationCopy: WatchAlightingNotificationCopy = .englishDefault
    ) {
        self.locationService = locationService
        self.notificationClient = notificationClient
        self.configuration = configuration
        self.notificationCopy = notificationCopy
    }

    isolated deinit {
        monitorTask?.cancel()
        cancelAuthorizationWait()
        locationService.allowsBackgroundLocationUpdates = false
    }

    public func isMonitoring(stopID: StopID) -> Bool {
        activeTarget?.stopID == stopID
    }

    /// Starts proximity monitoring for `stop`, prompting for Location and Notification
    /// permissions if undecided and surfacing denied permissions cleanly.
    public func startMonitoring(stop: Stop) async {
        stopMonitoring()
        let generation = monitoringGeneration
        lastArrivedStopName = nil
        permissionIssue = nil

        let status = await resolveLocationAuthorization()
        guard generation == monitoringGeneration, !Task.isCancelled else { return }

        guard status == .authorizedWhenInUse || status == .authorizedAlways else {
            if status == .denied || status == .restricted {
                permissionIssue = .locationDenied
            }
            return
        }

        let notificationsAllowed = await resolveNotificationAuthorization()
        guard generation == monitoringGeneration, !Task.isCancelled else { return }

        if !notificationsAllowed {
            permissionIssue = .notificationsDenied
        }

        monitorTask?.cancel()
        monitorTask = nil

        let target = WatchAlightingTarget(stop: stop)
        var policy = WatchAlightingPolicy(target: target, configuration: configuration)
        locationService.allowsBackgroundLocationUpdates = true
        activeTarget = target
        stage = .monitoring(
            distanceMeters: locationService.currentLocation?.distance(from: target.location) ?? .greatestFiniteMagnitude
        )

        if let current = locationService.currentLocation {
            if let initialAction = policy.evaluate(location: current) {
                stage = policy.stage
                await handleAction(
                    initialAction,
                    target: target,
                    generation: generation,
                    notificationsAllowed: notificationsAllowed
                )
                guard generation == monitoringGeneration, !Task.isCancelled else { return }
                if case .arrivedAlert = initialAction {
                    return
                }
            } else if policy.stage != .idle {
                stage = policy.stage
            }
        }

        let stream = locationService.locationStream(bufferingPolicy: .bufferingNewest(1))
        monitorTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var didArrive = false
            for await location in stream {
                guard generation == self.monitoringGeneration, !Task.isCancelled else { break }
                if let action = policy.evaluate(location: location) {
                    self.stage = policy.stage
                    await self.handleAction(
                        action,
                        target: target,
                        generation: generation,
                        notificationsAllowed: notificationsAllowed
                    )
                    if case .arrivedAlert = action {
                        didArrive = true
                        break
                    }
                } else if policy.stage != .idle {
                    self.stage = policy.stage
                }
            }
            guard !didArrive, generation == self.monitoringGeneration, !Task.isCancelled else { return }
            self.finishAfterUnexpectedStreamEnd()
        }
    }

    /// Cancels active alighting monitoring and clears any pending notifications.
    public func stopMonitoring() {
        monitoringGeneration &+= 1
        monitorTask?.cancel()
        monitorTask = nil
        cancelAuthorizationWait()
        locationService.allowsBackgroundLocationUpdates = false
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

    private func finishAfterUnexpectedStreamEnd() {
        monitorTask = nil
        locationService.allowsBackgroundLocationUpdates = false
        activeTarget = nil
        stage = .idle
        if !locationService.isLocationUseAuthorized {
            permissionIssue = .locationDenied
        }
    }

    private func handleAction(
        _ action: WatchAlightingAction,
        target: WatchAlightingTarget,
        generation: UInt64,
        notificationsAllowed: Bool
    ) async {
        guard generation == monitoringGeneration, !Task.isCancelled else { return }

        switch action {
        case .approachingAlert(let stopName, _):
            emitHaptic(.alightingApproaching)
            if notificationsAllowed {
                await postLocalNotification(
                    identifier: "alighting.approaching.\(target.stopID)",
                    title: notificationCopy.approachingTitle,
                    body: notificationCopy.approachingBody(stopName)
                )
            }
        case .arrivedAlert(let stopName, _):
            emitHaptic(.alightingArrived)
            if notificationsAllowed {
                await postLocalNotification(
                    identifier: "alighting.arrived.\(target.stopID)",
                    title: notificationCopy.arrivedTitle,
                    body: notificationCopy.arrivedBody(stopName)
                )
            }
            guard generation == monitoringGeneration else { return }
            monitorTask?.cancel()
            monitorTask = nil
            locationService.allowsBackgroundLocationUpdates = false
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

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let waiter = AlightingAuthorizationWaiter { [weak self] status in
                    if let self, let activeWaiter = self.authorizationWaiter {
                        self.authorizationWaiter = nil
                        self.locationService.removeDelegate(activeWaiter)
                    }
                    continuation.resume(returning: status)
                }
                self.authorizationWaiter = waiter
                locationService.addDelegate(waiter)
                locationService.requestInUseAuthorization()

                let updated = locationService.authorizationStatus
                if updated != .notDetermined {
                    waiter.resolveIfDetermined(updated)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelAuthorizationWait()
            }
        }
    }

    private func cancelAuthorizationWait() {
        guard let waiter = authorizationWaiter else { return }
        authorizationWaiter = nil
        locationService.removeDelegate(waiter)
        waiter.cancel(with: locationService.authorizationStatus)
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

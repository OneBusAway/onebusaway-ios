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

@MainActor
private final class AlightingAccuracyObserver: NSObject, LocationServiceDelegate {
    private let onAccuracyChange: (CLAccuracyAuthorization) -> Void

    init(onAccuracyChange: @escaping (CLAccuracyAuthorization) -> Void) {
        self.onAccuracyChange = onAccuracyChange
    }

    func locationService(_ service: LocationService, accuracyAuthorizationChanged accuracyAuthorization: CLAccuracyAuthorization) {
        onAccuracyChange(accuracyAuthorization)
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
        case preciseLocationOff
    }

    public struct ReminderDisplayState: Equatable, Sendable {
        public let isMonitoring: Bool
        public let stage: WatchAlightingStage
        public let showsArrivedConfirmation: Bool
        public let permissionIssue: PermissionIssue?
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
    @ObservationIgnored private var timeoutTask: Task<Void, Never>?
    @ObservationIgnored private var authorizationWaiter: AlightingAuthorizationWaiter?
    @ObservationIgnored private var accuracyObserver: AlightingAccuracyObserver?
    @ObservationIgnored private var savedDesiredAccuracy: CLLocationAccuracy?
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
        timeoutTask?.cancel()
        cancelAuthorizationWait()
        removeAccuracyObserver()
        locationService.allowsBackgroundLocationUpdates = false
        if let savedDesiredAccuracy {
            locationService.desiredAccuracy = savedDesiredAccuracy
        }
    }

    public func isMonitoring(stopID: StopID) -> Bool {
        activeTarget?.stopID == stopID
    }

    /// Computes what the stop arrivals UI should render for the alighting reminder row.
    /// Keeps `.notificationsDenied` visible while monitoring and shows arrival confirmation
    /// ahead of non-blocking permission warnings once finished.
    public func displayState(for stop: Stop) -> ReminderDisplayState {
        let monitoring = isMonitoring(stopID: stop.id)
        let showsArrived = !monitoring && lastArrivedStopName == stop.nameWithLocalizedDirectionAbbreviation
        let visibleIssue: PermissionIssue?
        if monitoring {
            visibleIssue = permissionIssue
        } else if showsArrived {
            visibleIssue = nil
        } else {
            visibleIssue = permissionIssue
        }

        return ReminderDisplayState(
            isMonitoring: monitoring,
            stage: monitoring ? stage : .idle,
            showsArrivedConfirmation: showsArrived,
            permissionIssue: visibleIssue
        )
    }

    /// Starts proximity monitoring for `stop`, prompting for Location and Notification
    /// permissions if undecided and surfacing denied permissions cleanly.
    public func startMonitoring(stop: Stop) async {
        stopMonitoring()
        let generation = monitoringGeneration
        lastArrivedStopName = nil
        permissionIssue = nil

        guard let notificationsAllowed = await prepareMonitoringPermissions(generation: generation) else {
            return
        }

        monitorTask?.cancel()
        monitorTask = nil
        timeoutTask?.cancel()
        timeoutTask = nil

        let target = WatchAlightingTarget(stop: stop)
        var policy = WatchAlightingPolicy(target: target, configuration: configuration)
        activateLocationSession(for: target, generation: generation)

        if await evaluateInitialLocation(&policy, target: target, generation: generation, notificationsAllowed: notificationsAllowed) {
            return
        }

        startMonitoringStream(target: target, policy: policy, generation: generation, notificationsAllowed: notificationsAllowed)
        startTimeoutTask(generation: generation)
    }

    private func prepareMonitoringPermissions(generation: UInt64) async -> Bool? {
        let status = await resolveLocationAuthorization()
        guard generation == monitoringGeneration, !Task.isCancelled else { return nil }

        guard status == .authorizedWhenInUse || status == .authorizedAlways else {
            if status == .denied || status == .restricted {
                permissionIssue = .locationDenied
            }
            return nil
        }

        guard locationService.accuracyAuthorization == .fullAccuracy else {
            permissionIssue = .preciseLocationOff
            return nil
        }

        let notificationsAllowed = await resolveNotificationAuthorization()
        guard generation == monitoringGeneration, !Task.isCancelled else { return nil }

        guard locationService.accuracyAuthorization == .fullAccuracy else {
            permissionIssue = .preciseLocationOff
            return nil
        }

        if !notificationsAllowed {
            permissionIssue = .notificationsDenied
        }
        return notificationsAllowed
    }

    private func activateLocationSession(for target: WatchAlightingTarget, generation: UInt64) {
        installAccuracyObserver(generation: generation)
        if savedDesiredAccuracy == nil {
            savedDesiredAccuracy = locationService.desiredAccuracy
        }
        locationService.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        locationService.allowsBackgroundLocationUpdates = true
        activeTarget = target
        stage = .monitoring(
            distanceMeters: locationService.currentLocation?.distance(from: target.location) ?? .greatestFiniteMagnitude
        )
    }

    private func evaluateInitialLocation(
        _ policy: inout WatchAlightingPolicy,
        target: WatchAlightingTarget,
        generation: UInt64,
        notificationsAllowed: Bool
    ) async -> Bool {
        guard let current = locationService.currentLocation else { return false }

        guard let initialAction = policy.evaluate(location: current) else {
            if policy.stage != .idle {
                stage = policy.stage
            }
            return false
        }

        stage = policy.stage
        await handleAction(
            initialAction,
            target: target,
            generation: generation,
            notificationsAllowed: notificationsAllowed
        )
        guard generation == monitoringGeneration, !Task.isCancelled else { return true }
        if case .arrivedAlert = initialAction {
            return true
        }
        return false
    }

    private func startMonitoringStream(
        target: WatchAlightingTarget,
        policy initialPolicy: WatchAlightingPolicy,
        generation: UInt64,
        notificationsAllowed: Bool
    ) {
        let stream = locationService.locationStream(
            bufferingPolicy: .bufferingNewest(16),
            bypassesAccuracyPruning: true
        )
        var policy = initialPolicy
        monitorTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let didArrive = await self.consumeLocationStream(
                stream,
                policy: &policy,
                target: target,
                generation: generation,
                notificationsAllowed: notificationsAllowed
            )
            guard !didArrive, generation == self.monitoringGeneration, !Task.isCancelled else { return }
            self.finishAfterUnexpectedStreamEnd()
        }
    }

    private func consumeLocationStream(
        _ stream: AsyncStream<CLLocation>,
        policy: inout WatchAlightingPolicy,
        target: WatchAlightingTarget,
        generation: UInt64,
        notificationsAllowed: Bool
    ) async -> Bool {
        for await location in stream {
            guard generation == monitoringGeneration, !Task.isCancelled else { return false }
            if let action = policy.evaluate(location: location) {
                stage = policy.stage
                await handleAction(
                    action,
                    target: target,
                    generation: generation,
                    notificationsAllowed: notificationsAllowed
                )
                if case .arrivedAlert = action {
                    return true
                }
            } else if policy.stage != .idle {
                stage = policy.stage
            }
        }
        return false
    }

    private func startTimeoutTask(generation: UInt64) {
        let maxDuration = configuration.maxMonitoringDuration
        timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: maxDuration)
            guard let self, !Task.isCancelled, generation == self.monitoringGeneration else { return }
            self.finishAfterTimeout()
        }
    }

    /// Cancels active alighting monitoring and clears any pending notifications.
    public func stopMonitoring() {
        monitoringGeneration &+= 1
        teardownActiveSession()
        clearPendingNotifications()
        activeTarget = nil
        stage = .idle
        permissionIssue = nil
    }

    public func dismissArrivedConfirmation() {
        lastArrivedStopName = nil
    }

    private func finishAfterUnexpectedStreamEnd() {
        teardownActiveSession()
        activeTarget = nil
        stage = .idle
        if !locationService.isLocationUseAuthorized {
            permissionIssue = .locationDenied
        } else if locationService.accuracyAuthorization != .fullAccuracy {
            permissionIssue = .preciseLocationOff
        }
    }

    private func finishAfterTimeout() {
        monitoringGeneration &+= 1
        teardownActiveSession()
        clearPendingNotifications()
        activeTarget = nil
        stage = .idle
        permissionIssue = nil
    }

    private func handleReducedAccuracyAuthorization(generation: UInt64) {
        guard generation == monitoringGeneration, activeTarget != nil else { return }
        monitoringGeneration &+= 1
        teardownActiveSession()
        clearPendingNotifications()
        activeTarget = nil
        stage = .idle
        permissionIssue = .preciseLocationOff
    }

    private func teardownActiveSession() {
        monitorTask?.cancel()
        monitorTask = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        cancelAuthorizationWait()
        removeAccuracyObserver()
        locationService.allowsBackgroundLocationUpdates = false
        if let savedDesiredAccuracy {
            locationService.desiredAccuracy = savedDesiredAccuracy
            self.savedDesiredAccuracy = nil
        }
    }

    private func clearPendingNotifications() {
        guard !pendingNotificationIdentifiers.isEmpty else { return }
        notificationClient.removePendingNotificationRequests(withIdentifiers: pendingNotificationIdentifiers)
        pendingNotificationIdentifiers.removeAll()
    }

    private func installAccuracyObserver(generation: UInt64) {
        removeAccuracyObserver()
        let observer = AlightingAccuracyObserver { [weak self] accuracy in
            guard accuracy != .fullAccuracy else { return }
            self?.handleReducedAccuracyAuthorization(generation: generation)
        }
        accuracyObserver = observer
        locationService.addDelegate(observer)
    }

    private func removeAccuracyObserver() {
        guard let observer = accuracyObserver else { return }
        accuracyObserver = nil
        locationService.removeDelegate(observer)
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
            teardownActiveSession()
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

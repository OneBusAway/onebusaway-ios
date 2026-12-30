//
//  WatchAlightingPolicyTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import Synchronization
import Testing
import UserNotifications
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
final class WatchAlightingPolicyTests: OBATestCase {

    // Target stop at 3rd & Pike, Seattle.
    private let targetLat: CLLocationDegrees = 47.6097
    private let targetLon: CLLocationDegrees = -122.3378

    private func makeTarget() -> WatchAlightingTarget {
        let stop = Stop(
            id: "1_100",
            name: "3rd Ave & Pike St",
            direction: "S",
            location: CLLocation(latitude: targetLat, longitude: targetLon)
        )
        return WatchAlightingTarget(stop: stop)
    }

    /// Returns a location roughly `northMeters` north of the target stop.
    private func location(
        northMeters: CLLocationDistance,
        accuracy: CLLocationDistance = 15,
        timestamp: Date = Date()
    ) -> CLLocation {
        let latOffset = northMeters / 111_111.0
        return CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: targetLat + latOffset, longitude: targetLon),
            altitude: 0,
            horizontalAccuracy: accuracy,
            verticalAccuracy: 10,
            timestamp: timestamp
        )
    }

    @Test func `Target initializes from Stop with localized name and coordinates`() {
        let target = makeTarget()
        #expect(target.stopID == "1_100")
        #expect(target.stopName.contains("3rd Ave & Pike St"))
        #expect(target.latitude == targetLat)
        #expect(target.longitude == targetLon)

        let region = WatchAlightingPolicy.circularRegion(for: target)
        #expect(region.identifier == "watch-alighting-1_100")
        #expect(region.radius == WatchAlightingConfiguration.standard.approachingThresholdMeters)
    }

    @Test func `Invalid or overly coarse fixes are ignored without mutating stage`() {
        var policy = WatchAlightingPolicy(target: makeTarget())

        let negativeAccuracy = location(northMeters: 50, accuracy: -1)
        #expect(policy.evaluate(location: negativeAccuracy) == nil)
        #expect(policy.stage == .idle)

        let coarseFix = location(northMeters: 50, accuracy: 250)
        #expect(policy.evaluate(location: coarseFix) == nil)
        #expect(policy.stage == .idle)
        #expect(!policy.hasFiredApproaching)
        #expect(!policy.hasFiredArrived)
    }

    @Test func `An old location cannot count toward an arrival alert`() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var policy = WatchAlightingPolicy(target: makeTarget())
        let old = location(northMeters: 70, timestamp: now.addingTimeInterval(-300))
        let recent = location(northMeters: 60, timestamp: now)
        let next = location(northMeters: 50, timestamp: now.addingTimeInterval(1))

        #expect(policy.evaluate(location: old, at: now) == nil)
        #expect(policy.stage == .idle)
        #expect(policy.evaluate(location: recent, at: now) == nil)
        #expect(!policy.hasFiredArrived)
        #expect(policy.evaluate(location: next, at: next.timestamp) != nil)
        #expect(policy.hasFiredArrived)
    }

    @Test func `Approaching and arrival thresholds require consecutive fixes and escalate once`() {
        var policy = WatchAlightingPolicy(target: makeTarget())

        // 1. Far away (1000 m) -> .monitoring
        #expect(policy.evaluate(location: location(northMeters: 1000)) == nil)
        guard case .monitoring(let farDistance) = policy.stage else {
            Issue.record("Expected monitoring stage, got \(policy.stage)")
            return
        }
        #expect(farDistance > 900)

        // 2. Single stray fix inside 450 m (400 m) does not fire immediately.
        #expect(policy.evaluate(location: location(northMeters: 400)) == nil)
        #expect(!policy.hasFiredApproaching)

        // 3. Second consecutive fix inside 450 m triggers .approachingAlert once.
        let action1 = policy.evaluate(location: location(northMeters: 380))
        guard case .approachingAlert(let stopName, let dist1) = action1 else {
            Issue.record("Expected approachingAlert, got \(String(describing: action1))")
            return
        }
        #expect(stopName.contains("3rd Ave & Pike St"))
        #expect(dist1 <= 450)
        #expect(policy.hasFiredApproaching)

        // 4. Subsequent fix inside approaching zone does not re-fire.
        #expect(policy.evaluate(location: location(northMeters: 300)) == nil)

        // 5. GPS wobble into hysteresis band (490 m, within 450 + 100 m) keeps .approaching stage.
        #expect(policy.evaluate(location: location(northMeters: 490)) == nil)
        guard case .approaching = policy.stage else {
            Issue.record("Expected hysteresis to keep approaching stage, got \(policy.stage)")
            return
        }

        // 6. Single fix inside arrival zone (100 m) waits for second consecutive fix.
        #expect(policy.evaluate(location: location(northMeters: 100)) == nil)
        #expect(!policy.hasFiredArrived)

        // 7. Second consecutive fix inside 150 m escalates to .arrivedAlert once.
        let action2 = policy.evaluate(location: location(northMeters: 80))
        guard case .arrivedAlert(let arrivedName, let dist2) = action2 else {
            Issue.record("Expected arrivedAlert, got \(String(describing: action2))")
            return
        }
        #expect(arrivedName.contains("3rd Ave & Pike St"))
        #expect(dist2 <= 150)
        #expect(policy.hasFiredArrived)

        // 8. Further updates never fire again.
        #expect(policy.evaluate(location: location(northMeters: 20)) == nil)
    }

    @Test func `Direct entry into arrival threshold escalates directly to arrived without duplicate alert`() {
        let config = WatchAlightingConfiguration(requiredConsecutiveFixes: 1)
        var policy = WatchAlightingPolicy(target: makeTarget(), configuration: config)

        let action = policy.evaluate(location: location(northMeters: 90))
        guard case .arrivedAlert = action else {
            Issue.record("Expected immediate arrivedAlert, got \(String(describing: action))")
            return
        }
        #expect(policy.hasFiredArrived)
        #expect(policy.hasFiredApproaching)
        #expect(policy.evaluate(location: location(northMeters: 50)) == nil)
    }

    @Test func `Denied location authorization surfaces locationDenied on WatchAlightingMonitor`() async {
        let deniedManager = AuthorizableLocationManagerMock(
            updateLocation: TestData.mockSeattleLocation,
            updateHeading: TestData.mockHeading
        )
        deniedManager._authorizationStatus = .denied
        let service = LocationService(
            userDefaults: userDefaults,
            locationManager: deniedManager,
            startsUpdatesOnAuthorization: false
        )
        let notificationClient = FakeWatchAlightingNotificationClient()
        let monitor = WatchAlightingMonitor(locationService: service, notificationClient: notificationClient)

        await monitor.startMonitoring(stop: makeStop())

        #expect(monitor.permissionIssue == .locationDenied)
        #expect(monitor.activeTarget == nil)
        #expect(monitor.stage == .idle)
        #expect(!deniedManager.allowsBackgroundLocationUpdates)
    }

    @Test func `Monitor enables background location updates, fires approaching and arrived alerts, and cleans up`() async {
        let manager = AuthorizableLocationManagerMock(
            updateLocation: TestData.mockSeattleLocation,
            updateHeading: TestData.mockHeading
        )
        manager._authorizationStatus = .authorizedWhenInUse
        let service = LocationService(
            userDefaults: userDefaults,
            locationManager: manager,
            startsUpdatesOnAuthorization: false
        )
        let notificationClient = FakeWatchAlightingNotificationClient()
        let monitor = WatchAlightingMonitor(locationService: service, notificationClient: notificationClient)
        let stop = makeStop()

        await monitor.startMonitoring(stop: stop)
        #expect(monitor.isMonitoring(stopID: stop.id))
        #expect(manager.allowsBackgroundLocationUpdates)

        // Far fix keeps monitoring active.
        deliver(location(northMeters: 1000, offsetSeconds: 10), to: service)
        await poll(until: {
            if case .monitoring(let distance) = monitor.stage { return distance < 1500 }
            return false
        })
        #expect(monitor.lastHapticTrigger == nil)

        // Two approaching fixes trigger approaching haptic and notification.
        deliver(location(northMeters: 400, offsetSeconds: 20), to: service)
        await poll(until: {
            if case .monitoring(let distance) = monitor.stage { return distance < 450 }
            return false
        })
        deliver(location(northMeters: 380, offsetSeconds: 30), to: service)
        await poll(until: { monitor.lastHapticTrigger?.cue == .alightingApproaching })
        await poll(until: { notificationClient.addedIdentifiers.contains("alighting.approaching.\(stop.id)") })
        #expect(manager.allowsBackgroundLocationUpdates)

        // Two arrival fixes trigger arrived haptic, notification, and turn off background updates.
        deliver(location(northMeters: 100, offsetSeconds: 40), to: service)
        await poll(until: {
            if case .approaching(let distance) = monitor.stage { return distance < 150 }
            return false
        })
        deliver(location(northMeters: 80, offsetSeconds: 50), to: service)
        await poll(until: { monitor.lastArrivedStopName != nil })

        #expect(monitor.lastHapticTrigger?.cue == .alightingArrived)
        #expect(notificationClient.addedIdentifiers.contains("alighting.arrived.\(stop.id)"))
        #expect(monitor.activeTarget == nil)
        #expect(monitor.stage == .idle)
        #expect(!manager.allowsBackgroundLocationUpdates)
    }

    @Test func `stopMonitoring disables background updates and removes pending notifications`() async {
        let manager = AuthorizableLocationManagerMock(
            updateLocation: TestData.mockSeattleLocation,
            updateHeading: TestData.mockHeading
        )
        manager._authorizationStatus = .authorizedWhenInUse
        let service = LocationService(
            userDefaults: userDefaults,
            locationManager: manager,
            startsUpdatesOnAuthorization: false
        )
        let notificationClient = FakeWatchAlightingNotificationClient()
        let monitor = WatchAlightingMonitor(locationService: service, notificationClient: notificationClient)

        await monitor.startMonitoring(stop: makeStop())
        deliver(location(northMeters: 400, offsetSeconds: 10), to: service)
        await poll(until: {
            if case .monitoring(let distance) = monitor.stage { return distance < 450 }
            return false
        })
        deliver(location(northMeters: 380, offsetSeconds: 20), to: service)
        await poll(until: { notificationClient.addedIdentifiers.count == 1 })

        monitor.stopMonitoring()
        #expect(!manager.allowsBackgroundLocationUpdates)
        #expect(monitor.activeTarget == nil)
        #expect(monitor.stage == .idle)
        #expect(notificationClient.removedIdentifiers == ["alighting.approaching.1_100"])
    }

    @Test func `Unexpected stream termination resets activeTarget, stage, and background updates`() async {
        let manager = AuthorizableLocationManagerMock(
            updateLocation: TestData.mockSeattleLocation,
            updateHeading: TestData.mockHeading
        )
        manager._authorizationStatus = .authorizedWhenInUse
        let service = LocationService(
            userDefaults: userDefaults,
            locationManager: manager,
            startsUpdatesOnAuthorization: false
        )
        let monitor = WatchAlightingMonitor(
            locationService: service,
            notificationClient: FakeWatchAlightingNotificationClient()
        )

        await monitor.startMonitoring(stop: makeStop())
        #expect(monitor.isMonitoring(stopID: "1_100"))
        #expect(manager.allowsBackgroundLocationUpdates)

        // Simulate permission revocation ending the location stream.
        manager._authorizationStatus = .denied
        await poll(until: { monitor.activeTarget == nil })

        #expect(monitor.stage == .idle)
        #expect(!manager.allowsBackgroundLocationUpdates)
        #expect(monitor.permissionIssue == .locationDenied)
    }

    @Test func `Deferred authorization waits via delegate and overlapping startMonitoring supersedes older call`() async {
        let manager = DeferredAuthorizationLocationManagerMock()
        let service = LocationService(
            userDefaults: userDefaults,
            locationManager: manager,
            startsUpdatesOnAuthorization: false
        )
        let monitor = WatchAlightingMonitor(
            locationService: service,
            notificationClient: FakeWatchAlightingNotificationClient()
        )

        let stopA = Stop(id: "1_100", name: "First Stop", direction: "S", location: CLLocation(latitude: targetLat, longitude: targetLon))
        let stopB = Stop(id: "1_200", name: "Second Stop", direction: "N", location: CLLocation(latitude: targetLat + 0.02, longitude: targetLon))

        let firstStart = Task { await monitor.startMonitoring(stop: stopA) }
        await poll(until: { manager.promptCount == 1 })

        // Second startMonitoring arrives while first is suspended waiting for permission.
        let secondStart = Task { await monitor.startMonitoring(stop: stopB) }
        await poll(until: { manager.promptCount == 2 })

        // Grant permission: only stopB should become active, and stopA must not overwrite it.
        manager._authorizationStatus = .authorizedWhenInUse
        await firstStart.value
        await secondStart.value

        #expect(monitor.activeTarget?.stopID == "1_200")
        #expect(!monitor.isMonitoring(stopID: "1_100"))
        #expect(manager.allowsBackgroundLocationUpdates)

        // Only one active stream subscriber exists (firstStart never leaked a second task).
        #expect(service.locationStreamSubscriberCount == 1)
    }

    @Test func `Precise fix followed by coarser valid fixes within pruning window still triggers approaching and arrived alerts`() async {
        let manager = AuthorizableLocationManagerMock(
            updateLocation: TestData.mockSeattleLocation,
            updateHeading: TestData.mockHeading
        )
        manager._authorizationStatus = .authorizedWhenInUse
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        let service = LocationService(
            userDefaults: userDefaults,
            locationManager: manager,
            startsUpdatesOnAuthorization: false
        )
        let notificationClient = FakeWatchAlightingNotificationClient()
        let monitor = WatchAlightingMonitor(locationService: service, notificationClient: notificationClient)
        let stop = makeStop()

        await monitor.startMonitoring(stop: stop)
        #expect(manager.desiredAccuracy == kCLLocationAccuracyNearestTenMeters)

        // First precise 5 m fix establishes the LocationService accuracy baseline.
        let initialFix = location(northMeters: 1000, offsetSeconds: 10, accuracy: 5)
        deliver(initialFix, to: service)
        await poll(until: {
            if case .monitoring(let distance) = monitor.stage { return distance < 1500 }
            return false
        })

        // Subsequent 15 m fixes inside the 60s window are coarser than 5 m, so LocationService
        // prunes them from currentLocation, yet WatchAlightingMonitor still evaluates them.
        deliver(location(northMeters: 400, offsetSeconds: 15, accuracy: 15), to: service)
        await poll(until: {
            if case .monitoring(let distance) = monitor.stage { return distance < 450 }
            return false
        })
        deliver(location(northMeters: 380, offsetSeconds: 20, accuracy: 15), to: service)
        await poll(until: { monitor.lastHapticTrigger?.cue == .alightingApproaching })
        await poll(until: { notificationClient.addedIdentifiers.contains("alighting.approaching.\(stop.id)") })
        #expect(service.currentLocation?.horizontalAccuracy == 5)

        // Coarser 20 m arrival fixes within the same window trigger arrival and restore accuracy.
        deliver(location(northMeters: 100, offsetSeconds: 25, accuracy: 20), to: service)
        await poll(until: {
            if case .approaching(let distance) = monitor.stage { return distance < 150 }
            return false
        })
        deliver(location(northMeters: 80, offsetSeconds: 30, accuracy: 20), to: service)
        await poll(until: { monitor.lastArrivedStopName != nil })

        #expect(monitor.lastHapticTrigger?.cue == .alightingArrived)
        #expect(notificationClient.addedIdentifiers.contains("alighting.arrived.\(stop.id)"))
        #expect(!manager.allowsBackgroundLocationUpdates)
        #expect(manager.desiredAccuracy == kCLLocationAccuracyHundredMeters)
    }

    @Test func `Notifications denied surfaces warning during monitoring and shows arrived confirmation first afterwards`() async {
        let manager = AuthorizableLocationManagerMock(
            updateLocation: TestData.mockSeattleLocation,
            updateHeading: TestData.mockHeading
        )
        manager._authorizationStatus = .authorizedWhenInUse
        let service = LocationService(
            userDefaults: userDefaults,
            locationManager: manager,
            startsUpdatesOnAuthorization: false
        )
        let notificationClient = FakeWatchAlightingNotificationClient(authStatus: .denied)
        let monitor = WatchAlightingMonitor(locationService: service, notificationClient: notificationClient)
        let stop = makeStop()

        await monitor.startMonitoring(stop: stop)

        let activeDisplay = monitor.displayState(for: stop)
        #expect(activeDisplay.isMonitoring)
        #expect(activeDisplay.permissionIssue == .notificationsDenied)
        #expect(!activeDisplay.showsArrivedConfirmation)

        deliver(location(northMeters: 100, offsetSeconds: 10, accuracy: 5), to: service)
        await poll(until: {
            if case .monitoring(let distance) = monitor.stage { return distance < 150 }
            return false
        })
        deliver(location(northMeters: 80, offsetSeconds: 20, accuracy: 5), to: service)
        await poll(until: { monitor.lastArrivedStopName != nil })

        #expect(monitor.lastHapticTrigger?.cue == .alightingArrived)
        #expect(notificationClient.addedIdentifiers.isEmpty)

        let arrivedDisplay = monitor.displayState(for: stop)
        #expect(!arrivedDisplay.isMonitoring)
        #expect(arrivedDisplay.showsArrivedConfirmation)
        #expect(arrivedDisplay.permissionIssue == nil)
    }

    @Test func `Arrival clears notificationsDenied so idle display states do not leak stale warning`() async {
        let manager = AuthorizableLocationManagerMock(
            updateLocation: TestData.mockSeattleLocation,
            updateHeading: TestData.mockHeading
        )
        manager._authorizationStatus = .authorizedWhenInUse
        let service = LocationService(
            userDefaults: userDefaults,
            locationManager: manager,
            startsUpdatesOnAuthorization: false
        )
        let notificationClient = FakeWatchAlightingNotificationClient(authStatus: .denied)
        let monitor = WatchAlightingMonitor(locationService: service, notificationClient: notificationClient)
        let stop = makeStop()
        let otherStop = Stop(
            id: "1_200",
            name: "4th Ave & Union St",
            direction: "N",
            location: CLLocation(latitude: targetLat + 0.01, longitude: targetLon)
        )

        await monitor.startMonitoring(stop: stop)
        #expect(monitor.permissionIssue == .notificationsDenied)

        deliver(location(northMeters: 100, offsetSeconds: 10, accuracy: 5), to: service)
        await poll(until: {
            if case .monitoring(let distance) = monitor.stage { return distance < 150 }
            return false
        })
        deliver(location(northMeters: 80, offsetSeconds: 20, accuracy: 5), to: service)
        await poll(until: { monitor.lastArrivedStopName != nil })

        #expect(monitor.activeTarget == nil)
        #expect(monitor.stage == .idle)
        #expect(monitor.permissionIssue == nil)

        let arrivedDisplay = monitor.displayState(for: stop)
        #expect(!arrivedDisplay.isMonitoring)
        #expect(arrivedDisplay.showsArrivedConfirmation)
        #expect(arrivedDisplay.permissionIssue == nil)

        let otherStopDisplay = monitor.displayState(for: otherStop)
        #expect(!otherStopDisplay.isMonitoring)
        #expect(!otherStopDisplay.showsArrivedConfirmation)
        #expect(otherStopDisplay.permissionIssue == nil)

        monitor.dismissArrivedConfirmation()
        #expect(monitor.lastArrivedStopName == nil)
        #expect(monitor.permissionIssue == nil)

        let dismissedDisplay = monitor.displayState(for: stop)
        #expect(!dismissedDisplay.isMonitoring)
        #expect(!dismissedDisplay.showsArrivedConfirmation)
        #expect(dismissedDisplay.permissionIssue == nil)
    }

    @Test func `Immediate arrival on initial location clears notificationsDenied`() async {
        let manager = AuthorizableLocationManagerMock(
            updateLocation: TestData.mockSeattleLocation,
            updateHeading: TestData.mockHeading
        )
        manager._authorizationStatus = .authorizedWhenInUse
        let service = LocationService(
            userDefaults: userDefaults,
            locationManager: manager,
            startsUpdatesOnAuthorization: false
        )
        deliver(location(northMeters: 50, offsetSeconds: 0, accuracy: 5), to: service)

        let notificationClient = FakeWatchAlightingNotificationClient(authStatus: .denied)
        let monitor = WatchAlightingMonitor(
            locationService: service,
            notificationClient: notificationClient,
            configuration: WatchAlightingConfiguration(requiredConsecutiveFixes: 1)
        )
        let stop = makeStop()
        let otherStop = Stop(
            id: "1_200",
            name: "4th Ave & Union St",
            direction: "N",
            location: CLLocation(latitude: targetLat + 0.01, longitude: targetLon)
        )

        await monitor.startMonitoring(stop: stop)

        #expect(monitor.lastArrivedStopName == stop.nameWithLocalizedDirectionAbbreviation)
        #expect(monitor.lastHapticTrigger?.cue == .alightingArrived)
        #expect(monitor.activeTarget == nil)
        #expect(monitor.stage == .idle)
        #expect(monitor.permissionIssue == nil)
        #expect(monitor.displayState(for: stop).showsArrivedConfirmation)
        #expect(monitor.displayState(for: stop).permissionIssue == nil)
        #expect(monitor.displayState(for: otherStop).permissionIssue == nil)

        monitor.dismissArrivedConfirmation()
        #expect(monitor.displayState(for: stop).permissionIssue == nil)
    }

    @Test func `Reduced accuracy blocks start and mid-ride transition stops monitoring`() async {
        let manager = MutableAccuracyLocationManagerMock()
        manager._authorizationStatus = .authorizedWhenInUse
        manager._accuracyAuthorization = .reducedAccuracy
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        let service = LocationService(
            userDefaults: userDefaults,
            locationManager: manager,
            startsUpdatesOnAuthorization: false
        )
        let monitor = WatchAlightingMonitor(
            locationService: service,
            notificationClient: FakeWatchAlightingNotificationClient()
        )
        let stop = makeStop()

        await monitor.startMonitoring(stop: stop)
        #expect(!monitor.isMonitoring(stopID: stop.id))
        #expect(monitor.permissionIssue == .preciseLocationOff)
        #expect(!manager.allowsBackgroundLocationUpdates)
        #expect(manager.desiredAccuracy == kCLLocationAccuracyHundredMeters)

        // Enabling full accuracy allows monitoring, and revoking it mid-ride stops GPS cleanly.
        manager._accuracyAuthorization = .fullAccuracy
        await monitor.startMonitoring(stop: stop)
        #expect(monitor.isMonitoring(stopID: stop.id))
        #expect(manager.allowsBackgroundLocationUpdates)
        #expect(manager.desiredAccuracy == kCLLocationAccuracyNearestTenMeters)

        manager._accuracyAuthorization = .reducedAccuracy
        await poll(until: { !monitor.isMonitoring(stopID: stop.id) })

        #expect(monitor.stage == .idle)
        #expect(monitor.permissionIssue == .preciseLocationOff)
        #expect(!manager.allowsBackgroundLocationUpdates)
        #expect(manager.desiredAccuracy == kCLLocationAccuracyHundredMeters)
    }

    @Test func `Monitoring stops automatically when maxMonitoringDuration elapses`() async {
        let manager = AuthorizableLocationManagerMock(
            updateLocation: TestData.mockSeattleLocation,
            updateHeading: TestData.mockHeading
        )
        manager._authorizationStatus = .authorizedWhenInUse
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        let service = LocationService(
            userDefaults: userDefaults,
            locationManager: manager,
            startsUpdatesOnAuthorization: false
        )
        let monitor = WatchAlightingMonitor(
            locationService: service,
            notificationClient: FakeWatchAlightingNotificationClient(),
            configuration: WatchAlightingConfiguration(maxMonitoringDuration: .milliseconds(50))
        )

        await monitor.startMonitoring(stop: makeStop())
        #expect(manager.allowsBackgroundLocationUpdates)

        await poll(until: { monitor.activeTarget == nil })

        #expect(monitor.stage == .idle)
        #expect(!manager.allowsBackgroundLocationUpdates)
        #expect(manager.desiredAccuracy == kCLLocationAccuracyHundredMeters)
    }

    @Test func `WatchAlightingNotificationDelegate handles foreground presentation`() {
        let delegate = WatchAlightingNotificationDelegate()
        #expect(delegate.responds(to: #selector(UNUserNotificationCenterDelegate.userNotificationCenter(_:willPresent:withCompletionHandler:))))
    }

    @Test func `One-shot 100 m request during monitoring preserves 10 m accuracy`() async throws {
        let manager = DeferredOneShotLocationManagerMock()
        manager._authorizationStatus = .authorizedWhenInUse
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        let service = LocationService(
            userDefaults: userDefaults,
            locationManager: manager,
            startsUpdatesOnAuthorization: false
        )
        let monitor = WatchAlightingMonitor(
            locationService: service,
            notificationClient: FakeWatchAlightingNotificationClient()
        )

        await monitor.startMonitoring(stop: makeStop())
        #expect(manager.desiredAccuracy == kCLLocationAccuracyNearestTenMeters)

        // Simulate Nearby polling with a coarser 100 m one-shot request while monitoring is active.
        let requestTask = Task {
            try await service.requestLocation(desiredAccuracy: kCLLocationAccuracyHundredMeters)
        }
        await poll(until: { manager.requestLocationCount == 1 })
        #expect(manager.accuraciesAtRequestLocation == [kCLLocationAccuracyNearestTenMeters])
        #expect(manager.desiredAccuracy == kCLLocationAccuracyNearestTenMeters)

        deliver(location(northMeters: 900, offsetSeconds: 5, accuracy: 10), to: service)
        _ = try await requestTask.value
        #expect(manager.desiredAccuracy == kCLLocationAccuracyNearestTenMeters)

        // Stopping monitoring restores the original 100 m baseline.
        monitor.stopMonitoring()
        #expect(manager.desiredAccuracy == kCLLocationAccuracyHundredMeters)
    }

    @Test func `One-shot accuracy change restores previous accuracy on resolve and cancel while continuous updates run`() async throws {
        let manager = DeferredOneShotLocationManagerMock()
        manager._authorizationStatus = .authorizedWhenInUse
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        let service = LocationService(
            userDefaults: userDefaults,
            locationManager: manager,
            startsUpdatesOnAuthorization: false
        )
        service.startUpdatingLocation()

        let requestTask = Task {
            try await service.requestLocation(desiredAccuracy: kCLLocationAccuracyNearestTenMeters)
        }
        await poll(until: { manager.requestLocationCount == 1 })
        #expect(manager.accuraciesAtRequestLocation == [kCLLocationAccuracyNearestTenMeters])
        #expect(manager.desiredAccuracy == kCLLocationAccuracyNearestTenMeters)

        deliver(location(northMeters: 900, offsetSeconds: 5, accuracy: 10), to: service)
        _ = try await requestTask.value
        #expect(manager.desiredAccuracy == kCLLocationAccuracyKilometer)

        // Cancellation also restores the prior accuracy.
        let cancelledTask = Task {
            try await service.requestLocation(desiredAccuracy: kCLLocationAccuracyNearestTenMeters)
        }
        await poll(until: { manager.requestLocationCount == 2 })
        #expect(manager.desiredAccuracy == kCLLocationAccuracyNearestTenMeters)
        cancelledTask.cancel()
        _ = try? await cancelledTask.value
        await poll(until: { manager.desiredAccuracy == kCLLocationAccuracyKilometer })
    }

    // MARK: - Helpers

    private func makeStop() -> Stop {
        Stop(
            id: "1_100",
            name: "3rd Ave & Pike St",
            direction: "S",
            location: CLLocation(latitude: targetLat, longitude: targetLon)
        )
    }

    private func location(
        northMeters: CLLocationDistance,
        offsetSeconds: TimeInterval,
        accuracy: CLLocationAccuracy = 5
    ) -> CLLocation {
        let latOffset = northMeters / 111_111.0
        return CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: targetLat + latOffset, longitude: targetLon),
            altitude: 0,
            horizontalAccuracy: accuracy,
            verticalAccuracy: 10,
            timestamp: Date().addingTimeInterval(offsetSeconds)
        )
    }

    private func deliver(_ loc: CLLocation, to service: LocationService) {
        service.locationManager(CLLocationManager(), didUpdateLocations: [loc])
    }
}

private final class FakeWatchAlightingNotificationClient: WatchAlightingNotificationClient {
    private let state = Mutex<(added: [String], removed: [String])>(([], []))
    private let authStatus: UNAuthorizationStatus

    init(authStatus: UNAuthorizationStatus = .authorized) {
        self.authStatus = authStatus
    }

    var addedIdentifiers: [String] { state.withLock { $0.added } }
    var removedIdentifiers: [String] { state.withLock { $0.removed } }

    func authorizationStatus() async -> UNAuthorizationStatus { authStatus }
    func requestAuthorization() async -> Bool { authStatus == .authorized }

    func add(_ request: UNNotificationRequest) async throws {
        state.withLock { $0.added.append(request.identifier) }
    }

    func removePendingNotificationRequests(withIdentifiers identifiers: [String]) {
        state.withLock { $0.removed.append(contentsOf: identifiers) }
    }
}

private final class DeferredAuthorizationLocationManagerMock: AuthorizableLocationManagerMock {
    var promptCount = 0

    init() {
        super.init(updateLocation: TestData.mockSeattleLocation, updateHeading: TestData.mockHeading)
    }

    override func requestWhenInUseAuthorization() {
        promptCount += 1
    }
}

private final class MutableAccuracyLocationManagerMock: AuthorizableLocationManagerMock {
    var _accuracyAuthorization: CLAccuracyAuthorization = .fullAccuracy {
        didSet {
            delegate?.locationManagerDidChangeAuthorization?(CLLocationManager())
        }
    }

    override var accuracyAuthorization: CLAccuracyAuthorization {
        _accuracyAuthorization
    }

    init() {
        super.init(updateLocation: TestData.mockSeattleLocation, updateHeading: TestData.mockHeading)
    }
}

private final class DeferredOneShotLocationManagerMock: AuthorizableLocationManagerMock {
    var accuraciesAtRequestLocation: [CLLocationAccuracy] = []

    init() {
        super.init(updateLocation: TestData.mockSeattleLocation, updateHeading: TestData.mockHeading)
    }

    override func requestLocation() {
        accuraciesAtRequestLocation.append(desiredAccuracy)
        // Record count via superclass without synchronously delivering `updateLocation`,
        // so tests can inspect in-flight `desiredAccuracy` before resolving or cancelling.
        let savedUpdate = updateLocation
        updateLocation = nil
        super.requestLocation()
        updateLocation = savedUpdate
    }
}

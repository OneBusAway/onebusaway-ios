//
//  LocationServiceOneShotTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import CoreLocation
import Testing
@testable import OBAKit
@testable import OBAKitCore

/// The watch's one-shot location path: `requestLocation(desiredAccuracy:)`
/// and the `startsUpdatesOnAuthorization` opt-out. Continuous-update behavior
/// is covered by `LocationServiceTests`.
@Suite(.serialized)
final class LocationServiceOneShotTests: OBATestCase {

    private func authorizedManager() -> MockAuthorizedLocationManager {
        MockAuthorizedLocationManager(updateLocation: TestData.mockSeattleLocation, updateHeading: TestData.mockHeading)
    }

    @Test func `requestLocation throws before authorization`() async {
        let manager = AuthorizableLocationManagerMock(updateLocation: TestData.mockSeattleLocation, updateHeading: TestData.mockHeading)
        let service = LocationService(userDefaults: userDefaults, locationManager: manager, startsUpdatesOnAuthorization: false)

        await #expect(throws: LocationServiceError.notAuthorized) {
            _ = try await service.requestLocation(desiredAccuracy: kCLLocationAccuracyHundredMeters)
        }
        #expect(manager.requestLocationCount == 0)
    }

    @Test func `requestLocation sets the accuracy and resolves with the manager's fix`() async throws {
        let manager = authorizedManager()
        let service = LocationService(userDefaults: userDefaults, locationManager: manager, startsUpdatesOnAuthorization: false)

        let fix = try await service.requestLocation(desiredAccuracy: kCLLocationAccuracyHundredMeters)

        #expect(fix === TestData.mockSeattleLocation)
        #expect(manager.desiredAccuracy == kCLLocationAccuracyHundredMeters)
        #expect(manager.requestLocationCount == 1)
        #expect(service.currentLocation === TestData.mockSeattleLocation)
    }

    @Test func `A worse fix inside the prune window still resolves and still reaches delegates`() async throws {
        let manager = authorizedManager()
        let service = LocationService(userDefaults: userDefaults, locationManager: manager, startsUpdatesOnAuthorization: false)
        let delegate = LocDelegate()
        service.addDelegate(delegate)

        // Seed an accurate fix, as a cached continuous update would.
        manager.location = TestData.mockSeattleLocation
        #expect(service.currentLocation === TestData.mockSeattleLocation)

        // The one-shot lands seconds later with far worse accuracy — the case
        // the continuous-update prune (successiveLocationComparisonWindow) swallows.
        let coarse = CLLocation(coordinate: TestData.seattleCoordinate, altitude: 100, horizontalAccuracy: 500, verticalAccuracy: 500, timestamp: Date())
        manager.oneShotLocation = coarse

        let fix = try await service.requestLocation(desiredAccuracy: kCLLocationAccuracyHundredMeters)

        #expect(fix === coarse)
        #expect(service.currentLocation === coarse)
        #expect(delegate.location === coarse)
    }

    @Test func `A manager error fails the request`() async {
        let manager = authorizedManager()
        let service = LocationService(userDefaults: userDefaults, locationManager: manager, startsUpdatesOnAuthorization: false)
        manager.nextRequestLocationError = CLError(.locationUnknown)

        do {
            _ = try await service.requestLocation(desiredAccuracy: kCLLocationAccuracyHundredMeters)
            Issue.record("Expected requestLocation to throw")
        } catch {
            #expect((error as? CLError)?.code == .locationUnknown)
        }
    }

    @Test func `Concurrent callers share one manager request`() async throws {
        let manager = authorizedManager()
        manager.deliversOneShotSynchronously = false
        let service = LocationService(userDefaults: userDefaults, locationManager: manager, startsUpdatesOnAuthorization: false)

        async let first = service.requestLocation(desiredAccuracy: kCLLocationAccuracyHundredMeters)
        async let second = service.requestLocation(desiredAccuracy: kCLLocationAccuracyHundredMeters)

        // Wait for both callers to suspend, not just the first: delivering
        // between them would resolve only one and let the other issue its own request.
        await poll(until: { service.pendingOneShotRequests.count == 2 }, "both callers never suspended")
        #expect(manager.requestLocationCount == 1)

        manager.deliverPendingOneShot()
        let (a, b) = try await (first, second)

        #expect(a === TestData.mockSeattleLocation)
        #expect(a === b)
        #expect(manager.requestLocationCount == 1)
    }

    @Test func `Stopping updates while a one-shot is pending fails the waiter with notAuthorized`() async throws {
        let manager = authorizedManager()
        manager.deliversOneShotSynchronously = false
        let service = LocationService(userDefaults: userDefaults, locationManager: manager, startsUpdatesOnAuthorization: false)

        async let fix = service.requestLocation(desiredAccuracy: kCLLocationAccuracyHundredMeters)
        await poll(until: { manager.requestLocationCount == 1 }, "the one-shot never reached the manager")

        // Revoke through the real delegate path. This mock's `authorizationStatus`
        // has no change hook, so fire the callback Core Location would send.
        manager.authorizationStatus = .denied
        manager.delegate?.locationManagerDidChangeAuthorization?(CLLocationManager())

        do {
            _ = try await fix
            Issue.record("Expected the pending one-shot to fail")
        } catch {
            #expect(error as? LocationServiceError == .notAuthorized)
        }

        // Re-authorize. The next request must reach the manager, proving the
        // single-flight guard did not get stuck behind the failed waiter.
        manager.authorizationStatus = .authorizedWhenInUse
        manager.delegate?.locationManagerDidChangeAuthorization?(CLLocationManager())

        async let second = service.requestLocation(desiredAccuracy: kCLLocationAccuracyHundredMeters)
        await poll(until: { manager.requestLocationCount == 2 }, "a later request never reached the manager")
        manager.deliverPendingOneShot()
        let secondFix = try await second
        #expect(secondFix === TestData.mockSeattleLocation)
    }

    @Test func `With startsUpdatesOnAuthorization off, a grant starts neither location nor heading`() {
        let manager = AuthorizableLocationManagerMock(updateLocation: TestData.mockSeattleLocation, updateHeading: TestData.mockHeading)
        let service = LocationService(userDefaults: userDefaults, locationManager: manager, startsUpdatesOnAuthorization: false)

        manager.requestWhenInUseAuthorization()

        #expect(service.isLocationUseAuthorized)
        #expect(manager.locationUpdatesStarted == false)
        #expect(manager.headingUpdatesStarted == false)
    }

    @Test func `With startsUpdatesOnAuthorization off, revocation still stops updates`() {
        let manager = AuthorizableLocationManagerMock(updateLocation: TestData.mockSeattleLocation, updateHeading: TestData.mockHeading)
        let service = LocationService(userDefaults: userDefaults, locationManager: manager, startsUpdatesOnAuthorization: false)
        manager.requestWhenInUseAuthorization()

        service.startUpdatingLocation()
        #expect(manager.locationUpdatesStarted)

        manager._authorizationStatus = .denied

        #expect(manager.locationUpdatesStarted == false)
    }

    @Test func `The default still starts updates on a grant`() {
        let manager = AuthorizableLocationManagerMock(updateLocation: TestData.mockSeattleLocation, updateHeading: TestData.mockHeading)
        let service = LocationService(userDefaults: userDefaults, locationManager: manager)

        manager.requestWhenInUseAuthorization()

        #expect(service.isLocationUseAuthorized)
        #expect(manager.locationUpdatesStarted)
    }

    @Test func `Already-cancelled task fails immediately without starting a Core Location request`() async {
        let manager = MockAuthorizedLocationManager(updateLocation: TestData.mockSeattleLocation, updateHeading: TestData.mockHeading)
        manager.deliversOneShotSynchronously = false
        let service = LocationService(userDefaults: userDefaults, locationManager: manager, startsUpdatesOnAuthorization: false)

        let task = Task {
            await Task.yield()
            return try await service.requestLocation(desiredAccuracy: kCLLocationAccuracyHundredMeters)
        }
        task.cancel()

        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
        #expect(service.pendingOneShotRequests.isEmpty)
        #expect(manager.requestLocationCount == 0)
    }

    @Test func `Cancelling a suspended requestLocation throws CancellationError and cleans up waiter`() async throws {
        let manager = MockAuthorizedLocationManager(updateLocation: TestData.mockSeattleLocation, updateHeading: TestData.mockHeading)
        manager.deliversOneShotSynchronously = false
        let service = LocationService(userDefaults: userDefaults, locationManager: manager, startsUpdatesOnAuthorization: false)

        let task = Task {
            try await service.requestLocation(desiredAccuracy: kCLLocationAccuracyHundredMeters)
        }
        await poll(until: { service.pendingOneShotRequests.count == 1 }, "one-shot waiter did not register")
        #expect(manager.requestLocationCount == 1)

        task.cancel()

        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
        await poll(until: { service.pendingOneShotRequests.isEmpty }, "cancelled waiter was not removed")

        // A new request after cancellation must trigger a fresh Core Location request.
        let followUp = Task {
            try await service.requestLocation(desiredAccuracy: kCLLocationAccuracyHundredMeters)
        }
        await poll(until: { service.pendingOneShotRequests.count == 1 }, "follow-up waiter did not register")
        #expect(manager.requestLocationCount == 2)
        manager.deliverPendingOneShot()
        let fix = try await followUp.value
        #expect(fix === TestData.mockSeattleLocation)
    }

    @Test func `Cancelling one concurrent caller leaves remaining waiter intact`() async throws {
        let manager = MockAuthorizedLocationManager(updateLocation: TestData.mockSeattleLocation, updateHeading: TestData.mockHeading)
        manager.deliversOneShotSynchronously = false
        let service = LocationService(userDefaults: userDefaults, locationManager: manager, startsUpdatesOnAuthorization: false)

        let first = Task {
            try await service.requestLocation(desiredAccuracy: kCLLocationAccuracyHundredMeters)
        }
        let second = Task {
            try await service.requestLocation(desiredAccuracy: kCLLocationAccuracyHundredMeters)
        }
        await poll(until: { service.pendingOneShotRequests.count == 2 }, "both waiters did not register")

        first.cancel()

        await #expect(throws: CancellationError.self) {
            _ = try await first.value
        }
        await poll(until: { service.pendingOneShotRequests.count == 1 }, "remaining waiter count mismatch")

        manager.deliverPendingOneShot()
        let fix = try await second.value
        #expect(fix === TestData.mockSeattleLocation)
        #expect(service.pendingOneShotRequests.isEmpty)
    }

    @Test func `Already-cancelled unauthorized request fails with CancellationError while active unauthorized fails with notAuthorized`() async {
        let manager = AuthorizableLocationManagerMock(updateLocation: TestData.mockSeattleLocation, updateHeading: TestData.mockHeading)
        manager._authorizationStatus = .denied
        let service = LocationService(userDefaults: userDefaults, locationManager: manager)

        let cancelledTask = Task {
            await Task.yield()
            return try await service.requestLocation(desiredAccuracy: kCLLocationAccuracyHundredMeters)
        }
        cancelledTask.cancel()

        await #expect(throws: CancellationError.self) {
            _ = try await cancelledTask.value
        }

        await #expect(throws: LocationServiceError.notAuthorized) {
            _ = try await service.requestLocation(desiredAccuracy: kCLLocationAccuracyHundredMeters)
        }
        #expect(service.pendingOneShotRequests.isEmpty)
    }

    @Test func `With continuous updates running, coarser requestLocation keeps higher accuracy and tighter restores it`() async throws {
        let manager = authorizedManager()
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.deliversOneShotSynchronously = false
        let service = LocationService(userDefaults: userDefaults, locationManager: manager, startsUpdatesOnAuthorization: false)

        service.startUpdatingLocation()
        #expect(manager.desiredAccuracy == kCLLocationAccuracyNearestTenMeters)

        // Coarser one-shot request does not downgrade continuous updates accuracy.
        async let coarserFix = service.requestLocation(desiredAccuracy: kCLLocationAccuracyHundredMeters)
        await poll(until: { manager.requestLocationCount == 1 })
        #expect(manager.desiredAccuracy == kCLLocationAccuracyNearestTenMeters)

        manager.deliverPendingOneShot()
        _ = try await coarserFix
        #expect(manager.desiredAccuracy == kCLLocationAccuracyNearestTenMeters)

        // Tighter one-shot temporarily raises accuracy and restores it on completion.
        async let tighterFix = service.requestLocation(desiredAccuracy: kCLLocationAccuracyBest)
        await poll(until: { manager.requestLocationCount == 2 })
        #expect(manager.desiredAccuracy == kCLLocationAccuracyBest)

        manager.deliverPendingOneShot()
        _ = try await tighterFix
        #expect(manager.desiredAccuracy == kCLLocationAccuracyNearestTenMeters)

        // Cancelling a tighter one-shot also restores continuous accuracy.
        let cancelledTighter = Task {
            try await service.requestLocation(desiredAccuracy: kCLLocationAccuracyBest)
        }
        await poll(until: { manager.requestLocationCount == 3 })
        #expect(manager.desiredAccuracy == kCLLocationAccuracyBest)

        cancelledTighter.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await cancelledTighter.value
        }
        await poll(until: { manager.desiredAccuracy == kCLLocationAccuracyNearestTenMeters })
    }
}

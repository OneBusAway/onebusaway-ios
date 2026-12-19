//
//  TripGetOffAlertsTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import MapKit
import OTPKit
import Testing
import UserNotifications
@testable import OBAKit
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
final class TripGetOffAlertsTests: OBATestCase {

    private typealias F = GetOffAlertFixtures

    // A two-leg trip with a transfer: 3 km on each leg, 10 minutes each, so
    // each radius is 450 m.
    private static let boardFirst = CLLocationCoordinate2D(latitude: 47.6000, longitude: -122.3300)
    private static let transfer = F.coordinate(boardFirst, metresNorth: 3_000)
    private static let boardSecond = F.coordinate(transfer, metresNorth: 50)
    private static let destination = F.coordinate(boardSecond, metresNorth: 3_000)

    private static let firstLeg = F.leg(
        from: F.place(boardFirst, stopId: "kcm:100", name: "First"),
        to: F.place(transfer, stopId: "kcm:200", name: "Transfer"),
        distance: 3_000,
        duration: 600
    )
    private static let secondLeg = F.leg(
        from: F.place(boardSecond, stopId: "kcm:300", name: "Second"),
        to: F.place(destination, stopId: "kcm:400", name: "Destination"),
        distance: 3_000,
        duration: 600
    )

    /// Every stop the trip touches, as OneBusAway names them.
    private static let stops = [
        F.stop("1_100", at: boardFirst, name: "First"),
        F.stop("1_200", at: transfer, name: "Transfer"),
        F.stop("1_300", at: boardSecond, name: "Second"),
        F.stop("1_400", at: destination, name: "Destination")
    ]

    /// Only its stop code links this planner stop to its OneBusAway stop, as
    /// with `Pierce:2485`, signed 4726. An alert keeps no code, so until the
    /// stop is looked up the button can't tell that one is set.
    private static let codedStop = F.stop("3_9001", at: transfer, code: "4726", name: "Coded")
    private static let codedLeg = F.leg(
        from: F.place(boardFirst, stopId: "Pierce:100", name: "First"),
        to: F.place(transfer, stopId: "Pierce:2485", stopCode: "4726", name: "Coded"),
        distance: 3_000,
        duration: 600
    )

    private var locationManager: AuthorizableLocationManagerMock!
    private var locationService: LocationService!
    private var store: UserDefaultsStore!
    private var tripCenter: NotificationCenter!

    /// What the rider was told, in order.
    private var notices: [String] = []

    /// The centre of every stop lookup, in order.
    private var lookups: [CLLocationCoordinate2D] = []

    override init() async throws {
        try await super.init()

        locationManager = AuthorizableLocationManagerMock(
            updateLocation: CLLocation(latitude: 47.0, longitude: -122.0),
            updateHeading: OBAMockHeading(heading: 0.0)
        )
        locationManager._authorizationStatus = .authorizedAlways
        locationService = LocationService(userDefaults: userDefaults, locationManager: locationManager)
        store = UserDefaultsStore(userDefaults: userDefaults)
        tripCenter = NotificationCenter()
    }

    // MARK: - Helpers

    private func makeManager(
        notificationStatus: @escaping ProximityAlertManager.AuthorizationStatusProvider = { .authorized }
    ) -> ProximityAlertManager {
        ProximityAlertManager(
            locationService: locationService,
            userDataStore: store,
            authorizationStatusProvider: notificationStatus,
            scheduleNotification: { _, completion in completion(nil) }
        )
    }

    /// - Parameter findStops: Stands in for the OneBusAway server. Defaults to
    ///   every stop on the trip.
    private func makeProvider(
        manager: ProximityAlertManager,
        findStops: TripGetOffAlerts.StopLookup? = nil
    ) -> TripGetOffAlerts {
        let flow = ProximityAlertFlow(
            proximityAlertManager: manager,
            locationService: locationService,
            openURL: { _ in },
            presentingController: { _ in nil }
        )
        let everyStopOnTheTrip: TripGetOffAlerts.StopLookup = { [unowned self] region in
            self.lookups.append(region.center)
            return Self.stops
        }
        return TripGetOffAlerts(
            proximityAlertManager: manager,
            flow: flow,
            locationService: locationService,
            findStops: findStops ?? everyStopOnTheTrip,
            showNotice: { [unowned self] message in self.notices.append(message) },
            notificationCenter: tripCenter
        )
    }

    private func endTrip() {
        tripCenter.post(name: Notifications.tripEnded, object: nil)
    }

    /// Puts the rider `metres` north of `coordinate`.
    private func moveRider(to coordinate: CLLocationCoordinate2D, metresNorth metres: Double = 0) {
        let point = F.coordinate(coordinate, metresNorth: metres)
        locationService.locationManager(CLLocationManager(), didUpdateLocations: [CLLocation(latitude: point.latitude, longitude: point.longitude)])
    }

    private var storedStopIDs: [StopID] {
        store.proximityAlerts.map(\.stopID).sorted()
    }

    // MARK: - State

    @Test func `With no alert set, the state is off`() {
        let provider = makeProvider(manager: makeManager())

        #expect(provider.getOffAlertState(for: Self.firstLeg) == .off)
        #expect(provider.getOffAlertState(for: Self.secondLeg) == .off)
    }

    @Test func `A walking leg has no alert`() {
        let provider = makeProvider(manager: makeManager())
        let walk = F.leg(
            from: F.place(Self.transfer),
            to: F.place(Self.boardSecond, stopId: "kcm:300"),
            distance: 50,
            duration: 60,
            transit: false
        )

        #expect(provider.getOffAlertState(for: walk) == .unavailable)
        #expect(provider.toggle(for: walk) == nil)
        #expect(store.proximityAlerts.isEmpty)
    }

    /// iOS sends no entry for a region the device is already inside.
    @Test func `Inside the radius, the state is unavailable`() {
        let provider = makeProvider(manager: makeManager())

        moveRider(to: Self.transfer, metresNorth: -400)
        #expect(provider.getOffAlertState(for: Self.firstLeg) == .unavailable)

        moveRider(to: Self.transfer, metresNorth: -500)
        #expect(provider.getOffAlertState(for: Self.firstLeg) == .off)
    }

    @Test func `An alert set on the Stop page shows as on`() async throws {
        let manager = makeManager()
        let provider = makeProvider(manager: manager)

        let result = await manager.createProximityAlert(for: Self.stops[1])
        guard case .activated = result else {
            Issue.record("Expected the Stop page's alert to be set, got \(result)")
            return
        }

        #expect(provider.getOffAlertState(for: Self.firstLeg) == .on)
        #expect(provider.getOffAlertState(for: Self.secondLeg) == .off)
    }

    // MARK: - Toggling

    @Test func `On, then off`() async throws {
        let provider = makeProvider(manager: makeManager())

        let tap = try #require(provider.toggle(for: Self.firstLeg))
        #expect(provider.getOffAlertState(for: Self.firstLeg) == .working)
        await tap.value

        #expect(storedStopIDs == ["1_200"])
        #expect(provider.getOffAlertState(for: Self.firstLeg) == .on)
        #expect(notices.count == 1)
        #expect(notices.last?.contains("Transfer") == true)

        // Off needs no lookup.
        #expect(provider.toggle(for: Self.firstLeg) == nil)

        #expect(store.proximityAlerts.isEmpty)
        #expect(provider.getOffAlertState(for: Self.firstLeg) == .off)
        #expect(lookups.count == 1)
        #expect(notices.count == 2)
    }

    @Test func `The alert uses the leg's radius`() async throws {
        let provider = makeProvider(manager: makeManager())

        await provider.toggle(for: Self.firstLeg)?.value

        let alert = try #require(store.proximityAlerts.first)
        #expect(abs(alert.radiusMeters - 450) < 1)
    }

    /// Decision 4: the alert is where the rider gets off, on every leg.
    @Test func `Each leg of a transfer gets its alert where it ends`() async throws {
        let provider = makeProvider(manager: makeManager())

        await provider.toggle(for: Self.firstLeg)?.value
        await provider.toggle(for: Self.secondLeg)?.value

        #expect(storedStopIDs == ["1_200", "1_400"])
        #expect(lookups.map(\.latitude) == [Self.transfer.latitude, Self.destination.latitude])
        #expect(provider.getOffAlertState(for: Self.firstLeg) == .on)
        #expect(provider.getOffAlertState(for: Self.secondLeg) == .on)
    }

    @Test func `A second tap while the first runs is ignored`() async throws {
        let gate = Gate()
        let provider = makeProvider(manager: makeManager()) { [unowned self] region in
            self.lookups.append(region.center)
            await gate.wait()
            return Self.stops
        }

        let tap = try #require(provider.toggle(for: Self.firstLeg))
        try await gate.waitUntilHeld()

        #expect(provider.getOffAlertState(for: Self.firstLeg) == .working)
        #expect(provider.toggle(for: Self.firstLeg) == nil)

        gate.open()
        await tap.value

        #expect(lookups.count == 1)
        #expect(storedStopIDs == ["1_200"])
    }

    @Test func `Inside the radius, a tap says so and sets nothing`() {
        let provider = makeProvider(manager: makeManager())
        moveRider(to: Self.transfer, metresNorth: -100)

        #expect(provider.toggle(for: Self.firstLeg) == nil)

        #expect(notices == [TripGetOffAlerts.alreadyNearText])
        #expect(lookups.isEmpty)
        #expect(store.proximityAlerts.isEmpty)
    }

    /// The tap-time check passed, then the rider came inside the radius while
    /// the stop was looked up.
    @Test func `Coming inside the radius during the lookup sets nothing`() async throws {
        let provider = makeProvider(manager: makeManager()) { [unowned self] _ in
            self.moveRider(to: Self.transfer, metresNorth: -100)
            return Self.stops
        }
        moveRider(to: Self.transfer, metresNorth: -500)

        await provider.toggle(for: Self.firstLeg)?.value

        #expect(notices == [TripGetOffAlerts.alreadyNearText])
        #expect(store.proximityAlerts.isEmpty)
    }

    @Test func `Staying outside the radius during the lookup sets the alert`() async throws {
        let provider = makeProvider(manager: makeManager()) { [unowned self] _ in
            self.moveRider(to: Self.transfer, metresNorth: -460)
            return Self.stops
        }
        moveRider(to: Self.transfer, metresNorth: -500)

        await provider.toggle(for: Self.firstLeg)?.value

        #expect(storedStopIDs == ["1_200"])
        #expect(!notices.contains(TripGetOffAlerts.alreadyNearText))
    }

    /// A device that monitors at most 150 m watches a 150 m region for this
    /// 450 m leg. 300 m away is outside it, so the alert can still fire.
    @Test func `Both checks use the radius the device will monitor`() async throws {
        locationManager.maximumRegionMonitoringDistance = 150
        let provider = makeProvider(manager: makeManager())
        moveRider(to: Self.transfer, metresNorth: -300)

        #expect(provider.getOffAlertState(for: Self.firstLeg) == .off)
        await provider.toggle(for: Self.firstLeg)?.value

        #expect(storedStopIDs == ["1_200"])
    }

    /// The region is centred on the matched OneBusAway stop, here 90 m north of
    /// the planner's. The rider is 520 m from the planner's stop, outside its
    /// 450 m, but 430 m from the matched one.
    @Test func `The last check measures to the stop the alert is centred on`() async throws {
        let matched = F.coordinate(Self.transfer, metresNorth: 90)
        let provider = makeProvider(manager: makeManager()) { _ in
            [F.stop("1_200", at: matched, name: "Transfer")]
        }
        moveRider(to: Self.transfer, metresNorth: 520)

        await provider.toggle(for: Self.firstLeg)?.value

        #expect(notices == [TripGetOffAlerts.alreadyNearText])
        #expect(store.proximityAlerts.isEmpty)
    }

    /// A 60 m leg: half of it is 30 m, and the alert is armed at its 50 m floor.
    private static let shortLegEnd = F.coordinate(boardFirst, metresNorth: 60)
    private static let shortLeg = F.leg(
        from: F.place(boardFirst, stopId: "kcm:100", name: "First"),
        to: F.place(shortLegEnd, stopId: "kcm:500", name: "Next"),
        distance: 60,
        duration: 30
    )

    private func makeShortLegProvider(duringLookup: (() -> Void)? = nil) -> TripGetOffAlerts {
        makeProvider(manager: makeManager()) { _ in
            duringLookup?()
            return [F.stop("1_500", at: Self.shortLegEnd, name: "Next")]
        }
    }

    /// 45 m from the stop is outside half the leg but inside the 50 m region
    /// the alert would be armed with, so the alert could never fire.
    @Test func `On a leg under 100 m, 45 m from the stop is already near`() {
        let provider = makeShortLegProvider()
        moveRider(to: Self.shortLegEnd, metresNorth: -45)

        #expect(provider.getOffAlertState(for: Self.shortLeg) == .unavailable)
        #expect(provider.toggle(for: Self.shortLeg) == nil)

        #expect(notices == [TripGetOffAlerts.alreadyNearText])
        #expect(store.proximityAlerts.isEmpty)
    }

    @Test func `On a leg under 100 m, coming 45 m from the stop during the lookup sets nothing`() async throws {
        let provider = makeShortLegProvider { [unowned self] in
            self.moveRider(to: Self.shortLegEnd, metresNorth: -45)
        }
        moveRider(to: Self.shortLegEnd, metresNorth: -55)

        await provider.toggle(for: Self.shortLeg)?.value

        #expect(notices == [TripGetOffAlerts.alreadyNearText])
        #expect(store.proximityAlerts.isEmpty)
    }

    @Test func `On a leg under 100 m, 55 m from the stop sets the 50 m alert the checks measured`() async throws {
        let provider = makeShortLegProvider()
        moveRider(to: Self.shortLegEnd, metresNorth: -55)

        #expect(provider.getOffAlertState(for: Self.shortLeg) == .off)
        await provider.toggle(for: Self.shortLeg)?.value

        #expect(store.proximityAlerts.map(\.stopID) == ["1_500"])
        #expect(store.proximityAlerts.map(\.radiusMeters) == [ProximityAlert.minimumRadiusMeters])
    }

    // MARK: - Failures

    @Test func `A failed lookup says so and sets nothing`() async throws {
        let provider = makeProvider(manager: makeManager()) { _ in
            throw TripGetOffAlerts.StopLookupError.noAPIService
        }

        await provider.toggle(for: Self.firstLeg)?.value

        #expect(notices == [ProximityAlertFlow.proximityAlertSetFailedText])
        #expect(store.proximityAlerts.isEmpty)
        #expect(provider.getOffAlertState(for: Self.firstLeg) == .off)
    }

    /// Decision 5: never a guess.
    @Test func `No matching stop says so and sets nothing`() async throws {
        let provider = makeProvider(manager: makeManager()) { _ in
            [F.stop("1_999", at: Self.transfer)]
        }

        await provider.toggle(for: Self.firstLeg)?.value

        #expect(notices == [ProximityAlertFlow.proximityAlertSetFailedText])
        #expect(store.proximityAlerts.isEmpty)
    }

    // MARK: - Matched by code

    /// Sets an alert on ``codedStop`` the way the Stop page does, and returns a
    /// provider whose lookup finds that stop.
    private func alertSetOnTheStopPageForTheCodedStop() async throws -> (TripGetOffAlerts, ProximityAlert) {
        let manager = makeManager()
        let provider = makeProvider(manager: manager) { _ in [Self.codedStop] }

        let result = await manager.createProximityAlert(for: Self.codedStop)
        guard case .activated(let alert) = result else {
            throw Failure("Expected the Stop page's alert to be set, got \(result)")
        }
        try #require(provider.getOffAlertState(for: Self.codedLeg) == .off)
        return (provider, alert)
    }

    /// The button reads off while an alert is set, so the tap means "set". It
    /// must not take the rider's alert down.
    @Test func `A tap on a stop matched by code keeps the alert already set there`() async throws {
        let (provider, existing) = try await alertSetOnTheStopPageForTheCodedStop()

        await provider.toggle(for: Self.codedLeg)?.value

        #expect(store.proximityAlerts.map(\.id) == [existing.id])
        #expect(provider.getOffAlertState(for: Self.codedLeg) == .on)
        #expect(notices.isEmpty)
    }

    @Test func `End Trip keeps an alert the trip found already set`() async throws {
        let (provider, existing) = try await alertSetOnTheStopPageForTheCodedStop()
        await provider.toggle(for: Self.codedLeg)?.value

        endTrip()

        #expect(store.proximityAlerts.map(\.id) == [existing.id])
    }

    // MARK: - End Trip

    /// Decision 6.
    @Test func `End Trip cancels this trip's alerts and keeps the Stop page's`() async throws {
        let manager = makeManager()
        let provider = makeProvider(manager: manager)

        let stopPage = await manager.createProximityAlert(for: Self.stops[1])
        guard case .activated = stopPage else {
            Issue.record("Expected the Stop page's alert to be set, got \(stopPage)")
            return
        }
        await provider.toggle(for: Self.secondLeg)?.value
        try #require(storedStopIDs == ["1_200", "1_400"])

        endTrip()

        #expect(storedStopIDs == ["1_200"])
        #expect(provider.getOffAlertState(for: Self.firstLeg) == .on)
        #expect(provider.getOffAlertState(for: Self.secondLeg) == .off)
    }

    @Test func `End Trip during the stop lookup sets nothing`() async throws {
        let statusChecks = SendableBox(0)
        let manager = makeManager {
            statusChecks.value += 1
            return .authorized
        }
        let provider = makeProvider(manager: manager) { [unowned self] _ in
            self.endTrip()
            return Self.stops
        }

        await provider.toggle(for: Self.firstLeg)?.value

        // The flow is never started: not even a permission is checked.
        #expect(statusChecks.value == 0)
        #expect(store.proximityAlerts.isEmpty)
        #expect(locationManager.monitoredRegions.isEmpty)
        #expect(notices.isEmpty)
        #expect(provider.getOffAlertState(for: Self.firstLeg) == .off)
    }

    /// The manager awaits the notification status and then arms in one go, so
    /// a trip ending inside that await still gets an alert back. It must not
    /// stay, and the rider must not be told it was set.
    @Test func `End Trip while the alert is being armed leaves none set`() async throws {
        let calls = SendableBox(0)
        let center = SendableBox(tripCenter!)
        let manager = makeManager {
            calls.value += 1
            // The first call is the authorization step; the second is inside
            // `createProximityAlert`.
            if calls.value == 2 {
                await MainActor.run {
                    center.value.post(name: Notifications.tripEnded, object: nil)
                }
            }
            return .authorized
        }
        let provider = makeProvider(manager: manager)

        await provider.toggle(for: Self.firstLeg)?.value

        #expect(calls.value == 2)
        #expect(store.proximityAlerts.isEmpty)
        #expect(locationManager.monitoredRegions.isEmpty)
        #expect(notices.isEmpty)
    }

    @Test func `After End Trip, a new tap works`() async throws {
        let provider = makeProvider(manager: makeManager())

        await provider.toggle(for: Self.firstLeg)?.value
        endTrip()
        try #require(store.proximityAlerts.isEmpty)

        await provider.toggle(for: Self.firstLeg)?.value

        #expect(storedStopIDs == ["1_200"])
    }
}

private struct Failure: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}

/// Holds a suspended stop lookup until the test opens it.
@MainActor
private final class Gate {
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        await withCheckedContinuation { continuation = $0 }
    }

    func open() {
        continuation?.resume()
        continuation = nil
    }

    /// Lets the tap run until it is suspended here.
    func waitUntilHeld() async throws {
        for _ in 0..<1_000 where continuation == nil {
            await Task.yield()
        }
        try #require(continuation != nil, "The lookup never reached the gate.")
    }
}

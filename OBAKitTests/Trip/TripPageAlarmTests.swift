//
//  TripPageAlarmTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Testing
import UIKit
@testable import OBAKitCore
@testable import OBAKit

/// The trip page always said "Add alarm", even with one set, so activating it
/// again made a second alarm, and the first couldn't be removed from here.
@MainActor
@Suite(.serialized)
final class TripPageAlarmTests: OBATestCase {

    private var queue: OperationQueue!
    private var window: UIWindow?

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        window?.rootViewController?.dismiss(animated: false)
        window?.rootViewController = nil
        window?.isHidden = true
        queue.cancelAllOperations()
    }

    private func makeApplication() -> Application {
        let app = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        app.regionsService.currentRegion = Fixtures.pugetSoundRegion
        return app
    }

    private func makePresentedPage(
        alarmStatusCode: Int
    ) throws -> (app: Application, page: TripPageViewController, departure: ArrivalDeparture) {
        let loader = MockDataLoader(testName: name, onUnmatchedRequest: MockDataLoader.throwOnUnmatchedRequest)
        Fixtures.stubAllAgencyAlerts(dataLoader: loader)
        let alarmData = alarmStatusCode == 200 ? Fixtures.loadData(file: "create_alarm.json") : Data()
        loader.mock(data: alarmData, statusCode: alarmStatusCode) { request in
            request.httpMethod == "POST" && (request.url?.path.hasSuffix("/alarms") ?? false)
        }

        let app = buildApplication(queue: queue, dataLoader: loader)
        app.pushService = PushService(serviceProvider: MockPushServiceProvider(), delegate: app)
        app.regionsService.currentRegion = Fixtures.pugetSoundRegion

        // `makeOnScreenPage`'s fixture has 2018 departures; `alarmBuilder(_:alarmCreated:)`
        // copies `arrivalDeparture.arrivalDepartureDate` into the alarm's `tripDate`, and
        // `render()` then prunes expired alarms. Build a future-dated page (and hand the
        // same departure to `AlarmBuilder`) so the alarm survives `deleteExpiredAlarms()`.
        let stopArrivals = try Fixtures.loadRESTAPIPayload(
            type: StopArrivals.self,
            fileName: "arrivals-and-departures-for-stop-1_10914.json"
        )
        let baseDeparture = try #require(stopArrivals.arrivalsAndDepartures.first)
        let page = TripPageViewController(
            application: app,
            arrivalDeparture: Self.futureDeparture(from: baseDeparture),
            originTitle: TripPageFixture.originTitle
        )
        let departure = try #require(page.viewModel.tripConvertible.arrivalDeparture)

        let window = UIWindow(windowScene: try testWindowScene())
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = page
        window.isHidden = false
        window.layoutIfNeeded()
        self.window = window

        return (app, page, departure)
    }

    /// `ArrivalDeparture`'s scheduled/predicted times are immutable, so produce a
    /// shifted copy whose `arrivalDepartureDate` is in the future. `render()`
    /// reaches `lookUpAlarm()` → `deleteExpiredAlarms()`, which drops alarms whose
    /// `tripDate` (set from `arrivalDepartureDate`) is before now. The shifted
    /// `scheduled*`/`predicted*` times are moved by the same `offset`; everything
    /// else — including loaded `route`/`stop`/`trip` references — is preserved.
    private static func futureDeparture(from base: ArrivalDeparture, secondsFromNow: TimeInterval = 900) -> ArrivalDeparture {
        let offset = Date().timeIntervalSince(base.scheduledDeparture) + secondsFromNow
        return ArrivalDeparture(
            arrivalEnabled: base.arrivalEnabled,
            blockTripSequence: base.blockTripSequence,
            departureEnabled: base.departureEnabled,
            distanceFromStop: base.distanceFromStop,
            frequency: base.frequency,
            lastUpdated: base.lastUpdated,
            numberOfStopsAway: base.numberOfStopsAway,
            predicted: base.predicted,
            predictedArrival: base.predictedArrival?.addingTimeInterval(offset),
            predictedDeparture: base.predictedDeparture?.addingTimeInterval(offset),
            routeID: base.routeID,
            route: base.route,
            routeLongName: base._routeLongName,
            routeShortName: base._routeShortName,
            scheduledArrival: base.scheduledArrival.addingTimeInterval(offset),
            scheduledDeparture: base.scheduledDeparture.addingTimeInterval(offset),
            serviceDate: base.serviceDate,
            situationIDs: base.situationIDs,
            serviceAlerts: base.serviceAlerts,
            status: base.status,
            stopID: base.stopID,
            stop: base.stop,
            stopSequence: base.stopSequence,
            totalStopsInTrip: base.totalStopsInTrip,
            tripHeadsign: base._tripHeadsign,
            tripID: base.tripID,
            trip: base.trip,
            tripStatus: base.tripStatus,
            vehicleID: base.vehicleID,
            regionIdentifier: base.regionIdentifier,
            occupancyStatus: base.occupancyStatus,
            historicalOccupancyStatus: base.historicalOccupancyStatus
        )
    }

    private func showBulletin(_ builder: AlarmBuilder, above page: TripPageViewController) async {
        await withCheckedContinuation { continuation in
            builder.bulletinManager.showBulletin(above: page, animated: false) {
                continuation.resume()
            }
        }
    }

    private func addAlarm(for departure: ArrivalDeparture, in app: Application) throws {
        let region = try #require(app.currentRegion)
        let alarm = try Fixtures.loadAlarm()
        alarm.deepLink = ArrivalDepartureDeepLink(arrivalDeparture: departure, regionID: region.regionIdentifier)
        // In the future, so it isn't pruned as expired.
        alarm.set(tripDate: Date(timeIntervalSinceNow: 900), alarmOffset: 5)
        app.userDataStore.add(alarm: alarm)
    }

    @Test func `The alarm button knows when an alarm is set`() throws {
        let app = makeApplication()

        let before = try TripPageFixture.makeOnScreenPage(application: app)
        #expect(!before.rootView.hasAlarm)

        try addAlarm(for: try #require(before.viewModel.tripConvertible.arrivalDeparture), in: app)

        let after = try TripPageFixture.makeOnScreenPage(application: app)
        #expect(after.rootView.hasAlarm)
    }

    /// An alarm for some other departure isn't this one's.
    @Test func `An alarm for another departure doesn't count`() throws {
        let app = makeApplication()
        let other = try #require(Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: "arrivals-and-departures_1_1121.json").arrivalsAndDepartures.first)
        try addAlarm(for: other, in: app)

        let page = try TripPageFixture.makeOnScreenPage(application: app)
        #expect(!page.rootView.hasAlarm)
    }

    @Test func `Alarm creation error waits for bulletin dismissal before presenting error alert`() async throws {
        let (app, page, departure) = try makePresentedPage(alarmStatusCode: 500)
        let builder = AlarmBuilder(arrivalDeparture: departure, application: app, delegate: page)

        await showBulletin(builder, above: page)
        try #require(builder.bulletinManager.isShowingBulletin)

        await builder.createAlarm(minutes: 5)

        await poll(
            until: { !builder.bulletinManager.isShowingBulletin && page.presentedViewController is UIAlertController },
            "Expected alarm error alert on TripPageViewController after bulletin dismissed"
        )
        let alert = try #require(page.presentedViewController as? UIAlertController)
        #expect(alert.title == Strings.error)
    }

    @Test func `Live Activity failure after alarm creation waits for bulletin dismissal before presenting error alert`() async throws {
        struct LiveActivityFailure: Error {}

        let (app, page, departure) = try makePresentedPage(alarmStatusCode: 200)
        page.liveActivitiesEnabled = { true }
        page.startProminentLiveActivity = { _, _ in throw LiveActivityFailure() }

        let builder = AlarmBuilder(arrivalDeparture: departure, application: app, delegate: page)
        try #require(builder.trackOnLockScreen)

        await showBulletin(builder, above: page)
        try #require(builder.bulletinManager.isShowingBulletin)

        await builder.createAlarm(minutes: 5)

        await poll(
            until: { !builder.bulletinManager.isShowingBulletin && page.presentedViewController is UIAlertController },
            "Expected Live Activity error alert on TripPageViewController after bulletin dismissed"
        )
        #expect(app.userDataStore.alarms.count == 1)
        let alert = try #require(page.presentedViewController as? UIAlertController)
        #expect(alert.title == OBAKit.OBALoc("live_activity.error.title", value: "Unable to Start Tracking", comment: "Alert title when Live Activity fails to start"))
    }
}

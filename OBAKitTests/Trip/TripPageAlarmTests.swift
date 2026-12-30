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
    /// Each test's own presenter for the alarm picker, so no card outlives it.
    private let presenter = PromptCardPresenter()

    /// How long to wait for an error alert, on a CI runner that can stretch the picker's exit
    /// many times over. The builder waits as long for the picker: at its usual two seconds it
    /// gives up on a slow runner and lets the alert go up under the picker, as it's meant to.
    private static let alertTimeout: Duration = .seconds(30)

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        presenter.dismiss(animated: false)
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

    private func makeBuilder(for departure: ArrivalDeparture, app: Application, page: TripPageViewController) throws -> AlarmBuilder {
        let builder = AlarmBuilder(arrivalDeparture: departure, application: app, delegate: page, presenter: presenter, dismissalTimeout: Self.alertTimeout)
        builder.showPicker(in: try testWindowScene())
        try #require(builder.isShowingPicker)
        return builder
    }

    /// Whether the picker was still up when an alert first showed on `page`, or nil if none
    /// did. Read at that moment, not after waiting for both: an alert that went up under the
    /// picker would pass a wait for "picker gone and alert up" once the picker left.
    private func pickerVisibilityWhenAlertAppears(on page: UIViewController, builder: AlarmBuilder) async -> Bool? {
        var pickerShowing: Bool?
        await poll(
            until: {
                guard page.presentedViewController is UIAlertController else { return false }
                pickerShowing = builder.isShowingPicker
                return true
            },
            timeout: Self.alertTimeout,
            "Expected an error alert on TripPageViewController"
        )
        return pickerShowing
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

    @Test func `Alarm creation error waits for the picker to leave before presenting error alert`() async throws {
        let (app, page, departure) = try makePresentedPage(alarmStatusCode: 500)
        let builder = try makeBuilder(for: departure, app: app, page: page)

        await builder.createAlarm(minutes: 5)

        let pickerShowingAtAlert = await pickerVisibilityWhenAlertAppears(on: page, builder: builder)
        #expect(pickerShowingAtAlert == false, "The error alert went up under the picker")
        let alert = try #require(page.presentedViewController as? UIAlertController)
        #expect(alert.title == Strings.error)
    }

    @Test func `Live Activity failure after alarm creation waits for the picker to leave before presenting error alert`() async throws {
        struct LiveActivityFailure: Error {}

        let (app, page, departure) = try makePresentedPage(alarmStatusCode: 200)
        page.liveActivitiesEnabled = { true }
        page.startProminentLiveActivity = { _, _ in throw LiveActivityFailure() }

        let builder = try makeBuilder(for: departure, app: app, page: page)
        try #require(builder.trackOnLockScreen)

        await builder.createAlarm(minutes: 5)

        let pickerShowingAtAlert = await pickerVisibilityWhenAlertAppears(on: page, builder: builder)
        #expect(pickerShowingAtAlert == false, "The Live Activity error alert went up under the picker")
        #expect(app.userDataStore.alarms.count == 1)
        let alert = try #require(page.presentedViewController as? UIAlertController)
        #expect(alert.title == OBAKit.OBALoc("live_activity.error.title", value: "Unable to Start Tracking", comment: "Alert title when Live Activity fails to start"))
    }

    /// Add Alarm closes the picker before the server answers, and until it does the alarm
    /// button still offers a new alarm, through a spinner that lets touches by. A second
    /// picker had a guard of its own, so both requests went through: two alarms.
    @Test(.timeLimit(.minutes(1)))
    func `The alarm button opens no second picker while an alarm is being created`() async throws {
        let loader = MockDataLoader(testName: name, onUnmatchedRequest: MockDataLoader.throwOnUnmatchedRequest)
        Fixtures.stubAllAgencyAlerts(dataLoader: loader)
        loader.mock(data: Fixtures.loadData(file: "create_alarm.json")) { request in
            request.httpMethod == "POST" && (request.url?.path.hasSuffix("/alarms") ?? false)
        }
        let gate = GatedDataLoader(loader, gating: { $0.httpMethod == "POST" })
        let app = buildApplication(queue: queue, dataLoader: loader, transport: gate)
        app.pushService = PushService(serviceProvider: MockPushServiceProvider(), delegate: app)
        app.regionsService.currentRegion = Fixtures.pugetSoundRegion
        let host = UIViewController()
        let window = UIWindow(windowScene: try testWindowScene())
        window.rootViewController = host
        window.isHidden = false
        self.window = window
        let presenter = TripPageActionPresenter(application: app, presentingController: { host })
        defer { PromptCardPresenter.shared.dismiss(animated: false) }

        let stopArrivals = try Fixtures.loadRESTAPIPayload(
            type: StopArrivals.self,
            fileName: "arrivals-and-departures-for-stop-1_10914.json"
        )
        let departure = Self.futureDeparture(from: try #require(stopArrivals.arrivalsAndDepartures.first))
        try #require(presenter.canCreateAlarm(for: departure))

        // Through the builder, as Add Alarm does: the card itself needs a foreground-active
        // scene, which a CI runner's test host doesn't have.
        presenter.toggleAlarm(for: departure)
        let builder = try #require(presenter.alarmBuilder)
        let creating = Task { await builder.createAlarm(minutes: 5) }
        await gate.waitForRequest()

        presenter.toggleAlarm(for: departure)
        // A Bool, not the builders: a failing `#expect` would reflect the departure they
        // hold, whose failure output traps.
        let secondBuilder = presenter.alarmBuilder
        let secondPickerOpened = secondBuilder !== builder
        #expect(!secondPickerOpened, "A second picker opened while the first alarm was pending")
        // Do what the rider would with a second picker, so the test shows the outcome too.
        if secondPickerOpened, let secondBuilder {
            Task { await secondBuilder.createAlarm(minutes: 5) }
        }

        gate.releaseRequest()
        await creating.value
        await poll(until: { presenter.existingAlarm != nil }, "The alarm was never created")
        #expect(app.userDataStore.alarms.count == 1)
    }

    /// On an iPad with two windows the button can be pressed again while the card is up in the
    /// other. A second builder used to take the first one's place, and the card's Add Alarm
    /// then did nothing.
    @Test(.timeLimit(.minutes(1)))
    func `The alarm button leaves an open picker's Add Alarm working`() async throws {
        let (app, _, departure) = try makePresentedPage(alarmStatusCode: 200)
        let host = UIViewController()
        let presenter = TripPageActionPresenter(application: app, presentingController: { host })
        let cards = PromptCardPresenter.shared
        defer { cards.dismiss(animated: false) }

        presenter.toggleAlarm(for: departure)
        // On any scene: a CI runner's test host has no foreground-active one, so there the
        // card isn't up yet. Where it is, this does nothing.
        presenter.alarmBuilder?.showPicker(in: try testWindowScene())
        let addAlarm = try #require(cards.card?.primary)

        presenter.toggleAlarm(for: departure)
        cards.press(addAlarm)

        await poll(until: { presenter.existingAlarm != nil }, "Add Alarm on the open card created no alarm")
        #expect(app.userDataStore.alarms.count == 1)
    }
}

//
//  AlarmBuilderTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

/// What happens when the rider opens the alarm picker and taps Add Alarm. The
/// lead times on offer and the Track on Lock Screen switch are covered by
/// `AlarmTimePickerModelTests`; these tests start from the card, or from the
/// lead time it hands to `createAlarm(minutes:)`.
@MainActor
@Suite(.serialized)
final class AlarmBuilderTests: OBATestCase {

    private var queue: OperationQueue!

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    /// Records what the builder reports. Dismisses the HUD the way the real
    /// delegates do, since the builder hands it over with each call.
    private final class RecordingDelegate: NSObject, AlarmBuilderDelegate {
        var created: [Alarm] = []
        var errors: [Error] = []

        func alarmBuilder(_ alarmBuilder: AlarmBuilder, alarmCreated alarm: Alarm) {
            created.append(alarm)
            LoadingOverlayPresenter.dismiss()
        }

        func alarmBuilder(_ alarmBuilder: AlarmBuilder, error: Error) {
            errors.append(error)
            LoadingOverlayPresenter.dismiss()
        }
    }

    /// The bodies of the alarm requests the sidecar received. Written by the
    /// loader's matcher before it responds and read after the `await` returns.
    private final class AlarmRequests: @unchecked Sendable {
        nonisolated(unsafe) var bodies: [String] = []
    }

    /// Stubs the sidecar's alarm endpoint, answering with `statusCode`.
    private func stubAlarms(_ loader: MockDataLoader, statusCode: Int = 200) -> AlarmRequests {
        let requests = AlarmRequests()
        let data = statusCode == 200 ? Fixtures.loadData(file: "create_alarm.json") : Data()
        loader.mock(data: data, statusCode: statusCode) { request in
            guard request.httpMethod == "POST", request.url?.path.hasSuffix("/alarms") ?? false else {
                return false
            }
            requests.bodies.append(request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? "")
            return true
        }
        return requests
    }

    /// An app in Puget Sound, whose region has a sidecar, so `obacoService`
    /// exists. `withPushService` stands in for what launch sets up.
    private func buildApp(_ loader: MockDataLoader, withPushService: Bool = true) throws -> Application {
        Fixtures.stubAllAgencyAlerts(dataLoader: loader)
        let app = buildApplication(queue: queue, dataLoader: loader)
        if withPushService {
            app.pushService = PushService(serviceProvider: MockPushServiceProvider(), delegate: app)
        }
        try #require(app.currentRegion != nil)
        try #require(app.obacoService != nil)
        return app
    }

    private func departure() throws -> ArrivalDeparture {
        try Fixtures.loadRESTAPIPayload(type: ArrivalDeparture.self, fileName: "arrival-and-departure-for-stop-1_11420.json")
    }

    /// A departure `minutesAway` from now, plus 30 seconds so the whole-minute count
    /// doesn't slip while the test runs. It has no references, so its `trip` is nil:
    /// keep builders out of `#expect`, whose failure output would print the departure
    /// and trap on that nil.
    private func upcomingDeparture(minutesAway: Int = 30) throws -> ArrivalDeparture {
        // `Fixtures.arrivalDeparture` takes seconds since the 2001 reference date.
        let time = Int(Date().timeIntervalSinceReferenceDate) + minutesAway * 60 + 30
        return try Fixtures.arrivalDeparture(predicted: false, scheduledArrival: time, scheduledDeparture: time)
    }

    /// A card that isn't the alarm picker, for checking the builder leaves it alone.
    private var otherCard: PromptCard {
        PromptCard(title: "Change Region?", secondary: PromptCard.Action(title: "Dismiss") {})
    }

    /// The form-encoded value of `key` in a request body.
    private func value(_ key: String, in body: String) -> String? {
        URLComponents(string: "?" + body)?.queryItems?.first { $0.name == key }?.value
    }

    // MARK: - Tests

    @Test func `Adding an alarm posts the chosen lead time and links the alarm to the trip`() async throws {
        let loader = MockDataLoader(testName: name)
        let requests = stubAlarms(loader)
        let app = try buildApp(loader)
        let departure = try departure()
        let delegate = RecordingDelegate()
        let builder = AlarmBuilder(arrivalDeparture: departure, application: app, delegate: delegate)

        await builder.createAlarm(minutes: 7)

        #expect(requests.bodies.count == 1)
        let body = try #require(requests.bodies.first)
        #expect(value("seconds_before", in: body).flatMap(Double.init) == 420)
        #expect(value("trip_id", in: body) == departure.tripID)

        #expect(delegate.errors.isEmpty)
        let alarm = try #require(delegate.created.first)
        #expect(alarm.alarmDate == departure.arrivalDepartureDate.addingTimeInterval(-420))
        #expect(alarm.deepLink?.tripID == departure.tripID)
        #expect(alarm.deepLink?.regionID == app.currentRegion?.regionIdentifier)
    }

    /// The delegate is weak and the spinner lets touches through, so the page
    /// that stores a new alarm can be gone by the time the server answers.
    @Test func `An alarm created after its page has gone is still stored`() async throws {
        let loader = MockDataLoader(testName: name)
        let requests = stubAlarms(loader)
        let app = try buildApp(loader)
        let builder = AlarmBuilder(arrivalDeparture: try departure(), application: app, delegate: nil)
        defer { LoadingOverlayPresenter.dismiss() }
        try #require(app.userDataStore.alarms.isEmpty)

        await builder.createAlarm(minutes: 7)

        #expect(requests.bodies.count == 1)
        #expect(app.userDataStore.alarms.count == 1)
    }

    /// The page also deletes the alarm a changed one replaces. With the page
    /// gone, the earlier alarm on the same departure must still go, or it fires
    /// with nothing left in the app to cancel it from.
    @Test(.timeLimit(.minutes(1)))
    func `An alarm changed after its page has gone replaces the earlier one`() async throws {
        let loader = MockDataLoader(testName: name)
        _ = stubAlarms(loader)
        loader.mock(data: Data()) { request in
            request.httpMethod == "DELETE" && (request.url?.path.hasSuffix("/alarms/1") ?? false)
        }
        let app = try buildApp(loader)
        let departure = try departure()
        let regionID = try #require(app.currentRegion?.regionIdentifier)
        let earlier = try JSONDecoder().decode(Alarm.self, from: Data(#"{"url": "https://alerts.example.com/regions/1/alarms/1"}"#.utf8))
        earlier.deepLink = ArrivalDepartureDeepLink(arrivalDeparture: departure, regionID: regionID)
        app.userDataStore.add(alarm: earlier)
        let builder = AlarmBuilder(arrivalDeparture: departure, application: app, delegate: nil)
        defer { LoadingOverlayPresenter.dismiss() }

        await builder.createAlarm(minutes: 7)
        while app.userDataStore.alarms.count > 1 {
            try await Task.sleep(for: .milliseconds(20))
        }

        #expect(app.userDataStore.alarms.map(\.url.lastPathComponent) == ["1234567890"])
    }

    @Test func `A failed alarm request tells the delegate and creates no alarm`() async throws {
        let loader = MockDataLoader(testName: name)
        let requests = stubAlarms(loader, statusCode: 500)
        let app = try buildApp(loader)
        let delegate = RecordingDelegate()
        let builder = AlarmBuilder(arrivalDeparture: try departure(), application: app, delegate: delegate)

        await builder.createAlarm(minutes: 7)

        #expect(requests.bodies.count == 1)
        #expect(delegate.created.isEmpty)
        #expect(delegate.errors.count == 1)
        // The real failure, which `AlertPresenter` can word, not a stand-in.
        #expect(delegate.errors.first is APIError)
    }

    /// The sidecar sends the alarm as a push, so without a push ID there's
    /// nothing to register. Today the builder returns without telling its
    /// delegate; this test deliberately doesn't pin that, only that nothing
    /// is posted or created.
    @Test func `Without a push service no alarm is posted or created`() async throws {
        let loader = MockDataLoader(testName: name)
        let requests = stubAlarms(loader)
        let app = try buildApp(loader, withPushService: false)
        let delegate = RecordingDelegate()
        let builder = AlarmBuilder(arrivalDeparture: try departure(), application: app, delegate: delegate)

        await builder.createAlarm(minutes: 7)

        #expect(requests.bodies.isEmpty)
        #expect(delegate.created.isEmpty)
    }

    /// The first request is held at the server while the second tap comes in. Started side
    /// by side, the first could finish before the second began, and then two alarms are correct.
    @Test(.timeLimit(.minutes(1)))
    func `A second tap while the first is in flight posts one alarm`() async throws {
        let loader = PathGatedMockDataLoader(testName: name, gating: "/alarms", gateInitially: true)
        defer { loader.gate.release() }
        let requests = stubAlarms(loader)
        let app = try buildApp(loader)
        let delegate = RecordingDelegate()
        let builder = AlarmBuilder(arrivalDeparture: try departure(), application: app, delegate: delegate)

        let first = Task { await builder.createAlarm(minutes: 7) }
        await loader.gate.waitUntilEntered()

        // Only the first request is held. A second one that got through would be answered
        // at once and counted below, not leave the test hanging.
        loader.setGatingEnabled(false)
        await builder.createAlarm(minutes: 7)
        #expect(delegate.created.isEmpty)

        loader.gate.release()
        await first.value

        #expect(requests.bodies.count == 1)
        #expect(delegate.created.count == 1)
    }

    /// A denied notification prompt (or an APNs registration failure) used to
    /// leave `pushID()` suspended forever, so this `await` never returned, the
    /// deferred HUD dismissal never ran, and the alarm flow stayed locked.
    @Test(.timeLimit(.minutes(1)))
    func `A failed push ID reports an error instead of hanging`() async throws {
        let loader = MockDataLoader(testName: name)
        let requests = stubAlarms(loader)
        let app = try buildApp(loader)

        let provider = MockPushServiceProvider()
        provider.pushIDError = PushErrors.authorizationDenied
        app.pushService = PushService(serviceProvider: provider, delegate: app)

        let delegate = RecordingDelegate()
        let builder = AlarmBuilder(arrivalDeparture: try departure(), application: app, delegate: delegate)

        await builder.createAlarm(minutes: 7)

        #expect(requests.bodies.isEmpty)
        #expect(delegate.created.isEmpty)
        #expect(delegate.errors.count == 1)
        // Kept as is: the delegates answer it with a way into Settings.
        #expect(delegate.errors.first as? PushErrors == .authorizationDenied)
    }

    // MARK: - Picker

    @Test func `The picker starts on the rider's default lead time`() throws {
        let app = try buildApp(MockDataLoader(testName: name))
        let builder = AlarmBuilder(arrivalDeparture: try upcomingDeparture(), application: app, delegate: nil)

        let selected = builder.picker.selectedMinutes
        let usual = app.userDataStore.defaultAlarmLeadTimeMinutes

        #expect(selected == usual)
    }

    /// Changing an alarm opens the picker on the lead time it already has.
    @Test func `The picker starts on the lead time it's given`() throws {
        let app = try buildApp(MockDataLoader(testName: name))
        let builder = AlarmBuilder(arrivalDeparture: try upcomingDeparture(), application: app, initialMinutes: 15, delegate: nil)

        let selected = builder.picker.selectedMinutes

        #expect(selected == 15)
    }

    @Test func `The builder reports the Track on Lock Screen switch as the picker has it`() throws {
        let app = try buildApp(MockDataLoader(testName: name))
        let builder = AlarmBuilder(arrivalDeparture: try upcomingDeparture(), application: app, delegate: nil)
        let before = builder.trackOnLockScreen

        builder.picker.trackOnLockScreen = false

        let after = builder.trackOnLockScreen
        let next = AlarmBuilder(arrivalDeparture: try upcomingDeparture(), application: app, delegate: nil).trackOnLockScreen
        #expect(before)
        #expect(!after)
        #expect(!next)
    }

    @Test func `The card is titled Add Alarm, with an Add Alarm button and rows of its own`() throws {
        let app = try buildApp(MockDataLoader(testName: name))
        let card = AlarmBuilder(arrivalDeparture: try upcomingDeparture(), application: app, delegate: nil).card

        #expect(card.title == AlarmTimePickerModel.title)
        #expect(card.primary?.title == Strings.addAlarm)
        #expect(card.secondary == nil)
        #expect(card.content != nil)
    }

    @Test func `Add Alarm posts the lead time the wheel is on`() async throws {
        let loader = MockDataLoader(testName: name)
        let requests = stubAlarms(loader)
        let app = try buildApp(loader)
        let delegate = RecordingDelegate()
        let builder = AlarmBuilder(arrivalDeparture: try upcomingDeparture(), application: app, delegate: delegate)

        builder.picker.selectedMinutes = 7
        let request = try #require(builder.addAlarm())
        await request.value

        let body = try #require(requests.bodies.first)
        #expect(requests.bodies.count == 1)
        #expect(value("seconds_before", in: body).flatMap(Double.init) == 420)
        #expect(delegate.created.count == 1)
    }

    /// The departure slipped under two minutes while the row still offered an alarm.
    @Test func `Add Alarm with no lead time to choose posts nothing`() throws {
        let loader = MockDataLoader(testName: name)
        let requests = stubAlarms(loader)
        let app = try buildApp(loader)
        let builder = AlarmBuilder(arrivalDeparture: try upcomingDeparture(minutesAway: 1), application: app, delegate: nil)

        let request = builder.addAlarm()

        #expect(request == nil)
        #expect(requests.bodies.isEmpty)
    }

    @Test func `The card's Add Alarm posts the alarm and closes the card`() async throws {
        let loader = MockDataLoader(testName: name)
        let requests = stubAlarms(loader)
        let app = try buildApp(loader)
        let delegate = RecordingDelegate()
        let presenter = PromptCardPresenter()
        defer { presenter.dismiss(animated: false) }
        let builder = AlarmBuilder(arrivalDeparture: try upcomingDeparture(), application: app, delegate: delegate, presenter: presenter)

        builder.showPicker(in: try testWindowScene())
        let card = try #require(presenter.card)
        presenter.press(try #require(card.primary))

        #expect(presenter.card == nil)
        await poll(until: { delegate.created.count == 1 }, "Add Alarm never created the alarm")
        #expect(requests.bodies.count == 1)
    }

    @Test func `Closing the picker posts nothing`() throws {
        let loader = MockDataLoader(testName: name)
        let requests = stubAlarms(loader)
        let app = try buildApp(loader)
        let delegate = RecordingDelegate()
        let presenter = PromptCardPresenter()
        let builder = AlarmBuilder(arrivalDeparture: try upcomingDeparture(), application: app, delegate: delegate, presenter: presenter)

        builder.showPicker(in: try testWindowScene())
        let showing = builder.isShowingPicker
        presenter.dismiss(animated: false)

        let showingAfter = builder.isShowingPicker
        #expect(showing)
        #expect(!showingAfter)
        #expect(requests.bodies.isEmpty)
        #expect(delegate.created.isEmpty)
        #expect(delegate.errors.isEmpty)
    }

    /// Another card already up keeps the screen; the picker doesn't count as shown.
    @Test func `The picker isn't shown over another card`() throws {
        let app = try buildApp(MockDataLoader(testName: name))
        let presenter = PromptCardPresenter()
        defer { presenter.dismiss(animated: false) }
        let scene = try testWindowScene()
        presenter.show(otherCard, in: scene)
        let builder = AlarmBuilder(arrivalDeparture: try upcomingDeparture(), application: app, delegate: nil, presenter: presenter)

        builder.showPicker(in: scene)

        let title = presenter.card?.title
        let showing = builder.isShowingPicker
        #expect(title == "Change Region?")
        #expect(!showing)
    }

    /// The request was started some other way than the card's button: once it
    /// finishes, the picker goes.
    @Test func `A finished request closes a picker still on screen`() async throws {
        let loader = MockDataLoader(testName: name)
        _ = stubAlarms(loader)
        let app = try buildApp(loader)
        let delegate = RecordingDelegate()
        let presenter = PromptCardPresenter()
        defer { presenter.dismiss(animated: false) }
        let builder = AlarmBuilder(arrivalDeparture: try upcomingDeparture(), application: app, delegate: delegate, presenter: presenter)
        builder.showPicker(in: try testWindowScene())

        await builder.createAlarm(minutes: 7)

        await poll(until: { presenter.card == nil }, "The picker stayed up after the request finished")
    }

    @Test func `A finished request leaves another card alone`() async throws {
        let loader = MockDataLoader(testName: name)
        _ = stubAlarms(loader)
        let app = try buildApp(loader)
        let delegate = RecordingDelegate()
        let presenter = PromptCardPresenter()
        defer { presenter.dismiss(animated: false) }
        let scene = try testWindowScene()
        let builder = AlarmBuilder(arrivalDeparture: try upcomingDeparture(), application: app, delegate: delegate, presenter: presenter)

        // The picker came and went; another card is up now.
        builder.showPicker(in: scene)
        presenter.dismiss(animated: false)
        presenter.show(otherCard, in: scene)

        await builder.createAlarm(minutes: 7)
        // The builder closes its picker from a task of its own; let it run.
        await poll(until: { delegate.created.count == 1 })
        try await Task.sleep(for: .milliseconds(100))

        let title = presenter.card?.title
        #expect(title == "Change Region?")
    }

    @Test func `waitForPickerDismissal returns at once with no picker up, and gives up after its timeout`() async throws {
        let app = try buildApp(MockDataLoader(testName: name))
        let presenter = PromptCardPresenter()
        defer { presenter.dismiss(animated: false) }
        let builder = AlarmBuilder(arrivalDeparture: try upcomingDeparture(), application: app, delegate: nil, presenter: presenter)

        let start = ContinuousClock.now
        await builder.waitForPickerDismissal(timeout: .seconds(5), pollInterval: .milliseconds(10))
        let idleWait = ContinuousClock.now - start
        #expect(idleWait < .seconds(1))

        builder.showPicker(in: try testWindowScene())
        try #require(builder.isShowingPicker)

        await builder.waitForPickerDismissal(timeout: .milliseconds(40), pollInterval: .milliseconds(10))
        let stillShowing = builder.isShowingPicker
        #expect(stillShowing)
    }
}

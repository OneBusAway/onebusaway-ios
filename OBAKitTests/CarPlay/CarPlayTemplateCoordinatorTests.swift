//
//  CarPlayTemplateCoordinatorTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CarPlay
import CoreLocation
import Foundation
import Synchronization
import Testing
@testable import OBAKit
@testable import OBAKitCore

@MainActor
private final class MockCarPlayInterfaceController: CarPlayInterfaceControlling {
    weak var delegate: (any CPInterfaceControllerDelegate)?

    private(set) var rootTemplate: CPTemplate?
    private(set) var pushedTemplates: [CPTemplate] = []
    private(set) var popToRootCount = 0

    var templates: [CPTemplate] {
        [rootTemplate].compactMap { $0 } + pushedTemplates
    }

    var topTemplate: CPTemplate? {
        templates.last
    }

    func setRootTemplate(_ rootTemplate: CPTemplate, animated: Bool) {
        self.rootTemplate = rootTemplate
        pushedTemplates.removeAll()
    }

    func pushTemplate(_ templateToPush: CPTemplate, animated: Bool) {
        pushedTemplates.append(templateToPush)
    }

    func popToRootTemplate(animated: Bool) {
        popToRootCount += 1
        let popped = pushedTemplates
        pushedTemplates.removeAll()
        for template in popped.reversed() {
            delegate?.templateDidDisappear?(template, animated: animated)
        }
    }

    func simulatePop(of template: CPTemplate) {
        pushedTemplates.removeAll { $0 === template }
        delegate?.templateDidDisappear?(template, animated: true)
    }
}

/// Deterministic async gate for driving periodic CarPlay refresh loops without real-time sleep.
nonisolated private final class RefreshTickGate: @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    private var pendingTicks = 0
    private var _sleepCallCount = 0

    var sleepCallCount: Int {
        lock.withLock { _sleepCallCount }
    }

    func waitForTick() async throws {
        let shouldReturnImmediately: Bool = try lock.withLock {
            _sleepCallCount += 1
            try Task.checkCancellation()
            if pendingTicks > 0 {
                pendingTicks -= 1
                return true
            }
            return false
        }
        if shouldReturnImmediately { return }

        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let cancelImmediately: Bool = lock.withLock {
                    if Task.isCancelled { return true }
                    waiters[id] = continuation
                    return false
                }
                if cancelImmediately {
                    continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            self.cancelWaiter(id: id)
        }
    }

    func advanceTick() {
        let waiter: CheckedContinuation<Void, Error>? = lock.withLock {
            guard let firstKey = waiters.keys.first else {
                pendingTicks += 1
                return nil
            }
            return waiters.removeValue(forKey: firstKey)
        }
        waiter?.resume()
    }

    private func cancelWaiter(id: UUID) {
        let waiter = lock.withLock { waiters.removeValue(forKey: id) }
        waiter?.resume(throwing: CancellationError())
    }

    func cancelAll() {
        let all: [CheckedContinuation<Void, Error>] = lock.withLock {
            let values = Array(waiters.values)
            waiters.removeAll()
            return values
        }
        for waiter in all {
            waiter.resume(throwing: CancellationError())
        }
    }
}

@Suite(.serialized)
final class CarPlayTemplateCoordinatorTests: OBATestCase {

    private let arrivalsPath = "/api/where/arrivals-and-departures-for-stop"
    private let schedulePath = "/api/where/schedule-for-stop"
    private let stopsPath = "/api/where/stops-for-location.json"
    private let arrivalsFixture = "arrivals-and-departures-for-stop-1_75414.json"
    private let scheduleFixture = "schedule-for-stop_1_75403.json"

    private var queue: OperationQueue!

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    // MARK: - Helpers

    private func mockSupportingRequests(on dataLoader: MockDataLoader) {
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.tampaRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        let emptySurveys = Data(#"{"surveys":[],"region":{"id":1,"name":"Puget Sound"}}"#.utf8)
        dataLoader.mock(data: emptySurveys) { request in
            request.url?.path.contains("/surveys.json") ?? false
        }
    }

    private func buildTestApplication(
        dataLoader: MockDataLoader,
        urlDataLoader: (any URLDataLoader)? = nil,
        locationManager: LocationManager? = nil,
        savedArrivals: SavedArrivalsStore? = nil
    ) -> Application {
        mockSupportingRequests(on: dataLoader)

        let resolvedManager = locationManager ?? MockAuthorizedLocationManager(
            updateLocation: TestData.mockSeattleLocation,
            updateHeading: TestData.mockHeading
        )
        let locationService = LocationService(userDefaults: userDefaults, locationManager: resolvedManager)
        let config = makeAppConfig(
            analytics: AnalyticsMock(),
            queue: queue,
            locationService: locationService,
            bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"),
            dataLoader: urlDataLoader ?? dataLoader,
            fixedRegionName: Fixtures.pugetSoundRegion.name,
            savedArrivals: savedArrivals,
            retryPolicy: .disabled
        )
        return Application(config: config)
    }

    private func arrivalsBody(departingInMinutes minutesFromNow: [Double], relativeTo now: Date = Date()) throws -> Data {
        var root = try #require(try JSONSerialization.jsonObject(with: Fixtures.loadData(file: arrivalsFixture)) as? [String: Any])
        var data = try #require(root["data"] as? [String: Any])
        var entry = try #require(data["entry"] as? [String: Any])
        let template = try #require((entry["arrivalsAndDepartures"] as? [[String: Any]])?.first)
        let baseMS = now.timeIntervalSince1970 * 1000
        let baseSequence = template["stopSequence"] as? Int ?? 0

        entry["arrivalsAndDepartures"] = minutesFromNow.enumerated().map { index, minutes in
            var departure = template
            departure["stopSequence"] = baseSequence + index
            departure["tripId"] = "trip_\(index)"
            for key in ["predictedArrivalTime", "predictedDepartureTime", "scheduledArrivalTime", "scheduledDepartureTime"] {
                departure[key] = Int64(baseMS + minutes * 60_000)
            }
            return departure
        }
        data["entry"] = entry
        root["data"] = data
        root["currentTime"] = Int64(baseMS)
        return try JSONSerialization.data(withJSONObject: root)
    }

    private func scheduleBody(for tripBookmark: Bookmark, departingInMinutes minutesFromNow: [Double], relativeTo now: Date = Date()) throws -> Data {
        var root = try #require(try JSONSerialization.jsonObject(with: Fixtures.loadData(file: scheduleFixture)) as? [String: Any])
        var data = try #require(root["data"] as? [String: Any])
        var entry = try #require(data["entry"] as? [String: Any])
        var routes = try #require(entry["stopRouteSchedules"] as? [[String: Any]])
        let baseMS = now.timeIntervalSince1970 * 1000

        func retimed(_ stopTime: [String: Any], minutes: Double) -> [String: Any] {
            var stopTime = stopTime
            stopTime["arrivalTime"] = Int64(baseMS + minutes * 60_000)
            stopTime["departureTime"] = Int64(baseMS + minutes * 60_000)
            return stopTime
        }

        var first = routes[0]
        var directions = try #require(first["stopRouteDirectionSchedules"] as? [[String: Any]])
        let template = try #require((directions[0]["scheduleStopTimes"] as? [[String: Any]])?.first)
        first["routeId"] = tripBookmark.routeID
        directions[0]["tripHeadsign"] = tripBookmark.tripHeadsign
        directions[0]["scheduleStopTimes"] = minutesFromNow.enumerated().map { index, minutes in
            var stopTime = retimed(template, minutes: minutes)
            stopTime["tripId"] = "sched_trip_\(index)"
            return stopTime
        }
        first["stopRouteDirectionSchedules"] = directions
        routes[0] = first

        entry["stopRouteSchedules"] = [first]
        data["entry"] = entry
        root["data"] = data
        return try JSONSerialization.data(withJSONObject: root)
    }

    private func mockNearbyStops(_ dataLoader: MockDataLoader, fixture: String = "stops_for_location_seattle.json") {
        dataLoader.mock(data: Fixtures.loadData(file: fixture)) { [stopsPath] request in
            request.url?.path.contains(stopsPath) ?? false
        }
    }

    private func mockArrivals(_ dataLoader: MockDataLoader, body: Data) {
        dataLoader.mock(data: body) { [arrivalsPath] request in
            request.url?.path.contains(arrivalsPath) ?? false
        }
    }

    private func mockSchedule(_ dataLoader: MockDataLoader, body: Data) {
        dataLoader.mock(data: body) { [schedulePath] request in
            request.url?.path.contains(schedulePath) ?? false
        }
    }

    // MARK: - Tests

    @Test func `Favorites template builds grouped and ungrouped bookmark items and pushes stop departures on selection`() async throws {
        let testNow = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let dataLoader = MockDataLoader(testName: name)
        mockNearbyStops(dataLoader)
        let arrivalsData = try arrivalsBody(departingInMinutes: [8, 22], relativeTo: testNow)
        mockArrivals(dataLoader, body: arrivalsData)

        let application = buildTestApplication(dataLoader: dataLoader)

        let arrival = try #require(
            try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: arrivalsFixture).arrivalsAndDepartures.first
        )
        let tripStop = try #require(arrival.stop)
        let tripBookmark = try #require(Bookmark(
            name: "Morning Commute",
            regionIdentifier: pugetSoundRegionIdentifier,
            arrivalDeparture: arrival
        ))
        let group = BookmarkGroup(name: "Commute", sortOrder: 0)
        application.userDataStore.add(tripBookmark, to: group)

        let otherStop = try Fixtures.loadSomeStops()[1]
        let stopBookmark = Bookmark(
            name: "Downtown Stop",
            regionIdentifier: pugetSoundRegionIdentifier,
            stop: otherStop
        )
        application.userDataStore.add(stopBookmark, to: nil)

        let interfaceController = MockCarPlayInterfaceController()
        let coordinator = CarPlayTemplateCoordinator(
            application: application,
            interfaceController: interfaceController,
            timetableAllowance: .milliseconds(100),
            now: { testNow }
        )

        coordinator.start()
        defer { coordinator.stop() }

        await coordinator.refreshFavorites()

        #expect(interfaceController.rootTemplate === coordinator.tabBarTemplate)
        #expect(coordinator.tabBarTemplate.templates.count == 2)

        let sections = coordinator.favoritesTemplate.sections
        #expect(sections.count == 2)
        #expect(sections[0].header == "Commute")
        #expect(sections[1].header == CarPlayStrings.otherBookmarksSectionTitle)

        let tripItem = try #require(sections[0].items.first as? CPListItem)
        #expect(tripItem.text == "Morning Commute")
        #expect(tripItem.detailText?.contains("8m") == true)
        #expect(tripItem.detailText?.contains("22m") == true)
        #expect(tripItem.accessoryType == .disclosureIndicator)

        let stopItem = try #require(sections[1].items.first as? CPListItem)
        #expect(stopItem.text == "Downtown Stop")
        #expect(stopItem.accessoryType == .disclosureIndicator)

        // Tap the trip bookmark to push Live Stop Departures
        let completionCalled = LockBox(false)
        tripItem.handler?(tripItem) {
            completionCalled.set(true)
        }
        #expect(completionCalled.value)

        let pushed = try #require(coordinator.activeStopTemplate)
        #expect(coordinator.activeStop?.id == tripStop.id)
        #expect(pushed.title == Formatters.formattedTitle(stop: tripStop))
        #expect(interfaceController.pushedTemplates.contains { $0 === pushed })

        await coordinator.refreshActiveStopDepartures()
        let departureSections = pushed.sections
        #expect(departureSections.count == 1)
        let firstDeparture = try #require(departureSections[0].items.first as? CPListItem)
        #expect(firstDeparture.text?.contains("75") == true)
        #expect(firstDeparture.detailText?.contains("8m") == true)
    }

    @Test func `Nearby stops template lists distance-sorted stops and handles missing location`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        mockNearbyStops(dataLoader)

        let application = buildTestApplication(dataLoader: dataLoader)
        let interfaceController = MockCarPlayInterfaceController()
        let coordinator = CarPlayTemplateCoordinator(
            application: application,
            interfaceController: interfaceController
        )

        coordinator.start()
        defer { coordinator.stop() }

        await coordinator.refreshNearbyStops()

        let sections = coordinator.nearbyStopsTemplate.sections
        #expect(sections.count == 1)
        let items = sections[0].items.compactMap { $0 as? CPListItem }
        #expect(!items.isEmpty)

        let firstItem = try #require(items.first)
        #expect(firstItem.accessoryType == .disclosureIndicator)
        #expect(firstItem.detailText?.isEmpty == false)

        // Verify missing location surfaces the location-unavailable empty state
        let noLocationApp = buildTestApplication(
            dataLoader: MockDataLoader(testName: name),
            locationManager: LocationManagerMock()
        )
        let noLocInterface = MockCarPlayInterfaceController()
        let noLocCoordinator = CarPlayTemplateCoordinator(
            application: noLocationApp,
            interfaceController: noLocInterface
        )
        noLocCoordinator.start()
        defer { noLocCoordinator.stop() }

        await noLocCoordinator.refreshNearbyStops()
        #expect(noLocCoordinator.nearbyStopsTemplate.sections.isEmpty)
        #expect(noLocCoordinator.nearbyStopsTemplate.emptyViewTitleVariants == [Strings.locationUnavailable])
    }

    @Test func `Offline saved arrivals fallback populates stop departures and favorites when offline`() async throws {
        let testNow = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let savedAt = testNow.addingTimeInterval(-10 * 60)
        let store = makeSavedArrivalsStore()

        let onlineLoader = MockDataLoader(testName: name)
        mockNearbyStops(onlineLoader)
        let arrivalsData = try arrivalsBody(departingInMinutes: [12], relativeTo: testNow)
        mockArrivals(onlineLoader, body: arrivalsData)

        let arrival = try #require(
            try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: arrivalsFixture).arrivalsAndDepartures.first
        )
        let tripBookmark = try #require(Bookmark(
            name: "75 Express",
            regionIdentifier: pugetSoundRegionIdentifier,
            arrivalDeparture: arrival
        ))
        let scheduleData = try scheduleBody(for: tripBookmark, departingInMinutes: [25], relativeTo: testNow)
        mockSchedule(onlineLoader, body: scheduleData)

        // Seed SavedArrivalsStore directly using the same region ID and stop ID, then run offline.
        store.save(arrivalsData, kind: .arrivals, stopID: tripBookmark.stopID, regionID: pugetSoundRegionIdentifier, savedAt: savedAt)
        store.save(scheduleData, kind: .schedule, stopID: tripBookmark.stopID, regionID: pugetSoundRegionIdentifier, savedAt: savedAt)

        let offlineLoader = MockDataLoader(testName: name)
        mockNearbyStops(offlineLoader)
        offlineLoader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: URLError(.notConnectedToInternet)) { [arrivalsPath] request in
            request.url?.path.contains(arrivalsPath) ?? false
        })
        offlineLoader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: URLError(.notConnectedToInternet)) { [schedulePath] request in
            request.url?.path.contains(schedulePath) ?? false
        })

        let application = buildTestApplication(dataLoader: offlineLoader, savedArrivals: store)
        application.userDataStore.add(tripBookmark, to: nil)

        let interfaceController = MockCarPlayInterfaceController()
        let coordinator = CarPlayTemplateCoordinator(
            application: application,
            interfaceController: interfaceController,
            timetableAllowance: .milliseconds(100),
            now: { testNow }
        )

        coordinator.start()
        defer { coordinator.stop() }

        await coordinator.refreshFavorites()

        let favItem = try #require(coordinator.favoritesTemplate.sections.first?.items.first as? CPListItem)
        let expectedSavedClock = application.formatters.formattedClockTime(savedAt)
        #expect(favItem.detailText?.contains("12m") == true)
        #expect(favItem.detailText?.contains(CarPlayStrings.offlineSaved(time: expectedSavedClock)) == true)

        coordinator.showStopDepartures(for: tripBookmark.stop)
        await coordinator.refreshActiveStopDepartures()

        let stopSections = try #require(coordinator.activeStopTemplate?.sections)
        #expect(stopSections.count == 2)
        #expect(stopSections[0].header == CarPlayStrings.offlineSaved(time: expectedSavedClock))
        #expect(stopSections[1].header == CarPlayStrings.offlineTimetable)

        let savedDepartureItem = try #require(stopSections[0].items.first as? CPListItem)
        #expect(savedDepartureItem.detailText?.contains("12m") == true)

        let scheduledItem = try #require(stopSections[1].items.first as? CPListItem)
        #expect(scheduledItem.detailText?.contains(Strings.scheduledNotRealTime) == true)
    }

    @Test func `Region change pops active stop template and reloads favorites and nearby stops`() async throws {
        let testNow = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let dataLoader = MockDataLoader(testName: name)
        mockNearbyStops(dataLoader)
        mockArrivals(dataLoader, body: try arrivalsBody(departingInMinutes: [6], relativeTo: testNow))

        let application = buildTestApplication(dataLoader: dataLoader)
        let stop = try #require(try Fixtures.loadSomeStops().first)
        let psBookmark = Bookmark(name: "Seattle Stop", regionIdentifier: pugetSoundRegionIdentifier, stop: stop)
        application.userDataStore.add(psBookmark, to: nil)

        let tampaBookmark = Bookmark(
            name: "Tampa Stop",
            regionIdentifier: Fixtures.tampaRegion.regionIdentifier,
            stop: stop
        )
        application.userDataStore.add(tampaBookmark, to: nil)

        let interfaceController = MockCarPlayInterfaceController()
        let coordinator = CarPlayTemplateCoordinator(
            application: application,
            interfaceController: interfaceController,
            timetableAllowance: .milliseconds(100),
            now: { testNow }
        )

        coordinator.start()
        defer { coordinator.stop() }

        await coordinator.refreshFavorites()
        #expect((coordinator.favoritesTemplate.sections.first?.items.first as? CPListItem)?.text == "Seattle Stop")

        coordinator.showStopDepartures(for: stop)
        #expect(coordinator.activeStopTemplate != nil)

        // Switch region from Puget Sound to Tampa
        dataLoader.resetRecordedRequestURLs()
        application.regionsService.currentRegion = Fixtures.tampaRegion
        await drainMainActor()

        #expect(interfaceController.popToRootCount >= 1)
        #expect(coordinator.activeStop == nil)
        #expect(coordinator.activeStopTemplate == nil)

        await coordinator.refreshFavorites()
        await coordinator.refreshNearbyStops()
        let newFavItem = try #require(coordinator.favoritesTemplate.sections.first?.items.first as? CPListItem)
        #expect(newFavItem.text == "Tampa Stop")
        let tampaStopsRequested = dataLoader.recordedRequestURLs.contains {
            $0.host == Fixtures.tampaRegion.OBABaseURL.host && $0.path.contains("stops-for-location")
        }
        #expect(tampaStopsRequested)
    }

    @Test func `Periodic live departure updates refresh active stop until popped`() async throws {
        let testNow = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let dataLoader = MockDataLoader(testName: name)
        mockNearbyStops(dataLoader)
        mockArrivals(dataLoader, body: try arrivalsBody(departingInMinutes: [10], relativeTo: testNow))

        let application = buildTestApplication(dataLoader: dataLoader)
        let stop = try #require(try Fixtures.loadSomeStops().first)

        let tickGate = RefreshTickGate()
        let interfaceController = MockCarPlayInterfaceController()
        let coordinator = CarPlayTemplateCoordinator(
            application: application,
            interfaceController: interfaceController,
            refreshInterval: 30,
            timetableAllowance: .milliseconds(100),
            sleep: { _ in try await tickGate.waitForTick() },
            now: { testNow }
        )

        coordinator.start()
        defer { coordinator.stop() }

        coordinator.showStopDepartures(for: stop)
        let stopTemplate = try #require(coordinator.activeStopTemplate)

        // Wait until the first periodic refresh cycle reaches its sleep boundary
        for _ in 0..<50 where tickGate.sleepCallCount < 1 {
            await Task.yield()
        }
        #expect(tickGate.sleepCallCount == 1)

        let initialItem = try #require(stopTemplate.sections.first?.items.first as? CPListItem)
        #expect(initialItem.detailText?.contains("10m") == true)

        // Swap server response to 4m and advance one refresh tick
        let updatedBody = try arrivalsBody(departingInMinutes: [4], relativeTo: testNow)
        dataLoader.replaceMappedResponses { [weak self] loader in
            guard let self else { return }
            self.mockSupportingRequests(on: loader)
            self.mockNearbyStops(loader)
            self.mockArrivals(loader, body: updatedBody)
        }

        tickGate.advanceTick()
        for _ in 0..<50 where tickGate.sleepCallCount < 2 {
            await Task.yield()
        }
        #expect(tickGate.sleepCallCount == 2)

        let updatedItem = try #require(stopTemplate.sections.first?.items.first as? CPListItem)
        #expect(updatedItem.detailText?.contains("4m") == true)

        // Simulate user navigating back in CarPlay
        interfaceController.simulatePop(of: stopTemplate)
        #expect(coordinator.activeStop == nil)
        #expect(coordinator.activeStopTemplate == nil)
        tickGate.cancelAll()
    }

    @Test func `Nearby stops settles during a slow load even as location fixes arrive 60 m apart`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        mockNearbyStops(dataLoader)
        let gatedLoader = GatedDataLoader(
            dataLoader,
            gating: { [stopsPath] request in
                request.url?.path.contains(stopsPath) ?? false
            },
            holdsAfterResponse: true
        )

        let application = buildTestApplication(dataLoader: dataLoader, urlDataLoader: gatedLoader)
        let interfaceController = MockCarPlayInterfaceController()
        let coordinator = CarPlayTemplateCoordinator(
            application: application,
            interfaceController: interfaceController
        )

        coordinator.start()
        defer { coordinator.stop() }

        // Wait until the initial nearby stops request is in flight at the gate.
        await gatedLoader.waitForRequest()
        #expect(coordinator.nearbyStopsTemplate.sections.isEmpty)

        // Feed a stream of driving fixes (~60 m apart) while the first load is still running.
        let base = TestData.mockSeattleLocation
        let fix1 = CLLocation(latitude: base.coordinate.latitude + 0.00055, longitude: base.coordinate.longitude)
        let fix2 = CLLocation(latitude: base.coordinate.latitude + 0.00110, longitude: base.coordinate.longitude)
        let fix3 = CLLocation(latitude: base.coordinate.latitude + 0.00165, longitude: base.coordinate.longitude)
        #expect(fix1.distance(from: base) >= 55)
        #expect(fix2.distance(from: fix1) >= 55)
        #expect(fix3.distance(from: fix2) >= 55)

        coordinator.locationService(application.locationService, locationChanged: fix1)
        coordinator.locationService(application.locationService, locationChanged: fix2)
        coordinator.locationService(application.locationService, locationChanged: fix3)
        await drainMainActor()

        // The in-flight load must NOT be cancelled or duplicated while running.
        let stopsRequestCountBeforeRelease = dataLoader.recordedRequestURLs.filter { $0.path.contains(stopsPath) }.count
        #expect(stopsRequestCountBeforeRelease == 1)

        // Release the slow request: the first snapshot settles on screen, and then a single
        // follow-up load runs for the latest position (fix3, > 50 m from base).
        gatedLoader.releaseRequest()
        await poll(until: { !coordinator.nearbyStopsTemplate.sections.isEmpty })
        await poll(until: {
            dataLoader.recordedRequestURLs.filter { $0.path.contains(stopsPath) }.count == 2
        })

        // A small jitter (< 50 m from fix3) triggers no extra refresh.
        let jitterFix = CLLocation(latitude: fix3.coordinate.latitude + 0.0001, longitude: fix3.coordinate.longitude)
        #expect(jitterFix.distance(from: fix3) < 50)
        coordinator.locationService(application.locationService, locationChanged: jitterFix)
        await drainMainActor()
        #expect(dataLoader.recordedRequestURLs.filter { $0.path.contains(stopsPath) }.count == 2)
    }

    @Test func `Favorites countdowns tick across periodic refresh intervals`() async throws {
        let baseNow = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let clockBox = Mutex(baseNow)

        let dataLoader = MockDataLoader(testName: name)
        mockNearbyStops(dataLoader)
        // Departure is fixed at baseNow + 8 minutes.
        let fixedDepartureBody = try arrivalsBody(departingInMinutes: [8], relativeTo: baseNow)
        mockArrivals(dataLoader, body: fixedDepartureBody)

        let application = buildTestApplication(dataLoader: dataLoader)
        let arrival = try #require(
            try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: arrivalsFixture).arrivalsAndDepartures.first
        )
        let tripBookmark = try #require(Bookmark(
            name: "Commute Bus",
            regionIdentifier: pugetSoundRegionIdentifier,
            arrivalDeparture: arrival
        ))
        application.userDataStore.add(tripBookmark, to: nil)

        let tickGate = RefreshTickGate()
        let interfaceController = MockCarPlayInterfaceController()
        let coordinator = CarPlayTemplateCoordinator(
            application: application,
            interfaceController: interfaceController,
            refreshInterval: 30,
            timetableAllowance: .milliseconds(100),
            sleep: { _ in try await tickGate.waitForTick() },
            now: { clockBox.withLock { $0 } }
        )

        coordinator.start()
        defer {
            tickGate.cancelAll()
            coordinator.stop()
        }

        await poll(until: { tickGate.sleepCallCount >= 1 })
        let initialItem = try #require(coordinator.favoritesTemplate.sections.first?.items.first as? CPListItem)
        #expect(initialItem.detailText?.contains("8m") == true)

        // Advance clock by 2 minutes and advance one periodic tick: 8m -> 6m.
        clockBox.withLock { $0 = baseNow.addingTimeInterval(120) }
        tickGate.advanceTick()

        await poll(until: { tickGate.sleepCallCount >= 2 })
        let tickedItem = try #require(coordinator.favoritesTemplate.sections.first?.items.first as? CPListItem)
        #expect(tickedItem.detailText?.contains("6m") == true)
    }

    @Test func `Opening stop departures publishes live arrivals before timetable finishes saving`() async throws {
        let testNow = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let store = makeSavedArrivalsStore()
        let dataLoader = MockDataLoader(testName: name)
        mockNearbyStops(dataLoader)
        mockArrivals(dataLoader, body: try arrivalsBody(departingInMinutes: [10], relativeTo: testNow))

        let stop = try #require(try Fixtures.loadSomeStops().first)
        let scheduleData = Fixtures.loadData(file: scheduleFixture)
        mockSchedule(dataLoader, body: scheduleData)

        let gatedLoader = GatedDataLoader(
            dataLoader,
            gating: { [schedulePath] request in
                request.url?.path.contains(schedulePath) ?? false
            }
        )

        let application = buildTestApplication(dataLoader: dataLoader, urlDataLoader: gatedLoader, savedArrivals: store)
        let interfaceController = MockCarPlayInterfaceController()
        let coordinator = CarPlayTemplateCoordinator(
            application: application,
            interfaceController: interfaceController,
            now: { testNow }
        )

        coordinator.start()
        defer { coordinator.stop() }

        coordinator.showStopDepartures(for: stop)
        await gatedLoader.waitForRequest()

        // Live departures must be visible while schedule-for-stop is still in flight.
        await poll(until: { !(coordinator.activeStopTemplate?.sections.isEmpty ?? true) })
        let firstItem = try #require(coordinator.activeStopTemplate?.sections.first?.items.first as? CPListItem)
        #expect(firstItem.detailText?.contains("10m") == true)
        #expect(store.load(kind: .schedule, stopID: stop.id, regionID: pugetSoundRegionIdentifier) == nil)

        // Releasing the gate lets the background drain save today's timetable.
        gatedLoader.releaseRequest()
        await poll(until: { store.load(kind: .schedule, stopID: stop.id, regionID: pugetSoundRegionIdentifier) != nil })
    }

    @Test func `Failed Favorites refresh keeps last good row and initial failure avoids Loading`() async throws {
        let testNow = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let dataLoader = MockDataLoader(testName: name)
        mockNearbyStops(dataLoader)
        dataLoader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: URLError(.badServerResponse)) { [arrivalsPath] request in
            request.url?.path.contains(arrivalsPath) ?? false
        })

        let arrival = try #require(
            try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: arrivalsFixture).arrivalsAndDepartures.first
        )
        let tripBookmark = try #require(Bookmark(
            name: "Commute 75",
            regionIdentifier: pugetSoundRegionIdentifier,
            arrivalDeparture: arrival
        ))

        let application = buildTestApplication(dataLoader: dataLoader)
        application.userDataStore.add(tripBookmark, to: nil)

        let interfaceController = MockCarPlayInterfaceController()
        let coordinator = CarPlayTemplateCoordinator(
            application: application,
            interfaceController: interfaceController,
            timetableAllowance: .milliseconds(100),
            now: { testNow }
        )

        coordinator.start()
        defer { coordinator.stop() }

        // Initial fetch fails with nothing saved: must show unavailable, not Loading.
        await coordinator.refreshFavorites()
        let failedItem = try #require(coordinator.favoritesTemplate.sections.first?.items.first as? CPListItem)
        #expect(failedItem.detailText == CarPlayStrings.arrivalsUnavailable)
        #expect(failedItem.detailText != Strings.loading)

        // Server recovers with 8m departure.
        let goodBody = try arrivalsBody(departingInMinutes: [8], relativeTo: testNow)
        dataLoader.replaceMappedResponses { [weak self] loader in
            guard let self else { return }
            self.mockSupportingRequests(on: loader)
            self.mockNearbyStops(loader)
            self.mockArrivals(loader, body: goodBody)
        }
        await coordinator.refreshFavorites()
        let goodItem = try #require(coordinator.favoritesTemplate.sections.first?.items.first as? CPListItem)
        #expect(goodItem.detailText?.contains("8m") == true)

        // Subsequent server failure with nothing saved keeps the last good 8m row.
        dataLoader.replaceMappedResponses { [weak self] loader in
            guard let self else { return }
            self.mockSupportingRequests(on: loader)
            self.mockNearbyStops(loader)
            loader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: URLError(.badServerResponse)) { [arrivalsPath = self.arrivalsPath] request in
                request.url?.path.contains(arrivalsPath) ?? false
            })
        }
        await coordinator.refreshFavorites()
        let preservedItem = try #require(coordinator.favoritesTemplate.sections.first?.items.first as? CPListItem)
        #expect(preservedItem.detailText?.contains("8m") == true)
    }

    @Test func `Failed Nearby stops refresh preserves previously loaded stops`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        mockNearbyStops(dataLoader)

        let application = buildTestApplication(dataLoader: dataLoader)
        let interfaceController = MockCarPlayInterfaceController()
        let coordinator = CarPlayTemplateCoordinator(
            application: application,
            interfaceController: interfaceController
        )

        coordinator.start()
        defer { coordinator.stop() }

        await coordinator.refreshNearbyStops()
        let initialCount = coordinator.nearbyStopsTemplate.sections.first?.items.count ?? 0
        #expect(initialCount > 0)

        dataLoader.replaceMappedResponses { [weak self] loader in
            guard let self else { return }
            self.mockSupportingRequests(on: loader)
            loader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: URLError(.badServerResponse)) { [stopsPath = self.stopsPath] request in
                request.url?.path.contains(stopsPath) ?? false
            })
        }
        await coordinator.refreshNearbyStops()
        #expect(coordinator.nearbyStopsTemplate.sections.first?.items.count == initialCount)
    }
}

/// Thread-safe box for capturing callback execution in Swift 6 tests.
private final class LockBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ value: Value) {
        self.storage = value
    }

    var value: Value {
        lock.withLock { storage }
    }

    func set(_ newValue: Value) {
        lock.withLock { storage = newValue }
    }
}

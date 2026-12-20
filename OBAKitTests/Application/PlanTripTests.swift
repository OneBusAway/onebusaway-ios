//
//  PlanTripTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

/// `Application`'s half of Plan Trip: the request, the region and
/// availability checks, and the planner's destination. Which layout shows the
/// planner is `ViewRouter.navigate(to: .tripPlanner(_:))`, which
/// `ViewRouterTests` and `StopTripPlannerActionTests` cover.
@Suite(.serialized)
final class PlanTripTests: OBATestCase {

    private static let otherRegionMessage = "This destination is in a different region than the one you're using, so a trip can't be planned to it."
    private static let unavailableMessage = "Trip planning isn't available in this region."
    private static let turnedOffMessage = "Trip planning is turned off for this region."

    /// A stop with no coordinate, so planning to it starts with a lookup. With
    /// a loader that answers nothing the lookup fails, rather than opening the
    /// planner in the test host's window.
    private static let unknownStop = TripDestination.stop(regionID: 1, stopID: "1_1121", name: nil, coordinate: nil)
    private static let pikePlace = TripDestination.place(regionID: 1, name: "Pike Place Market", coordinate: .init(latitude: 47.609421, longitude: -122.34219))

    private func makeApplication(_ dataLoader: MockDataLoader) -> Application {
        buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
    }

    private func answerNothing() -> MockDataLoader {
        MockDataLoader(testName: name, onUnmatchedRequest: MockDataLoader.throwOnUnmatchedRequest)
    }

    /// Whether the rider has been shown `message`. Errors the app shows are
    /// reported to analytics, which is how a test sees them.
    private func toldRider(_ message: String, by application: Application) throws -> @MainActor () -> Bool {
        let analytics = try #require(application.analytics as? AnalyticsMock)
        return { analytics.reportedErrors.contains { $0.localizedDescription == message } }
    }

    // MARK: - Holding and draining

    /// Plan Trip reaches `Application` only through this notification. Here
    /// the app has no root UI yet, so the destination is held for it. Remove
    /// the observer and nothing is held.
    @Test func `A Plan Trip request is held until the app can show it`() async {
        let application = makeApplication(MockDataLoader(testName: name))

        PlanTripRequest.post(Self.pikePlace)

        await poll(until: { application.pendingTripPlannerDestination != nil }, "Plan Trip request was never handled")
        let pending = application.pendingTripPlannerDestination
        let opening = application.tripPlannerOpening
        #expect(pending == Self.pikePlace)
        #expect(opening == nil)
    }

    /// Its stop or place lies outside the region the planner searches. Drop
    /// the region check and it is held, to be planned here.
    @Test func `A destination from another region is dropped, and the rider told why`() async throws {
        let application = makeApplication(MockDataLoader(testName: name))
        let told = try toldRider(Self.otherRegionMessage, by: application)

        application.queueOrPlanTrip(.place(regionID: 999, name: "Elsewhere", coordinate: .init(latitude: 40.0, longitude: -74.0)), isUIReady: true)

        let pending = application.pendingTripPlannerDestination
        let opening = application.tripPlannerOpening
        #expect(pending == nil)
        #expect(opening == nil)
        await poll(until: told, "The rider was never told")
    }

    /// With no window yet, the message would only be logged, so the
    /// destination waits for the drain to say it. Drop it on arrival instead
    /// and the rider is never told.
    @Test func `A destination from another region that arrives before the UI is told once the UI exists`() async throws {
        let application = makeApplication(MockDataLoader(testName: name))
        let analytics = try #require(application.analytics as? AnalyticsMock)
        let elsewhere = TripDestination.place(regionID: 999, name: "Elsewhere", coordinate: .init(latitude: 40.0, longitude: -74.0))

        application.queueOrPlanTrip(elsewhere, isUIReady: false)

        let held = application.pendingTripPlannerDestination
        #expect(held == elsewhere)
        try await Task.sleep(for: .milliseconds(100))
        let toldTooEarly = analytics.reportedErrors.contains { $0.localizedDescription == Self.otherRegionMessage }
        #expect(!toldTooEarly)

        application.drainPendingTripPlanner(isUIReady: true)

        let heldAfterDrain = application.pendingTripPlannerDestination
        #expect(heldAfterDrain == nil)
        await poll(until: { analytics.reportedErrors.contains { $0.localizedDescription == Self.otherRegionMessage } }, "The rider was never told")
    }

    /// A cold launch, or onboarding, holds the destination before a region
    /// has loaded, and the region that loads can be another. Drop the message
    /// from the drain and the rider is told nothing.
    @Test func `A held destination from another region is dropped when drained, and the rider told why`() async throws {
        let application = makeApplication(MockDataLoader(testName: name))
        let told = try toldRider(Self.otherRegionMessage, by: application)
        application.pendingTripPlannerDestination = .stop(regionID: 999, stopID: "999_1", name: nil, coordinate: nil)

        application.drainPendingTripPlanner(isUIReady: true)

        let pending = application.pendingTripPlannerDestination
        let opening = application.tripPlannerOpening
        #expect(pending == nil)
        #expect(opening == nil)
        await poll(until: told, "The rider was never told")
    }

    /// Once drained it is gone, so the next drain, on the next foreground,
    /// doesn't open the planner again.
    @Test func `A held destination opens once, when drained`() async throws {
        let application = makeApplication(answerNothing())
        application.pendingTripPlannerDestination = Self.unknownStop

        application.drainPendingTripPlanner(isUIReady: false)
        let heldWhileNotReady = application.pendingTripPlannerDestination
        let openingWhileNotReady = application.tripPlannerOpening
        #expect(heldWhileNotReady == Self.unknownStop)
        #expect(openingWhileNotReady == nil)

        application.drainPendingTripPlanner(isUIReady: true)
        let opening = try #require(application.tripPlannerOpening)
        let heldAfterDrain = application.pendingTripPlannerDestination
        #expect(heldAfterDrain == nil)

        application.drainPendingTripPlanner(isUIReady: true)
        let openingAfterSecondDrain = application.tripPlannerOpening
        #expect(openingAfterSecondDrain == opening)
        await opening.value
    }

    /// Left held, the older destination would open over this one at the next drain.
    @Test func `A destination planned at once clears an older held one`() async throws {
        let application = makeApplication(answerNothing())
        application.pendingTripPlannerDestination = .stop(regionID: 1, stopID: "1_old", name: nil, coordinate: nil)

        application.queueOrPlanTrip(Self.unknownStop, isUIReady: true)
        let opening = try #require(application.tripPlannerOpening)
        let pending = application.pendingTripPlannerDestination
        #expect(pending == nil)

        application.drainPendingTripPlanner(isUIReady: true)

        let afterDrain = application.tripPlannerOpening
        #expect(afterDrain == opening)
        await opening.value
    }

    /// The rider asked for something else, so the older planner must not open
    /// once its stop loads. Cancel it only after the newer request passes its
    /// checks and a refused one leaves it running.
    @Test(.timeLimit(.minutes(1)))
    func `A newer request refused for another region stops an older one still looking its stop up`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(hangs: { $0.url?.path.contains("/api/where/stop/1_1121") ?? false })
        let application = makeApplication(dataLoader)
        application.queueOrPlanTrip(Self.unknownStop, isUIReady: true)
        let older = try #require(application.tripPlannerOpening)
        await poll(until: { dataLoader.recordedRequestURLs.contains { $0.path.contains("/api/where/stop/1_1121") } }, "The older stop lookup never started")

        application.queueOrPlanTrip(.place(regionID: 999, name: "Elsewhere", coordinate: .init(latitude: 40.0, longitude: -74.0)), isUIReady: true)

        let cancelled = older.isCancelled
        try #require(cancelled, "The older lookup is still running, so its planner can still open")
        await older.value
    }

    // MARK: - Regions that can't plan trips

    @Test func `In a region without a trip planner, the rider is told so and nothing opens`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        // MTA New York has no OTP server. Selected before `Application` loads its region.
        userDefaults.set(2, forKey: RegionsService.currentRegionIdentifierUserDefaultsKey)
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: URL(string: "https://bustime.mta.info/")!)
        let config = makeAppConfig(
            regionsBaseURL: regionsURL,
            apiKey: apiKey,
            appVersion: appVersion,
            userDefaults: userDefaults,
            analytics: AnalyticsMock(),
            queue: OperationQueue(),
            locationService: LocationService(userDefaults: userDefaults, locationManager: MockAuthorizedLocationManager(updateLocation: TestData.mockSeattleLocation, updateHeading: TestData.mockHeading)),
            bundledRegionsFilePath: bundledRegionsPath,
            regionsAPIPath: regionsAPIPath,
            dataLoader: dataLoader
        )
        let application = Application(config: config)
        await poll(until: { application.currentRegion?.regionIdentifier == 2 }, "MTA New York never loaded")
        let told = try toldRider(Self.unavailableMessage, by: application)

        application.planTrip(to: .place(regionID: 2, name: "Times Square", coordinate: .init(latitude: 40.758, longitude: -73.9855)))

        let opening = application.tripPlannerOpening
        #expect(opening == nil)
        await poll(until: told, "The rider was never told")
    }

    /// The region has a planner, so saying it hasn't would be false.
    @Test func `With trip planning turned off for the region, the rider is told so and nothing opens`() async throws {
        let application = makeApplication(MockDataLoader(testName: name))
        let region = try #require(application.currentRegion)
        let supportsOTP = region.supportsOTP
        #expect(supportsOTP)
        application.userDataStore.setTripPlanningEnabled(false, for: region)
        let toldTurnedOff = try toldRider(Self.turnedOffMessage, by: application)
        let toldUnavailable = try toldRider(Self.unavailableMessage, by: application)

        application.planTrip(to: Self.pikePlace)

        let opening = application.tripPlannerOpening
        #expect(opening == nil)
        await poll(until: toldTurnedOff, "The rider was never told")
        let saidUnavailable = toldUnavailable()
        #expect(!saidUnavailable)
    }

    @Test func `A region with a trip planner, left on, has nothing to say`() throws {
        let application = makeApplication(MockDataLoader(testName: name))

        let message = application.tripPlannerUnavailableMessage
        #expect(message == nil)
    }

    // MARK: - The planner's destination

    @Test func `A place is the planner's destination, by name, and the start is left to the rider's location`() async throws {
        let application = makeApplication(answerNothing())

        let request = try #require(await application.tripPlannerRequest(for: Self.pikePlace))

        let destination = try #require(request.destination)
        #expect(destination.name == "Pike Place Market")
        #expect(destination.placemark.coordinate.latitude == 47.609421)
        #expect(destination.placemark.coordinate.longitude == -122.34219)
        #expect(request.origin == nil)
        #expect(request.transportMode == nil)
    }

    @Test func `A stop the app has a copy of needs no request`() async throws {
        let application = makeApplication(answerNothing())
        let destination = TripDestination.stop(regionID: 1, stopID: "1_75403", name: "3rd Ave & Pine St (N)", coordinate: .init(latitude: 47.6097, longitude: -122.3422))

        let request = try #require(await application.tripPlannerRequest(for: destination))

        #expect(request.destination?.name == "3rd Ave & Pine St (N)")
        #expect(request.destination?.placemark.coordinate.latitude == 47.6097)
    }

    /// A shortcut saved for a stop the app no longer keeps.
    @Test func `A stop with no coordinate is loaded, and the planner gets its title`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: Fixtures.loadData(file: "stop_1_1121.json")) { request in
            request.url?.path.contains("/api/where/stop/1_1121") ?? false
        }
        let application = makeApplication(dataLoader)

        let request = try #require(await application.tripPlannerRequest(for: Self.unknownStop))

        #expect(request.destination?.name == "Westlake Station - Bay A (NE)")
        #expect(request.destination?.placemark.coordinate.latitude == 47.611759)
        #expect(request.destination?.placemark.coordinate.longitude == -122.335785)
    }

    /// A region sync caches its stops, so planning to one costs no request.
    /// Skip the cache and the request this loader doesn't answer fails.
    @Test func `A cached stop with no coordinate needs no request`() async throws {
        let application = makeApplication(answerNothing())
        let cache = try #require(application.stopCacheRepository)
        cache.saveStops([Stop(id: "1_1121", name: "Westlake", code: "", location: CLLocation(latitude: 47.6117, longitude: -122.3357), regionIdentifier: 1)], regionId: 1)

        let request = try #require(await application.tripPlannerRequest(for: Self.unknownStop))

        #expect(request.destination?.name == "Westlake")
    }

    @Test func `A stop that fails to load opens nothing, and says so`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: Data("not json".utf8)) { request in
            request.url?.path.contains("/api/where/stop/1_1121") ?? false
        }
        let application = makeApplication(dataLoader)
        let analytics = try #require(application.analytics as? AnalyticsMock)
        let errorsBefore = analytics.reportedErrors.count

        let request = await application.tripPlannerRequest(for: Self.unknownStop)

        #expect(request == nil)
        #expect(analytics.reportedErrors.count > errorsBefore)
    }
}

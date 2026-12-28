//
//  StopViewModelOnDemandTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

/// `StopViewModel`'s on-demand card: which services it loads for a stop's
/// `onDemandServiceIds` pointers, when it reloads them, and that a superseded
/// or abandoned load never lands.
@MainActor
@Suite(.serialized)
final class StopViewModelOnDemandTests: OBATestCase {

    nonisolated private static let alexandriaServiceID = "5088_77652"
    nonisolated private static let secondServiceID = "5088_99999"
    private static let fixedRouteStopID = "1_10020"
    private static let fixedRouteArrivals = "arrivals_and_departures_for_stop_1_10020.json"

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

    /// Builds an `Application` over `dataLoader` (or `gate`, when a test holds a
    /// request open), with the surveys and agency-alerts traffic every stop
    /// fetch brings along already stubbed. Arrivals and services are the test's.
    private func makeApplication(dataLoader: MockDataLoader, gate: GatedDataLoader? = nil) -> Application {
        let emptySurveys = Data(#"{"surveys":[],"region":{"id":1,"name":"Puget Sound"}}"#.utf8)
        dataLoader.mock(data: emptySurveys) { $0.url?.path.contains("/surveys.json") ?? false }
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        return buildApplication(queue: queue, dataLoader: dataLoader, transport: gate)
    }

    private func arrivals(pointers ids: [String], fixture: String = fixedRouteArrivals) throws -> Data {
        try Fixtures.loadData(file: fixture, stampingOnDemandServiceIDs: ids)
    }

    private func stubArrivals(_ dataLoader: MockDataLoader, _ data: Data, statusCode: Int = 200) {
        dataLoader.mock(data: data, statusCode: statusCode) { $0.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false }
    }

    /// Stubs arrivals that answer `data` only while `phase` equals `index`, so a
    /// test can change what the next refresh sees. Register every phase before
    /// the first refresh: the loader matches in registration order.
    private func stubArrivals(_ dataLoader: MockDataLoader, phase: SendableBox<Int>, index: Int, _ data: Data, statusCode: Int = 200) {
        dataLoader.mock(data: data, statusCode: statusCode) { request in
            phase.value == index && (request.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false)
        }
    }

    private func stubService(_ dataLoader: MockDataLoader, id: String = alexandriaServiceID, name: String = "DOT Paratransit") {
        let alexandria = String(bytes: Fixtures.loadData(file: "ondemand_service_alexandria.json"), encoding: .utf8) ?? ""
        let service = alexandria
            .replacingOccurrences(of: Self.alexandriaServiceID, with: id)
            .replacingOccurrences(of: "DOT Paratransit", with: name)
        dataLoader.mock(data: Data(service.utf8)) { $0.url?.path.contains("/api/ondemand/service/\(id)") ?? false }
    }

    private func onDemandRequestCount(_ dataLoader: MockDataLoader) -> Int {
        dataLoader.recordedRequestURLs.filter { $0.path.contains("/api/ondemand/service/") }.count
    }

    nonisolated private static func isServiceRequest(_ request: URLRequest, id: String = "") -> Bool {
        request.url?.path.contains("/api/ondemand/service/\(id)") ?? false
    }

    // MARK: - Loading

    @Test func `Stop with a pointer loads its on-demand services once`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubService(dataLoader)
        stubArrivals(dataLoader, try arrivals(pointers: [Self.alexandriaServiceID]))
        let viewModel = StopViewModel(application: makeApplication(dataLoader: dataLoader), stopID: Self.fixedRouteStopID)

        await viewModel.refresh()
        await viewModel.onDemandLoader.task?.value
        #expect(viewModel.onDemandServices.map(\.id) == [Self.alexandriaServiceID])
        #expect(viewModel.onDemandServices[0].areas.first?.hasGeometry == true, "rows fetch simplified geometry for the service page")
        #expect(onDemandRequestCount(dataLoader) == 1)

        await viewModel.refresh()
        await viewModel.onDemandLoader.task?.value
        #expect(onDemandRequestCount(dataLoader) == 1, "same pointer set → no refetch")
    }

    @Test func `Stop without a pointer has no on-demand services and makes no request`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubArrivals(dataLoader, try arrivals(pointers: []))
        let viewModel = StopViewModel(application: makeApplication(dataLoader: dataLoader), stopID: Self.fixedRouteStopID)

        await viewModel.refresh()
        #expect(viewModel.onDemandLoader.task == nil)
        #expect(viewModel.onDemandServices.isEmpty)
        #expect(onDemandRequestCount(dataLoader) == 0)
    }

    /// A flex-only stop has pointers and nothing scheduled. The empty response
    /// walks the arrivals window out in a chain of refreshes, and the load holds
    /// its request open across the whole chain: none of those refreshes may
    /// cancel it and start over.
    @Test func `Flex-only stop with no arrivals loads its services once`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubService(dataLoader)
        stubArrivals(dataLoader, try arrivals(pointers: [Self.alexandriaServiceID], fixture: "arrivals_and_departures_empty.json"))
        let gate = GatedDataLoader(dataLoader) { Self.isServiceRequest($0) }
        let viewModel = StopViewModel(application: makeApplication(dataLoader: dataLoader, gate: gate), stopID: "1_TEST")

        let refreshChain = Task { await viewModel.refresh() }
        await gate.waitForRequest()
        let firstLoad = try #require(viewModel.onDemandLoader.task)
        await refreshChain.value
        #expect(viewModel.stopArrivals?.arrivalsAndDepartures.isEmpty == true)
        #expect(viewModel.isLoadMoreExhausted, "fixture premise: the window was walked out to its cap")
        #expect(viewModel.onDemandLoader.task == firstLoad)
        #expect(!firstLoad.isCancelled)

        gate.releaseRequest()
        await viewModel.onDemandLoader.task?.value
        #expect(viewModel.onDemandServices.map(\.id) == [Self.alexandriaServiceID])
        #expect(onDemandRequestCount(dataLoader) == 1)
    }

    /// Pointers load side by side: with the first service's request held, the
    /// second is still asked for, and both show once the first is let go.
    @Test func `A stop's services load concurrently`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubService(dataLoader)
        stubService(dataLoader, id: Self.secondServiceID, name: "Night Owl Dial-a-Ride")
        stubArrivals(dataLoader, try arrivals(pointers: [Self.alexandriaServiceID, Self.secondServiceID]))
        // Held after its response, so the held request is already recorded.
        let gate = GatedDataLoader(dataLoader, gating: { Self.isServiceRequest($0, id: Self.alexandriaServiceID) }, holdsAfterResponse: true)
        let viewModel = StopViewModel(application: makeApplication(dataLoader: dataLoader, gate: gate), stopID: Self.fixedRouteStopID)

        await viewModel.refresh()
        await gate.waitForRequest()
        let deadline = ContinuousClock.now + .seconds(5)
        while onDemandRequestCount(dataLoader) < 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(onDemandRequestCount(dataLoader) == 2, "the second request doesn't wait for the first")

        gate.releaseRequest()
        await viewModel.onDemandLoader.task?.value
        #expect(viewModel.onDemandServices.map(\.id) == [Self.alexandriaServiceID, Self.secondServiceID])
    }

    // MARK: - Failures

    @Test func `Failed on-demand load leaves the list empty and retries on the next refresh`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: Data(), statusCode: 500) { Self.isServiceRequest($0) }
        stubArrivals(dataLoader, try arrivals(pointers: [Self.alexandriaServiceID]))
        let viewModel = StopViewModel(application: makeApplication(dataLoader: dataLoader), stopID: Self.fixedRouteStopID)

        await viewModel.refresh()
        await viewModel.onDemandLoader.task?.value
        #expect(viewModel.onDemandServices.isEmpty)
        #expect(viewModel.operationError == nil, "on-demand failures never fail the arrivals page")
        #expect(onDemandRequestCount(dataLoader) == 1)

        await viewModel.refresh()
        await viewModel.onDemandLoader.task?.value
        #expect(onDemandRequestCount(dataLoader) == 2)
    }

    /// A `URLError.cancelled` the load's own task never asked for — the session
    /// was invalidated, say — is an ordinary failure: it must not strand the
    /// pointer set as "requested" and suppress the retry.
    @Test func `A cancellation error the task didn't ask for still retries`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: URLError(.cancelled)) { Self.isServiceRequest($0) })
        stubArrivals(dataLoader, try arrivals(pointers: [Self.alexandriaServiceID]))
        let viewModel = StopViewModel(application: makeApplication(dataLoader: dataLoader), stopID: Self.fixedRouteStopID)

        await viewModel.refresh()
        await viewModel.onDemandLoader.task?.value
        #expect(viewModel.onDemandServices.isEmpty)
        #expect(onDemandRequestCount(dataLoader) == 1)

        await viewModel.refresh()
        await viewModel.onDemandLoader.task?.value
        #expect(onDemandRequestCount(dataLoader) == 2)
    }

    /// Keep the successful service, retry a server error, and remember an HTTP 404.
    @Test(arguments: [404, 500])
    func `A partial service failure preserves the loaded card`(statusCode: Int) async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubService(dataLoader)
        dataLoader.mock(data: Data(), statusCode: statusCode) { Self.isServiceRequest($0, id: "5088_missing") }
        stubArrivals(dataLoader, try arrivals(pointers: [Self.alexandriaServiceID, "5088_missing"]))
        let viewModel = StopViewModel(application: makeApplication(dataLoader: dataLoader), stopID: Self.fixedRouteStopID)

        await viewModel.refresh()
        await viewModel.onDemandLoader.task?.value
        #expect(viewModel.onDemandServices.map(\.id) == [Self.alexandriaServiceID])
        #expect(viewModel.operationError == nil)
        #expect(onDemandRequestCount(dataLoader) == 2)

        await viewModel.refresh()
        await viewModel.onDemandLoader.task?.value
        let missingRequests = dataLoader.recordedRequestURLs.filter { $0.path.contains("/api/ondemand/service/5088_missing") }
        let expectedRetries = statusCode == 404 ? 0 : 1
        #expect(onDemandRequestCount(dataLoader) == 2 + expectedRetries)
        #expect(missingRequests.count == 1 + expectedRetries)
        #expect(viewModel.onDemandServices.map(\.id) == [Self.alexandriaServiceID])
    }

    /// A stop the server no longer has takes its card with it, as the legacy
    /// page's empty list already does; if the stop comes back, the card reloads.
    @Test func `A stop that goes missing drops its on-demand card`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubService(dataLoader)
        let phase = SendableBox(0)
        let withPointer = try arrivals(pointers: [Self.alexandriaServiceID])
        stubArrivals(dataLoader, phase: phase, index: 0, withPointer)
        stubArrivals(dataLoader, phase: phase, index: 1, Data(), statusCode: 404)
        stubArrivals(dataLoader, phase: phase, index: 2, withPointer)
        let viewModel = StopViewModel(application: makeApplication(dataLoader: dataLoader), stopID: Self.fixedRouteStopID)

        await viewModel.refresh()
        await viewModel.onDemandLoader.task?.value
        #expect(viewModel.onDemandServices.map(\.id) == [Self.alexandriaServiceID])

        phase.value = 1
        await viewModel.refresh()
        #expect(viewModel.stopIsMissing, "fixture premise: the 404 reads as a missing stop")
        #expect(viewModel.onDemandServices.isEmpty)
        #expect(viewModel.onDemandLoader.task == nil)

        phase.value = 2
        await viewModel.refresh()
        await viewModel.onDemandLoader.task?.value
        #expect(viewModel.onDemandServices.map(\.id) == [Self.alexandriaServiceID])
        #expect(onDemandRequestCount(dataLoader) == 2)
    }

    // MARK: - Supersession and cancellation

    /// A refresh that brings a different pointer set cancels the load for the old
    /// one while its request is still held; once let go, that request fails as
    /// cancelled and the load returns from inside its loop without applying.
    @Test func `A newer pointer set cancels an in-flight load`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubService(dataLoader)
        let phase = SendableBox(0)
        stubArrivals(dataLoader, phase: phase, index: 0, try arrivals(pointers: [Self.alexandriaServiceID]))
        stubArrivals(dataLoader, phase: phase, index: 1, try arrivals(pointers: []))
        let gate = GatedDataLoader(dataLoader) { Self.isServiceRequest($0) }
        let viewModel = StopViewModel(application: makeApplication(dataLoader: dataLoader, gate: gate), stopID: Self.fixedRouteStopID)

        await viewModel.refresh()
        let staleTask = try #require(viewModel.onDemandLoader.task)
        await gate.waitForRequest()

        phase.value = 1
        await viewModel.refresh()
        #expect(staleTask.isCancelled)
        #expect(viewModel.onDemandLoader.task == nil)

        gate.releaseRequest()
        await staleTask.value
        #expect(viewModel.onDemandServices.isEmpty, "the superseded load's result never applies")
    }

    /// The network has already answered when the newer fetch cancels the load,
    /// so its loop finishes with a service in hand: only the check after the
    /// loop stands between that stale result and the card.
    @Test func `A superseded load whose response already arrived still never applies`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubService(dataLoader)
        let phase = SendableBox(0)
        stubArrivals(dataLoader, phase: phase, index: 0, try arrivals(pointers: [Self.alexandriaServiceID]))
        stubArrivals(dataLoader, phase: phase, index: 1, try arrivals(pointers: []))
        let gate = GatedDataLoader(dataLoader, gating: { Self.isServiceRequest($0) }, holdsAfterResponse: true)
        let viewModel = StopViewModel(application: makeApplication(dataLoader: dataLoader, gate: gate), stopID: Self.fixedRouteStopID)

        await viewModel.refresh()
        let staleTask = try #require(viewModel.onDemandLoader.task)
        await gate.waitForRequest()
        #expect(onDemandRequestCount(dataLoader) == 1, "the held request has its response")

        phase.value = 1
        await viewModel.refresh()
        gate.releaseRequest()
        await staleTask.value
        #expect(viewModel.onDemandServices.isEmpty, "the superseded load's result never applies")
    }

    /// Pointer set A gives way to a different, non-empty set B while A's load is
    /// held: B's services show, and A's — released afterwards — never replace them.
    @Test func `Only the newer pointer set's services remain`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubService(dataLoader)
        stubService(dataLoader, id: Self.secondServiceID, name: "Night Owl Dial-a-Ride")
        let phase = SendableBox(0)
        stubArrivals(dataLoader, phase: phase, index: 0, try arrivals(pointers: [Self.alexandriaServiceID]))
        stubArrivals(dataLoader, phase: phase, index: 1, try arrivals(pointers: [Self.secondServiceID]))
        let gate = GatedDataLoader(dataLoader) { Self.isServiceRequest($0, id: Self.alexandriaServiceID) }
        let viewModel = StopViewModel(application: makeApplication(dataLoader: dataLoader, gate: gate), stopID: Self.fixedRouteStopID)

        await viewModel.refresh()
        let staleTask = try #require(viewModel.onDemandLoader.task)
        await gate.waitForRequest()

        phase.value = 1
        await viewModel.refresh()
        await viewModel.onDemandLoader.task?.value
        #expect(viewModel.onDemandServices.map(\.id) == [Self.secondServiceID])

        gate.releaseRequest()
        await staleTask.value
        #expect(viewModel.onDemandServices.map(\.id) == [Self.secondServiceID])
    }

    @Test func `Releasing the view model cancels its in-flight on-demand load`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubService(dataLoader)
        stubArrivals(dataLoader, try arrivals(pointers: [Self.alexandriaServiceID]))
        let gate = GatedDataLoader(dataLoader) { Self.isServiceRequest($0) }
        var viewModel: StopViewModel? = StopViewModel(application: makeApplication(dataLoader: dataLoader, gate: gate), stopID: Self.fixedRouteStopID)

        await viewModel?.refresh()
        // The survey fetch holds the view model strongly while it runs.
        await viewModel?.surveyRefreshTask?.value
        let task = try #require(viewModel?.onDemandLoader.task)
        await gate.waitForRequest()

        weak let released = viewModel
        viewModel = nil
        #expect(released == nil)
        #expect(task.isCancelled)

        gate.releaseRequest()
        await task.value
    }
}

//
//  TripPageSheetViewTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import SwiftUI
import Testing
import UIKit
@testable import OBAKitCore
@testable import OBAKit

/// Wiring, lifecycle, back-stack behavior, and Dynamic Type rendering for the
/// native SwiftUI `TripPageSheetView` that backs `AppSheetRoute.tripDetails`.
@MainActor
@Suite(.serialized)
final class TripPageSheetViewTests: OBATestCase {

    private var queue: OperationQueue!
    private var window: UIWindow?

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        window?.rootViewController = nil
        window?.isHidden = true
        queue.cancelAllOperations()
    }

    private func makeDeparture() throws -> ArrivalDeparture {
        try Fixtures.loadRESTAPIPayload(
            type: ArrivalDeparture.self,
            fileName: "arrival-and-departure-for-stop-1_11420.json"
        )
    }

    private func makeTripDetails() throws -> TripDetails {
        try Fixtures.loadRESTAPIPayload(
            type: TripDetails.self,
            fileName: "trip_details_1_18196913.json"
        )
    }

    private func makeSheet(
        application: Application,
        tripConvertible: TripConvertible,
        destinationStopID: StopID? = nil,
        presentingController: @escaping () -> UIViewController? = { nil },
        onMapFocusChanged: @escaping (TripMapFocus?) -> Void = { _ in },
        onSelectStop: @escaping (StopID, TransferContext?) -> Void = { _, _ in },
        onSelectTrip: @escaping (TripConvertible) -> Void = { _ in },
        onClose: @escaping () -> Void = {}
    ) -> TripPageSheetView {
        TripPageSheetView(
            tripConvertible: tripConvertible,
            destinationStopID: destinationStopID,
            makeViewModel: {
                let viewModel = TripViewModel(
                    application: application,
                    tripConvertible: tripConvertible,
                    destinationStopID: destinationStopID
                )
                viewModel.shouldSkipProgrammaticRefresh = { UIAccessibility.isVoiceOverRunning }
                return viewModel
            },
            makePresenter: {
                TripPageActionPresenter(
                    application: application,
                    presentingController: presentingController
                )
            },
            userDefaults: application.userDefaults,
            formatters: application.formatters,
            onMapFocusChanged: onMapFocusChanged,
            onSelectStop: onSelectStop,
            onSelectTrip: onSelectTrip,
            onClose: onClose
        )
    }

    private static func row(sequence: Int, stopID: StopID, date: Date) -> TripStopListModel.Row {
        TripStopListModel.Row(
            id: "\(sequence)-\(stopID)",
            stopID: stopID,
            name: "Stop \(sequence)",
            coordinate: nil,
            date: date,
            isPassed: false,
            isVehicleHere: false,
            isUserStop: false,
            isTerminal: false
        )
    }

    // MARK: - Lifecycle & Map Focus

    @Test
    func `Sheet lifecycle publishes map focus on appear`() async throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let convertible = try Fixtures.tripConvertible()
        var reportedFocus: [TripMapFocus?] = []

        let sheet = makeSheet(
            application: application,
            tripConvertible: convertible,
            onMapFocusChanged: { reportedFocus.append($0) }
        )

        let host = UIHostingController(rootView: sheet.environment(\.isCoveredBySheet, true))
        let testWindow = UIWindow(windowScene: try testWindowScene())
        testWindow.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
        testWindow.rootViewController = host
        testWindow.isHidden = false
        window = testWindow
        host.view.layoutIfNeeded()

        await poll(until: { !reportedFocus.isEmpty }, "sheet did not publish map focus on appear")
        #expect(reportedFocus.first.flatMap { $0 } != nil)
    }

    // MARK: - Stop Navigation & Transfer Context

    @Test
    func `A tapped stop goes to the host`() throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        var selectedStopIDs: [StopID] = []

        let sheet = makeSheet(
            application: application,
            tripConvertible: try Fixtures.tripConvertible(),
            onSelectStop: { stopID, _ in selectedStopIDs.append(stopID) }
        )
        let viewModel = sheet.makeViewModel()
        let presenter = sheet.makePresenter()
        let actions = sheet.makeActions(viewModel: viewModel, presenter: presenter)
        actions.onSelectStop(Self.row(sequence: 4, stopID: "1_75403", date: Date()))

        #expect(selectedStopIDs == ["1_75403"])
    }

    @Test
    func `A tapped stop hands the host the transfer context for that visit`() throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        var contexts: [TransferContext?] = []
        let firstVisit = Date(timeIntervalSince1970: 1_700_000_600)
        let secondVisit = Date(timeIntervalSince1970: 1_700_003_000)

        let sheet = makeSheet(
            application: application,
            tripConvertible: TripConvertible(arrivalDeparture: try makeDeparture()),
            onSelectStop: { _, context in contexts.append(context) }
        )
        let viewModel = sheet.makeViewModel()
        let presenter = sheet.makePresenter()
        let actions = sheet.makeActions(viewModel: viewModel, presenter: presenter)
        actions.onSelectStop(Self.row(sequence: 8, stopID: "1_75403", date: secondVisit))
        actions.onSelectStop(Self.row(sequence: 4, stopID: "1_75403", date: firstVisit))

        #expect(contexts.map { $0?.arrivalTime } == [secondVisit, firstVisit])
        #expect(contexts.map { $0?.fromTripID } == ["1_40989208", "1_40989208"])
    }

    @Test
    func `Tapping the boarding stop yields a nil transfer context`() throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let departure = try makeDeparture()
        var contexts: [TransferContext?] = []

        let sheet = makeSheet(
            application: application,
            tripConvertible: TripConvertible(arrivalDeparture: departure),
            onSelectStop: { _, context in contexts.append(context) }
        )
        let viewModel = sheet.makeViewModel()
        let presenter = sheet.makePresenter()
        let actions = sheet.makeActions(viewModel: viewModel, presenter: presenter)
        actions.onSelectStop(Self.row(sequence: 1, stopID: departure.stopID, date: Date()))

        #expect(contexts.count == 1)
        #expect(contexts.first.flatMap { $0 } == nil)
    }

    // MARK: - Back Stack & Adjacent Trip

    @Test
    func `A trip opened from adjacent trips goes to the host`() throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        var opened: [TripConvertible] = []

        let sheet = makeSheet(
            application: application,
            tripConvertible: try Fixtures.tripConvertible(tripID: "trip_42"),
            onSelectTrip: { opened.append($0) }
        )
        sheet.onSelectTrip(try Fixtures.tripConvertible(tripID: "trip_43"))

        #expect(opened.map(\.tripID) == ["trip_43"])
    }

    @Test
    func `Repeated back action calls host close repeatedly`() throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        var closeCount = 0

        let sheet = makeSheet(
            application: application,
            tripConvertible: try Fixtures.tripConvertible(),
            onClose: { closeCount += 1 }
        )
        let actions = sheet.makeActions(viewModel: sheet.makeViewModel(), presenter: sheet.makePresenter())

        actions.onBack()
        actions.onBack()
        actions.onBack()

        #expect(closeCount == 3)
    }

    @Test
    func `Back action after nested stop selection continues to route to host close`() throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        var selectedStops: [StopID] = []
        var closeCount = 0

        let sheet = makeSheet(
            application: application,
            tripConvertible: TripConvertible(arrivalDeparture: try makeDeparture()),
            onSelectStop: { stopID, _ in selectedStops.append(stopID) },
            onClose: { closeCount += 1 }
        )
        let actions = sheet.makeActions(viewModel: sheet.makeViewModel(), presenter: sheet.makePresenter())

        actions.onSelectStop(Self.row(sequence: 1, stopID: "1_75403", date: Date()))
        #expect(selectedStops == ["1_75403"])

        actions.onBack()
        #expect(closeCount == 1)
    }

    // MARK: - Covered Sheet Lifecycle

    @Test
    func `Covered sheet stops refreshing and resumes when uncovered`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let convertible = try Fixtures.tripConvertible()

        var createdViewModel: TripViewModel?
        let sheet = TripPageSheetView(
            tripConvertible: convertible,
            destinationStopID: nil,
            makeViewModel: {
                let vm = TripViewModel(application: application, tripConvertible: convertible)
                createdViewModel = vm
                return vm
            },
            makePresenter: {
                TripPageActionPresenter(application: application, presentingController: { nil })
            },
            userDefaults: application.userDefaults,
            formatters: application.formatters,
            onMapFocusChanged: { _ in },
            onSelectStop: { _, _ in },
            onSelectTrip: { _ in },
            onClose: {}
        )

        let host = UIHostingController(rootView: AnyView(sheet.environment(\.isCoveredBySheet, false)))
        let testWindow = UIWindow(windowScene: try testWindowScene())
        testWindow.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
        testWindow.rootViewController = host
        testWindow.isHidden = false
        window = testWindow
        host.view.layoutIfNeeded()

        await poll(until: { createdViewModel != nil }, "viewModel never initialized")
        let viewModel = try #require(createdViewModel)

        host.rootView = AnyView(sheet.environment(\.isCoveredBySheet, true))
        host.view.layoutIfNeeded()
        await poll(until: { !viewModel.isLoading && viewModel.loadDataTask == nil }, "covering sheet did not deactivate viewModel")

        #expect(!viewModel.isLoading)
        #expect(viewModel.loadDataTask == nil)
    }

    // MARK: - HostedRender across Dynamic Type (including AX3)

    @Test(arguments: [DynamicTypeSize.large, DynamicTypeSize.xxLarge, DynamicTypeSize.accessibility3])
    func `TripPageSheetView renders cleanly across Dynamic Type sizes including AX3`(
        dynamicTypeSize: DynamicTypeSize
    ) async throws {
        let dataLoader = MockDataLoader(testName: name)
        let tripData = Fixtures.loadData(file: "trip_details_1_18196913.json")
        dataLoader.mock(data: tripData) { $0.url?.path.contains("/api/where/trip-details") ?? false }
        dataLoader.mock(data: Fixtures.loadData(file: "arrival-and-departure-for-stop-1_11420.json")) {
            $0.url?.path.contains("/api/where/arrival-and-departure-for-stop") ?? false
        }
        let emptyShape = #"{"data":{"entry":{"length":0,"points":"","levels":""}},"code":200,"version":2,"text":"OK","currentTime":1700000000000}"#.data(using: .utf8)!
        dataLoader.mock(data: emptyShape) { $0.url?.path.contains("/api/where/shape") ?? false }
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)

        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        application.regionsService.currentRegion = Fixtures.pugetSoundRegion
        let departure = try makeDeparture()
        let viewModel = TripViewModel(
            application: application,
            tripConvertible: TripConvertible(arrivalDeparture: departure)
        )
        viewModel.loadData()
        await viewModel.loadDataTask?.value
        #expect(viewModel.tripDetails != nil)

        let sheet = TripPageSheetView(
            tripConvertible: viewModel.tripConvertible,
            destinationStopID: nil,
            makeViewModel: { viewModel },
            makePresenter: {
                TripPageActionPresenter(application: application, presentingController: { nil })
            },
            userDefaults: application.userDefaults,
            formatters: application.formatters,
            onMapFocusChanged: { _ in },
            onSelectStop: { _, _ in },
            onSelectTrip: { _ in },
            onClose: {}
        )
        // Use a covered environment so appear doesn't fire another load during pixel capture,
        // while rendering the full TripCardView (with live ETA distance), TripStopListView, and TripActionBar.
        let sizedView = sheet
            .environment(\.isCoveredBySheet, true)
            .environment(\.dynamicTypeSize, dynamicTypeSize)

        let render = try HostedRender(sizedView, size: CGSize(width: 390, height: 844))
        #expect(render.width > 0)
        #expect(render.height > 0)

        // Ensure dark text / card content rendered across the frame (not a blank white screen).
        let darkPixelCount = countInkPixels(in: render)
        #expect(darkPixelCount > 100, "Expected rendered ink at \(dynamicTypeSize)")
    }

    @Test func `TripPageView displayRouteName and displayHeadsign fall back through Route displayName when shortName is blank`() throws {
        let ferryRoute = try Fixtures.dictionaryToModel(type: Route.self, dictionary: [
            "id": "95_73",
            "agencyId": "95",
            "shortName": "",
            "longName": "Seattle - Bainbridge Island",
            "type": 4
        ])
        let blankHeadsignTrip = try Fixtures.dictionaryToModel(type: Trip.self, dictionary: [
            "id": "95_trip_1",
            "blockId": "b1",
            "routeId": "95_73",
            "serviceId": "s1",
            "tripHeadsign": ""
        ])

        let routeName = TripPageView.displayRouteName(activeDeparture: nil, departure: nil, route: ferryRoute)
        #expect(routeName == "Seattle - Bainbridge Island")
        #expect(TripPageView.displayHeadsign(departure: nil, trip: blankHeadsignTrip, fallbackRouteName: routeName) == "Seattle - Bainbridge Island")
        #expect(TripPageView.displayHeadsign(departure: nil, trip: nil, fallbackRouteName: routeName) == "Seattle - Bainbridge Island")
    }

    private func countInkPixels(in render: HostedRender) -> Int {
        var count = 0
        for y in stride(from: 0, to: render.height, by: 4) {
            for x in stride(from: 0, to: render.width, by: 4) {
                if render.luminance(x: x, y: y) < 160 {
                    count += 1
                }
            }
        }
        return count
    }
}

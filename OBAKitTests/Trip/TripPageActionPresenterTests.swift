//
//  TripPageActionPresenterTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import MapKit
import SwiftUI
import Testing
import UIKit
@testable import OBAKitCore
@testable import OBAKit

/// Tests `TripPageActionPresenter` and `TripPageView` flows shared by
/// `TripPageSheetView` and `TripPageViewController`: ghost bus reporting,
/// trip sharing, live ETA distance, stop navigation, and Dynamic Type rendering.
@MainActor
@Suite(.serialized)
final class TripPageActionPresenterTests: OBATestCase {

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

    private func makeDeparture() throws -> ArrivalDeparture {
        let stopArrivals = try Fixtures.loadRESTAPIPayload(
            type: StopArrivals.self,
            fileName: "arrivals-and-departures-for-stop-1_10914.json"
        )
        return try #require(stopArrivals.arrivalsAndDepartures.first)
    }

    private func makeHostController() throws -> UIViewController {
        let host = UIViewController()
        let testWindow = UIWindow(windowScene: try testWindowScene())
        testWindow.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        testWindow.rootViewController = host
        testWindow.isHidden = false
        window = testWindow
        return host
    }

    private func waitForPresentation(on controller: UIViewController) async -> UIViewController? {
        await poll(until: { controller.presentedViewController != nil }, "controller never presented")
        return controller.presentedViewController
    }

    // MARK: - Ghost Bus Report

    @Test
    func `Ghost bus draft prefers departure fields when ArrivalDeparture is present`() throws {
        let app = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        app.regionsService.currentRegion = Fixtures.pugetSoundRegion
        let presenter = TripPageActionPresenter(application: app, presentingController: { nil })

        let departure = try makeDeparture()
        let convertible = TripConvertible(arrivalDeparture: departure)
        let draft = try #require(presenter.makeGhostBusReportDraft(convertible: convertible))

        #expect(draft.tripID == departure.tripID)
        #expect(draft.stopID == departure.stopID)
        #expect(draft.routeID == departure.routeID)
        #expect(draft.vehicleID == departure.vehicleID)
        #expect(draft.stopSequence == departure.stopSequence)
        #expect(presenter.canReportGhostBus(convertible: convertible) == (app.features.obaco == .running))
    }

    @Test
    func `Ghost bus report presents GhostBusReportView sheet`() async throws {
        let app = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        app.regionsService.currentRegion = Fixtures.pugetSoundRegion
        let host = try makeHostController()
        let presenter = TripPageActionPresenter(application: app, presentingController: { host })

        let departure = try makeDeparture()
        presenter.showGhostBusReport(for: TripConvertible(arrivalDeparture: departure))

        let presented = await waitForPresentation(on: host)
        #expect(presented is UIHostingController<GhostBusReportView>)
    }

    @Test(arguments: [false, true])
    func `Ghost bus reports always use the trip source region`(switchBeforeOpening: Bool) async throws {
        let dataLoader = MockDataLoader(testName: name)
        let tampa = Fixtures.tampaRegion
        let puget = Fixtures.pugetSoundRegion
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: tampa.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        dataLoader.mock(data: Fixtures.loadData(file: "create_ghost_bus_report.json")) {
            $0.httpMethod == "POST" && $0.url?.path.hasSuffix("/ghost_bus_reports") == true
        }
        let app = buildApplication(queue: queue, dataLoader: dataLoader, regionsFileStorage: makeRegionsFileStorage())
        app.regionsService.automaticallySelectRegion = false
        app.regionsService.currentRegion = switchBeforeOpening ? tampa : puget

        let data = Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_10914.json")
        let decoder = JSONDecoder.RESTDecoder()
        decoder.userInfo[References.regionIdentifierUserInfoKey] = puget.id
        let arrivals = try decoder.decode(RESTAPIResponse<StopArrivals>.self, from: data).entry
        let departure = try #require(arrivals.arrivalsAndDepartures.first)
        let convertible = TripConvertible(arrivalDeparture: departure)
        let presenter = TripPageActionPresenter(application: app, presentingController: { nil })
        let draft = try #require(presenter.makeGhostBusReportDraft(convertible: convertible))
        let form = presenter.makeGhostBusReportView(draft: draft, convertible: convertible, onDismiss: {})

        app.regionsService.currentRegion = tampa
        try #require(app.obacoService?.regionID == tampa.id)
        try await form.submit(15, nil, false)

        let reportPaths = dataLoader.recordedRequests.compactMap {
            $0.httpMethod == "POST" && $0.url?.path.hasSuffix("/ghost_bus_reports") == true ? $0.url?.path : nil
        }
        #expect(reportPaths == ["/api/v2/regions/\(puget.id)/ghost_bus_reports"])
    }

    @Test
    func `Ghost bus submission errors expose rider-facing localized descriptions`() {
        #expect(TripPageActionPresenter.GhostBusReportSubmissionError.serviceUnavailable.errorDescription?.isEmpty == false)
        #expect(TripPageActionPresenter.GhostBusReportSubmissionError.alreadyReported.errorDescription?.isEmpty == false)
    }

    // MARK: - Share Action

    @Test
    func `Share capability requires an arrival departure`() throws {
        let app = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let presenter = TripPageActionPresenter(application: app, presentingController: { nil })

        let departure = try makeDeparture()
        #expect(presenter.canShareTrip(for: departure))
        #expect(!presenter.canShareTrip(for: nil))
    }

    @Test
    func `Share action presents destination stop picker`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: URLError(.notConnectedToInternet)) {
            $0.url?.path.contains("/api/where/trip-details") ?? false
        })
        let app = buildApplication(queue: queue, dataLoader: dataLoader)
        app.regionsService.currentRegion = Fixtures.pugetSoundRegion
        let host = try makeHostController()
        let presenter = TripPageActionPresenter(application: app, presentingController: { host })

        let departure = try makeDeparture()
        presenter.shareTrip(for: departure)

        let presented = await waitForPresentation(on: host)
        let nav = try #require(presented as? UINavigationController)
        #expect(nav.topViewController is DestinationStopPickerController)
    }

    @Test
    func `makeActions wires canShare and onShare into TripPageActions`() throws {
        let app = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        app.regionsService.currentRegion = Fixtures.pugetSoundRegion
        let departure = try makeDeparture()
        let viewModel = TripViewModel(application: app, tripConvertible: TripConvertible(arrivalDeparture: departure))
        let presenter = TripPageActionPresenter(application: app, presentingController: { nil })

        let actions = presenter.makeActions(
            viewModel: viewModel,
            convertible: viewModel.tripConvertible,
            details: viewModel.tripDetails,
            onBack: {},
            onSelectStop: { _ in },
            onSelectTrip: { _ in }
        )

        #expect(actions.canShare)
    }

    // MARK: - Live ETA Distance

    @Test
    func `TripCardView includes live ETA distance in accessibility label for predicted departure`() throws {
        let departure = try makeDeparture()
        let formatter = MKDistanceFormatter()

        let expectedDistance = TripETADistance.make(departure: departure, formatter: formatter)
        let card = TripCardView(
            departure: departure,
            routeShortName: departure.routeShortName,
            headsign: departure.tripHeadsign ?? "",
            routeColor: .blue,
            routeTextColor: nil,
            provenance: nil
        )

        let label = card.accessibilityText
        if let expectedDistance {
            #expect(label.contains(expectedDistance.accessibilityText))
        } else {
            #expect(!label.isEmpty)
        }
    }

    // MARK: - HostedRender across Dynamic Type

    @Test(arguments: [DynamicTypeSize.large, DynamicTypeSize.accessibility3])
    func `TripActionBar renders with share and ghost bus menu across Dynamic Type including AX3`(
        dynamicTypeSize: DynamicTypeSize
    ) throws {
        let bar = TripActionBar(
            canStartLiveActivity: true,
            isTrackingLiveActivity: false,
            canSchedule: true,
            canAlarm: true,
            hasAlarm: false,
            canReportGhostBus: true,
            canShare: true,
            maxHeight: 340,
            onLiveActivity: {},
            onBookmark: {},
            onSchedule: {},
            onAlarm: {},
            onReportGhostBus: {},
            onShare: {}
        )
        .environment(\.dynamicTypeSize, dynamicTypeSize)

        let render = try HostedRender(VStack { Spacer(); bar }, size: CGSize(width: 390, height: 500))
        #expect(render.width > 0)
        #expect(render.height > 0)
    }

    // MARK: - Classic Controller Vehicle Estimation & Presenter Alarm State

    private let estimatedPosition = VehicleEstimate(
        coordinate: CLLocationCoordinate2D(latitude: 47.65, longitude: -122.31),
        distanceAlongShape: 100,
        progress: 0.25,
        bearingDegrees: 90,
        fixTime: Date(),
        fixAge: 5,
        mode: .estimated,
        shouldSnap: false
    )

    @Test
    func `Classic TripPageViewController renders the new isVehiclePositionEstimated without willSet lag`() async throws {
        let app = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        app.regionsService.currentRegion = Fixtures.pugetSoundRegion
        let departure = try makeDeparture()
        let controller = TripPageViewController(application: app, arrivalDeparture: departure)
        controller.loadViewIfNeeded()

        #expect(controller.rootView.isVehiclePositionEstimated == false)

        controller.focusDriver.applyVehicleEstimate(estimatedPosition)
        await poll(until: { controller.rootView.isVehiclePositionEstimated })

        let raw = VehicleEstimate(
            coordinate: CLLocationCoordinate2D(latitude: 47.65, longitude: -122.31),
            distanceAlongShape: nil,
            progress: nil,
            bearingDegrees: nil,
            fixTime: Date(),
            fixAge: 0,
            mode: .raw(.offShape),
            shouldSnap: false
        )
        controller.focusDriver.applyVehicleEstimate(raw)
        await poll(until: { !controller.rootView.isVehiclePositionEstimated })
    }

    /// The #2581 bug: a render read state from before the change that caused it.
    /// One change now means one render, and that render reads everything as it
    /// stands, the alarm set since the last one included.
    @Test
    func `Classic TripPageViewController renders the new estimate and the new alarm state in one pass`() async throws {
        let app = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        app.regionsService.currentRegion = Fixtures.pugetSoundRegion
        let departure = try makeDeparture()
        let controller = TripPageViewController(application: app, arrivalDeparture: departure)
        controller.loadViewIfNeeded()
        #expect(!controller.rootView.hasAlarm)
        #expect(!controller.rootView.isVehiclePositionEstimated)
        let renders = controller.renderCount

        let alarm = try Fixtures.loadAlarm()
        alarm.deepLink = ArrivalDepartureDeepLink(arrivalDeparture: departure, regionID: Fixtures.pugetSoundRegion.regionIdentifier)
        alarm.set(tripDate: Date(timeIntervalSinceNow: 900), alarmOffset: 5)
        app.userDataStore.add(alarm: alarm)
        controller.focusDriver.applyVehicleEstimate(estimatedPosition)
        await poll(until: { controller.renderCount > renders })

        #expect(controller.renderCount == renders + 1)
        #expect(controller.rootView.isVehiclePositionEstimated)
        #expect(controller.rootView.hasAlarm)
    }

    @Test
    func `refreshAlarmState skips onStateChanged when notify is false`() throws {
        let app = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        app.regionsService.currentRegion = Fixtures.pugetSoundRegion
        let departure = try makeDeparture()
        let alarm = try Fixtures.loadAlarm()
        alarm.deepLink = ArrivalDepartureDeepLink(arrivalDeparture: departure, regionID: Fixtures.pugetSoundRegion.regionIdentifier)
        alarm.set(tripDate: Date(timeIntervalSinceNow: 900), alarmOffset: 5)
        app.userDataStore.add(alarm: alarm)

        let presenter = TripPageActionPresenter(application: app, presentingController: { nil })
        var changeCount = 0
        presenter.onStateChanged = { changeCount += 1 }

        let silentAlarm = presenter.refreshAlarmState(for: departure, notify: false)
        #expect(silentAlarm == alarm)
        #expect(presenter.existingAlarm == alarm)
        #expect(changeCount == 0)

        let cleared = presenter.refreshAlarmState(for: nil, notify: true)
        #expect(cleared == nil)
        #expect(presenter.existingAlarm == nil)
        #expect(changeCount == 1)
    }
}

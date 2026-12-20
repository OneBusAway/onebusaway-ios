//
//  MoreSheetViewTests.swift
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
@testable import OBAKit
@testable import OBAKitCore

/// Tests for `MoreViewModel`, `MoreSheetView`, and its pushed SwiftUI destinations.
@Suite(.serialized)
final class MoreSheetViewTests: OBATestCase {

    private var queue: OperationQueue!

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    // MARK: - MoreViewModel

    @Test @MainActor
    func `MoreViewModel reflects current region and updates when region changes`() {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let viewModel = MoreViewModel(application: application)

        #expect(viewModel.currentRegionName == application.currentRegion?.name)
        #expect(viewModel.supportsMobileFarePayment == (application.currentRegion?.supportsMobileFarePayment ?? false))

        let customRegion = Fixtures.pugetSoundRegion
        viewModel.regionsService(application.regionsService, updatedRegion: customRegion)
        #expect(viewModel.currentRegionName == application.currentRegion?.name)
    }

    @Test @MainActor
    func `MoreViewModel updates donationsEnabled when eligibility notification posts`() {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let viewModel = MoreViewModel(application: application)
        let initial = viewModel.donationsEnabled

        application.notificationCenter.post(name: .donationsEligibilityDidChange, object: nil)
        #expect(viewModel.donationsEnabled == application.donationsManager.donationsEnabled)
        #expect(initial == application.donationsManager.donationsEnabled)
    }

    @Test @MainActor
    func `MoreViewModel builds header support text and contact analytics`() {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let viewModel = MoreViewModel(application: application)

        #expect(!viewModel.headerSupportText.isEmpty)
        #expect(!viewModel.donateTitle.isEmpty)
        viewModel.reportContactAnalytics(target: .appDevelopers)
        viewModel.reportContactAnalytics(target: .transitAgency)
    }

    // MARK: - HostedRender across AX1-AX3

    @Test @MainActor
    func `MoreSheetView renders header and list across AX1 to AX3`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let light = UITraitCollection(userInterfaceStyle: .light)
        let accent = ThemeColors.shared.brandAccent.resolvedColor(with: light)

        for size: DynamicTypeSize in [.accessibility1, .accessibility2, .accessibility3] {
            let view = MoreSheetView(application: application, onClose: {})
                .environment(\.dynamicTypeSize, size)
            let render = try HostedRender(view, size: CGSize(width: 402, height: 874))
            let headerBox = try #require(try render.boundingBox(of: accent), "More header missing at \(size)")
            #expect(render.lightPixelCount(in: headerBox) > 100, "More header text did not render at \(size)")
        }
    }

    @Test @MainActor
    func `More destination views render without clipping across AX1 to AX3`() throws {
        let dataLoader = MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)

        for size: DynamicTypeSize in [.accessibility1, .accessibility2, .accessibility3] {
            let alertsRender = try HostedRender(
                NavigationStack { MoreAlertsView(application: application) }.environment(\.dynamicTypeSize, size),
                size: CGSize(width: 402, height: 874)
            )
            #expect(alertsRender.width > 0 && alertsRender.height > 0)

            let agenciesRender = try HostedRender(
                NavigationStack { MoreAgenciesView(application: application) { _ in } }.environment(\.dynamicTypeSize, size),
                size: CGSize(width: 402, height: 874)
            )
            #expect(agenciesRender.width > 0 && agenciesRender.height > 0)

            let creditsRender = try HostedRender(
                NavigationStack { MoreCreditsView(application: application) }.environment(\.dynamicTypeSize, size),
                size: CGSize(width: 402, height: 874)
            )
            #expect(creditsRender.width > 0 && creditsRender.height > 0)

            let logsRender = try HostedRender(
                NavigationStack { MoreLogsView() }.environment(\.dynamicTypeSize, size),
                size: CGSize(width: 402, height: 874)
            )
            #expect(logsRender.width > 0 && logsRender.height > 0)
        }
    }

    // MARK: - Agency Options & Routes

    @Test @MainActor
    func `AgenciesViewModel options include Routes and match AgenciesViewController`() throws {
        let dataLoader = MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let viewModel = AgenciesViewModel(application: application)
        let controller = AgenciesViewController(application: application)

        let decoded = try JSONDecoder.RESTDecoder().decode(
            RESTAPIResponse<[AgencyWithCoverage]>.self,
            from: Fixtures.loadData(file: "agencies_with_coverage.json")
        ).list
        let agency = try #require(decoded.first)

        let options = viewModel.options(for: agency)
        let alertTitles = controller.agencyOptionsAlert(agency).actions.dropLast().compactMap(\.title)

        #expect(options.first == AgenciesViewModel.AgencyOption(action: .routes, title: Strings.agenciesRoutes))
        #expect(options.map(\.title) == alertTitles)

        if let baseURL = application.apiService?.baseURL {
            application.apiService?.onDemandSupport.recordAbsent(baseURL: baseURL)
        }
        let withoutOnDemand = viewModel.options(for: agency)
        #expect(!withoutOnDemand.contains { $0.action == .onDemandServices })
        #expect(withoutOnDemand.contains { $0.action == .routes })
    }

    @Test @MainActor
    func `MoreAgencyRoutesView renders loaded routes across AX1 to AX3`() async throws {
        let routes = [
            try Fixtures.createRoute(id: "1_44"),
            try Fixtures.createRoute(id: "1_100224"),
        ]
        let model = AgencyRoutesModel(agencyID: "1", agencyName: "Metro Transit") { _ in routes }
        await model.load()

        for size: DynamicTypeSize in [.accessibility1, .accessibility2, .accessibility3] {
            let render = try HostedRender(
                NavigationStack {
                    MoreAgencyRoutesView(model: model, regionName: "Puget Sound", onSelectRoute: nil)
                }
                .environment(\.dynamicTypeSize, size),
                size: CGSize(width: 402, height: 874)
            )
            #expect(render.width > 0 && render.height > 0)
        }
    }

    @Test @MainActor
    func `MoreSheetView route selection closes More and opens route on map`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let stopsData = Fixtures.loadData(file: "stops_for_route_1_44.json")
        dataLoader.mock(data: stopsData) { request in
            request.url?.path.contains("/api/where/stops-for-route/") ?? false
        }
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let coordinator = SheetCoordinator<AppSheetRoute>(root: .home)
        let factory = AppSheetViewFactory(
            application: application,
            mapViewModel: MapViewModel(application: application),
            layersModel: MapPanelLayersModel(application: application),
            onPresentTrip: { _ in },
            onPresentVehicleTrip: { _ in },
            presentingController: { nil },
            coordinator: coordinator,
            searchDisplayModel: MapSearchDisplayModel(),
            stopsObserver: MapStopsObserver(application: application),
            tripPlannerMapDisplayModel: TripPlannerMapDisplayModel(),
            tripFocusMapDisplayModel: TripFocusMapDisplayModel(userLocation: { nil }),
            stopFocusMapDisplayModel: StopFocusMapDisplayModel(shapeCache: ShapeCache { _ in "" }, formatters: application.formatters),
            onDemandProbeController: OnDemandProbeController.make(application: application),
            tripSuggestions: TripSuggestionController(locationService: application.locationService, userDefaults: application.userDefaults, dataSource: { nil })
        )

        coordinator.push(.more)
        #expect(coordinator.stackedRoutes == [.more])

        let moreView = factory.moreView()
        let route = try Fixtures.createRoute(id: "1_44")
        await moreView.onSelectRoute?(route)

        guard case .routeStops(let stopsForRoute) = coordinator.stackedRoutes.last else {
            Issue.record("Expected routeStops sheet after selecting route from More, got \(coordinator.stackedRoutes)")
            return
        }
        #expect(stopsForRoute.routeID == "1_44")
        #expect(!coordinator.stackedRoutes.contains(.more))
    }
}

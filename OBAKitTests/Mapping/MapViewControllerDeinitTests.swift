//
//  MapViewControllerDeinitTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import FloatingPanel
import Foundation
import MapKit
import OTPKit
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

/// Verifies `MapViewController` and its classic coordinators deallocate cleanly
/// with zero retained observers, timers, tasks, or gesture recognizers.
@MainActor
@Suite(.serialized)
final class MapViewControllerDeinitTests: OBATestCase {

    private var queue: OperationQueue!
    private var application: Application!

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.onUnmatchedRequest = MockDataLoader.throwOnUnmatchedRequest
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        Fixtures.stubOnDemandViewportProbe(dataLoader: dataLoader)
        dataLoader.mock(data: Fixtures.loadData(file: "pugetsound-weather.json")) { request in
            request.url?.path.contains("/weather.json") ?? false
        }
        application = buildApplication(queue: queue, dataLoader: dataLoader)
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    @Test func `MapViewController and its classic coordinators release cleanly with zero retained observers`() async {
        let allowedLocationDelegates: Set<ObjectIdentifier> = [
            ObjectIdentifier(application),
            ObjectIdentifier(application.regionsService),
            ObjectIdentifier(application.mapRegionManager),
            ObjectIdentifier(application.proximityAlertManager)
        ]
        let baselineGestureCount = application.mapRegionManager.mapView.gestureRecognizers?.count ?? 0

        weak var weakController: MapViewController?
        weak var weakViewModel: MapViewModel?
        weak var weakToolbarCoordinator: MapClassicToolbarCoordinator?
        weak var weakSearchCoordinator: MapClassicSearchCoordinator?
        weak var weakPanelBridge: MapPanelStateBridge?
        weak var weakLocationPromptPresenter: MapLocationPromptPresenter?
        weak var weakFloatingPanel: OBAFloatingPanelController?
        weak var weakMapPanelController: MapFloatingPanelController?
        weak var weakLayerRegistrar: MapLayerRegistrar?
        weak var weakOnDemandProbe: OnDemandProbeController?

        autoreleasepool {
            let controller = MapViewController(application: application)
            controller.loadViewIfNeeded()
            controller.viewWillAppear(false)
            controller.viewDidAppear(false)
            controller.mapRegionManagerDataLoadingStarted(controller.mapRegionManager)
            controller.viewWillDisappear(false)

            weakController = controller
            weakViewModel = controller.viewModel
            weakToolbarCoordinator = controller.toolbarCoordinator
            weakSearchCoordinator = controller.searchCoordinator
            weakPanelBridge = controller.panelBridge
            weakLocationPromptPresenter = controller.locationPromptPresenter
            weakFloatingPanel = controller.floatingPanel
            weakMapPanelController = controller.panelBridge.mapPanelController
            weakLayerRegistrar = controller.mapLayerRegistrar
            weakOnDemandProbe = controller.onDemandProbeController
        }

        // Allow in-flight viewModel.start() weather/survey tasks to finish releasing weakViewModel.
        await poll(until: { weakViewModel == nil })

        #expect(weakController == nil)
        #expect(weakViewModel == nil)
        #expect(weakToolbarCoordinator == nil)
        #expect(weakSearchCoordinator == nil)
        #expect(weakPanelBridge == nil)
        #expect(weakLocationPromptPresenter == nil)
        #expect(weakFloatingPanel == nil)
        #expect(weakMapPanelController == nil)
        #expect(weakLayerRegistrar == nil)
        #expect(weakOnDemandProbe == nil)

        let remainingLocationDelegateIDs = Set(application.locationService.delegates.allObjects.map(ObjectIdentifier.init))
        #expect(
            remainingLocationDelegateIDs.isSubset(of: allowedLocationDelegates),
            "Unexpected retained location delegates: \(application.locationService.delegates.allObjects.map { String(describing: type(of: $0)) })"
        )
        #expect(application.mapRegionManager.mapViewDelegate == nil)
        #expect((application.mapRegionManager.mapView.gestureRecognizers?.count ?? 0) == baselineGestureCount)

        // Posting observed notifications after deinit must remain a safe no-op.
        application.notificationCenter.post(name: UIApplication.willResignActiveNotification, object: nil)
        application.notificationCenter.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        application.notificationCenter.post(name: .bookmarksDidChange, object: nil)
        application.notificationCenter.post(name: .rentalsDeepLinkPending, object: nil)
        application.notificationCenter.post(name: Notifications.itinerariesUpdated, object: nil)
        application.notificationCenter.post(name: Notifications.tripStarted, object: nil)
        NotificationCenter.default.post(name: .mapLayerEnabledStateDidChange, object: nil)
        NotificationCenter.default.post(name: .mapLayerAvailabilityDidChange, object: nil)
        NotificationCenter.default.post(name: .rentalRangeFilterDidChange, object: nil)

        #expect(weakController == nil)
    }

    @Test func `Toolbar coordinator invalidates loading timer and releases on deinit`() {
        weak var weakCoordinator: MapClassicToolbarCoordinator?
        weak var weakTimer: Timer?

        autoreleasepool {
            let viewModel = MapViewModel(application: application, initialMapType: .standard)
            let coordinator = MapClassicToolbarCoordinator(application: application, viewModel: viewModel)
            coordinator.bind { _ in }
            coordinator.dataLoadingStarted()

            weakCoordinator = coordinator
            weakTimer = coordinator.loadingIndicatorTimer
            #expect(weakTimer?.isValid == true)
        }

        #expect(weakCoordinator == nil)
        #expect(weakTimer?.isValid != true)
    }

    @Test func `Location prompt presenter cancels pending feedback work item and releases on deinit`() {
        weak var weakPresenter: MapLocationPromptPresenter?
        var workItem: DispatchWorkItem?

        autoreleasepool {
            let viewModel = MapViewModel(application: application, initialMapType: .standard)
            let presenter = MapLocationPromptPresenter(application: application)
            presenter.bind(to: viewModel)
            presenter.scheduleFeedbackPrompt()

            weakPresenter = presenter
            workItem = presenter.feedbackPromptWorkItem
            #expect(workItem != nil)
        }

        #expect(weakPresenter == nil)
        #expect(workItem?.isCancelled == true)
    }

    @Test func `Search coordinator and panel state bridge release cleanly on deinit`() async {
        weak var weakSearchCoordinator: MapClassicSearchCoordinator?
        weak var weakPanelBridge: MapPanelStateBridge?
        weak var weakFloatingPanel: OBAFloatingPanelController?
        weak var weakMapPanel: MapFloatingPanelController?

        autoreleasepool {
            let searchCoordinator = MapClassicSearchCoordinator(application: application)
            searchCoordinator.handleNoSearchResults(
                SearchResponse(request: SearchRequest(query: "missing", type: .address), results: [], boundingRegion: nil, error: nil)
            )
            weakSearchCoordinator = searchCoordinator

            let panelBridge = MapPanelStateBridge(application: application)
            weakFloatingPanel = panelBridge.floatingPanel
            weakMapPanel = panelBridge.mapPanelController
            weakPanelBridge = panelBridge
        }

        await Task.yield()

        #expect(weakSearchCoordinator == nil)
        #expect(weakPanelBridge == nil)
        #expect(weakFloatingPanel == nil)
        #expect(weakMapPanel == nil)
    }

    @Test func `Status pill sits directly above toolbar and below floating panel in view hierarchy`() throws {
        let controller = MapViewController(application: application)
        controller.loadViewIfNeeded()

        let subviews = controller.view.subviews
        let toolbarIndex = try #require(subviews.firstIndex(where: { $0 === controller.toolbarCoordinator.toolbar }))
        let statusIndex = try #require(subviews.firstIndex(where: { $0 === controller.locationPromptPresenter.mapStatusView }))
        let panelIndex = try #require(subviews.firstIndex(where: { $0 === controller.floatingPanel.view }))

        #expect(statusIndex == toolbarIndex + 1)
        #expect(statusIndex < panelIndex)
    }
}

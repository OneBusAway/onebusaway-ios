//
//  RouteStopsViewController.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import UIKit
import FloatingPanel
import OBAKitCore

/// The classic layout's stop list for a searched route, in a panel over the map.
/// The list is `RouteStopsView`, the one the map panel's sheet shows; this
/// controller opens the stop page and the schedule, closes the panel, and has the
/// map draw the direction the rider picks.
class RouteStopsViewController: UIViewController, AppContext {

    /// The OBA application object
    let application: Application

    weak var delegate: ModalDelegate?
    let stopsForRoute: StopsForRoute

    /// The direction the list shows and the map draws: the route's first until the
    /// rider picks another, which is also what the map draws when the route's
    /// search result appears. Nil for a route with no directions.
    private(set) var selectedDirectionID: StopsForRoute.Direction.ID?

    private(set) lazy var hostingController = UIHostingController(rootView: makeListView())

    /// The route's running vehicles, placed in the list. This layout's map doesn't
    /// draw them.
    let routeVehicles: RouteVehiclesModel

    init(application: Application, stopsForRoute: StopsForRoute, delegate: ModalDelegate?) {
        self.application = application
        self.stopsForRoute = stopsForRoute
        self.delegate = delegate
        self.selectedDirectionID = stopsForRoute.directions.first?.id
        self.routeVehicles = RouteVehiclesModel(stopsForRoute: stopsForRoute, application: application)

        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func makeListView() -> RouteStopsView {
        RouteStopsView(
            stopsForRoute: stopsForRoute,
            application: application,
            selectedDirectionID: selectedDirectionID,
            routeVehicles: routeVehicles,
            onClose: { [weak self] in
                self?.close()
            },
            onSelectStop: { [weak self] row in
                guard let self else { return }
                self.application.viewRouter.navigateTo(stopID: row.stopID, from: self)
            },
            onShowSchedule: { [weak self] _ in
                self?.showSchedule()
            },
            onSelectDirection: { [weak self] direction in
                self?.select(direction)
            },
            onSelectVehicle: { [weak self] vehicle in
                guard let self else { return }
                let trip = application.viewRouter.makeTripController(tripConvertible: TripConvertible(tripDetails: vehicle.trip))
                application.viewRouter.navigate(to: trip, from: self)
            },
            onSelectAlert: { [weak self] alert in
                guard let self else { return }
                self.application.viewRouter.navigateTo(alert: alert, from: self)
            }
        )
    }

    private func close() {
        delegate?.dismissModalController(self)
    }

    /// Shows `direction` in the list and on the map. The list is rebuilt around
    /// the new direction; SwiftUI keeps the views that did not change.
    private func select(_ direction: StopsForRoute.Direction) {
        selectedDirectionID = direction.id
        hostingController.rootView = makeListView()
        application.mapRegionManager.show(direction: direction, of: stopsForRoute)
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        if let route = stopsForRoute.route {
            application.userDataStore.addRecentRoute(route)
        }

        // The grouped colour the UIKit list sat on, so its cards keep their edges.
        view.backgroundColor = .systemGroupedBackground

        hostingController.view.backgroundColor = .clear
        addChild(hostingController)
        view.addSubview(hostingController.view)
        hostingController.view.pinToSuperview(.edges)
        hostingController.didMove(toParent: self)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        routeVehicles.isOnScreen = true
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        routeVehicles.isOnScreen = false
    }

    /// Lets the panel follow the list, so a flick at the half detent expands it, as
    /// it did for the UIKit list. A SwiftUI `List` has no public handle on its scroll
    /// view, so it is found by walking the hierarchy, as `StopSheetPresenter` does;
    /// if none turns up, the panel still drags by its grabber and title bar.
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard let panel = parent as? FloatingPanelController,
              let scrollView = hostingController.view.nearestDescendantScrollView() else { return }
        panel.track(scrollView: scrollView)
    }

    /// The row that calls this is hidden when the server has no schedule-for-route
    /// (OBA 2.0.x): a route sheet has no stop to fall back to.
    func showSchedule() {
        let controller = ScheduleForRouteViewController(routeID: stopsForRoute.id, application: application)
        application.viewRouter.present(controller, from: self)
    }
}

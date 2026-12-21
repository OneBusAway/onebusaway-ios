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
/// controller opens the stop page and the schedule, and closes the panel.
class RouteStopsViewController: UIViewController, AppContext {

    /// The OBA application object
    let application: Application

    weak var delegate: ModalDelegate?
    let stopsForRoute: StopsForRoute

    private(set) lazy var hostingController = UIHostingController(rootView: RouteStopsView(
        stopsForRoute: stopsForRoute,
        application: application,
        onClose: { [weak self] in
            self?.close()
        },
        onSelectStop: { [weak self] row in
            guard let self else { return }
            self.application.viewRouter.navigateTo(stopID: row.stopID, from: self)
        },
        onShowSchedule: { [weak self] _ in
            self?.showSchedule()
        }
    ))

    init(application: Application, stopsForRoute: StopsForRoute, delegate: ModalDelegate?) {
        self.application = application
        self.stopsForRoute = stopsForRoute
        self.delegate = delegate

        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func close() {
        delegate?.dismissModalController(self)
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        // The grouped colour the UIKit list sat on, so its cards keep their edges.
        view.backgroundColor = .systemGroupedBackground

        hostingController.view.backgroundColor = .clear
        addChild(hostingController)
        view.addSubview(hostingController.view)
        hostingController.view.pinToSuperview(.edges)
        hostingController.didMove(toParent: self)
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

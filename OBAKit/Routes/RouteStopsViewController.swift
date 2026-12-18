//
//  RouteStopsViewController.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import UIKit
import MapKit
import Contacts
import SafariServices
import OBAKitCore

class RouteStopsViewController: VisualEffectViewController,
    AppContext,
    OBAListViewDataSource,
    Scrollable {

    /// The OBA application object
    let application: Application

    weak var delegate: ModalDelegate?
    let stopsForRoute: StopsForRoute

    private let titleView = FloatingPanelTitleView.autolayoutNew()
    private let listView = OBAListView()
    var scrollView: UIScrollView { listView }

    init(application: Application, stopsForRoute: StopsForRoute, delegate: ModalDelegate?) {
        self.application = application
        self.stopsForRoute = stopsForRoute
        self.delegate = delegate

        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func close() {
        delegate?.dismissModalController(self)
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        titleView.titleLabel.text = Self.title(for: stopsForRoute)
        titleView.subtitleLabel.text = Self.subtitle(for: stopsForRoute)
        titleView.closeButton.addTarget(self, action: #selector(close), for: .touchUpInside)

        listView.obaDataSource = self
        listView.showsVerticalScrollIndicator = false
        listView.backgroundColor = nil

        let stack = UIStackView.verticalStack(arrangedSubviews: [titleView, listView])
        visualEffectView.contentView.addSubview(stack)
        stack.pinToSuperview(.edges)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        listView.applyData()
    }

    func items(for listView: OBAListView) -> [OBAListViewSection] {
        let rows = Self.rows(for: stopsForRoute) { [weak self] stopID in
            guard let self else { return }
            self.application.viewRouter.navigateTo(stopID: stopID, from: self)
        }

        var sections = [OBAListViewSection]()
        // No stops means no list in `RouteStopsSheetView`, so no row there either.
        if !rows.isEmpty, ScheduleViewControllerFactory.canPresentSchedule(stopID: nil, application: application) {
            var schedule = OBAListRowView.DefaultViewModel(title: Strings.schedule) { [weak self] _ in
                self?.showSchedule()
            }
            schedule.image = UIImage(systemName: "calendar")
            sections.append(OBAListViewSection(id: "schedule", contents: [schedule]))
        }
        sections.append(OBAListViewSection(id: "stops", contents: rows))
        return sections
    }

    /// The row that calls this is hidden when the server has no schedule-for-route
    /// (OBA 2.0.x): a route sheet has no stop to fall back to.
    func showSchedule() {
        let controller = ScheduleForRouteViewController(routeID: stopsForRoute.id, application: application)
        application.viewRouter.present(controller, from: self)
    }

    // MARK: - Presentation

    /// `StopsForRoute.route` is an implicitly-unwrapped optional populated by
    /// `HasReferences`. A payload whose references omitted the route leaves it nil,
    /// so the header coalesces instead of trapping — the same treatment
    /// `RouteStopsSheetView` gives it.
    static func title(for stopsForRoute: StopsForRoute) -> String {
        stopsForRoute.route?.displayName ?? ""
    }

    /// `Route.agency` is populated the same way, and may be missing even when the
    /// route resolved. Falling through to nil leaves the subtitle blank rather
    /// than crashing the sheet.
    static func subtitle(for stopsForRoute: StopsForRoute) -> String? {
        stopsForRoute.route?.distinctLongName ?? stopsForRoute.route?.agency?.name
    }

    /// Maps the resolved stops to list rows. Empty when `StopsForRoute.stops` was
    /// never filled in, which is what the unreferenced payload produces.
    static func rows(
        for stopsForRoute: StopsForRoute,
        onSelect: @escaping (StopID) -> Void
    ) -> [OBAListRowView.SubtitleViewModel] {
        (stopsForRoute.stops ?? []).map { stop in
            let title = stop.name
            let subtitle = Formatters.adjectiveFormOfCardinalDirection(stop.direction) ?? ""

            return OBAListRowView.SubtitleViewModel(title: title, subtitle: subtitle, accessoryType: .disclosureIndicator) { _ in
                onSelect(stop.id)
            }
        }
    }
}

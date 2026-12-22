//
//  NearbyStopsListViewController.swift
//  OBAKit
//
//  Created by Alan Chu on 4/4/23.
//

import Foundation
import SwiftUI
import MapKit
import OBAKitCore

protocol NearbyStopsListDelegate: AnyObject {
    func didSelect(stopID: Stop.ID)
    func didSelect(agencyAlert: AgencyAlert)

    func previewViewController(for stopID: Stop.ID) -> UIViewController?
}

protocol NearbyStopsListDataSource: AnyObject {
    var highSeverityAlerts: [AgencyAlert] { get }
    var stops: [Stop] { get }
    /// Where the rider is, for the distance VoiceOver reads on each stop row.
    var userLocation: CLLocation? { get }
}

/// Displays a list of stops and high-priority alerts. The list is `NearbyStopsListView`.
class NearbyStopsListViewController: UIViewController {

    var onExpandSearchTapped: (() -> Void)?

    /// Called when the list's scroll view arrives or is replaced; see `scrollView`.
    var onScrollViewChange: (() -> Void)?

    // MARK: - Data management
    public weak var delegate: NearbyStopsListDelegate?
    public weak var dataSource: NearbyStopsListDataSource?

    let model = NearbyStopsListModel()

    private(set) lazy var hostingController = UIHostingController(
        rootView: NearbyStopsListView(model: model, actions: makeActions())
    )

    // MARK: - Scroll view

    /// The list's scroll view, for the floating panel to track.
    ///
    /// SwiftUI offers no handle on a `List`'s collection view, so it is found by
    /// walking the hierarchy, as the stop sheet does. SwiftUI builds it during the
    /// list's first layout, so this is nil until then, and `onScrollViewChange`
    /// reports it once it's there.
    private(set) var scrollView: UIScrollView?

    // MARK: - UIViewController lifecycle
    override func viewDidLoad() {
        super.viewDidLoad()

        hostingController.view.backgroundColor = .clear
        addChild(hostingController)
        view.addSubview(hostingController.view)
        hostingController.view.pinToSuperview(.edges)
        hostingController.didMove(toParent: self)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()

        // Laid out first, so a list SwiftUI builds in this pass is already there.
        hostingController.view.layoutIfNeeded()
        let listScrollView = hostingController.view.nearestDescendantScrollView()
        guard listScrollView !== scrollView else { return }
        scrollView = listScrollView
        onScrollViewChange?()
    }

    private func makeActions() -> NearbyStopsListView.Actions {
        NearbyStopsListView.Actions(
            selectStop: { [weak self] stopID in
                self?.delegate?.didSelect(stopID: stopID)
            },
            selectAlert: { [weak self] alert in
                self?.delegate?.didSelect(agencyAlert: alert)
            },
            expandSearch: { [weak self] in
                self?.onExpandSearchTapped?()
            },
            previewStop: { [weak self] stopID in
                self?.delegate?.previewViewController(for: stopID)
            }
        )
    }

    @MainActor
    public func updateList() {
        guard let dataSource else {
            #if DEBUG
            preconditionFailure("dataSource must be set.")
            #else
            return
            #endif
        }

        model.content = NearbyStopsListContent(
            alerts: dataSource.highSeverityAlerts,
            stops: dataSource.stops,
            userLocation: dataSource.userLocation
        )
    }

    // MARK: - Accessibility

    /// The map pin's label (name, direction, routes, stop ID), then how far away the stop is.
    static func accessibilityLabel(for stop: Stop, from userLocation: CLLocation?) -> String {
        let label = Formatters.formattedAccessibilityLabel(stop: stop)
        guard let userLocation else { return label }

        let distance = Formatters.spokenDistanceFormatter.string(fromDistance: stop.location.distance(from: userLocation))
        let fmt = OBALoc("nearby_stops.accessibility_distance_fmt", value: "%@ away", comment: "How far a nearby stop is from the rider, read by VoiceOver after the stop's name. e.g. '500 feet away'")
        return [label, String(format: fmt, distance)].joined(separator: "; ")
    }
}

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
    func commitPreviewViewController(_ viewController: UIViewController)
}

protocol NearbyStopsListDataSource: AnyObject {
    var highSeverityAlerts: [AgencyAlert] { get }
    var stops: [Stop] { get }
    /// Where the rider is, for the distance VoiceOver reads on each stop row.
    var userLocation: CLLocation? { get }
}

/// Displays a list of stops and high-priority alerts.
class NearbyStopsListViewController: UIViewController, UICollectionViewDelegate, Scrollable {

    var onExpandSearchTapped: (() -> Void)?

    // MARK: - Type definitions
    // nonisolated: diffable data source identifier types (see OBAListViewSection).
    nonisolated private enum Section: Hashable {
        case alert
        case nearbyStops

        public var localizedTitle: String {
            switch self {
            case .alert:
                return Strings.serviceAlerts
            case .nearbyStops:
                return Strings.nearbyStops
            }
        }
    }

    nonisolated private struct Item: Hashable, @unchecked Sendable {
        // swiftlint:disable:next nesting
        enum ItemType: Hashable {
            case header
            case stop(stopID: Stop.ID)
            case alert(AgencyAlert)
        }

        let title: String
        let subtitle: String?
        let image: UIImage?
        let type: ItemType
        /// What VoiceOver reads instead of the title and subtitle, when they'd say less.
        /// Not part of the row's identity (see `==`): it carries the distance, and
        /// a row that changed identity on every location fix would be deleted and
        /// re-inserted, taking VoiceOver focus with it.
        ///
        /// For the same reason, the data source keeps the copy of a surviving stop row
        /// it already holds, so this can be stale. Stop rows read their label from
        /// `stopAccessibilityByID` and fall back to this only when the stop has no
        /// entry there.
        let accessibilityLabel: String?
        let accessibilityValue: String?

        static func == (lhs: Item, rhs: Item) -> Bool {
            lhs.title == rhs.title && lhs.subtitle == rhs.subtitle && lhs.image == rhs.image && lhs.type == rhs.type
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(title)
            hasher.combine(subtitle)
            hasher.combine(image)
            hasher.combine(type)
        }

        init(headerForSection section: Section) {
            self.title = section.localizedTitle
            self.subtitle = nil
            self.image = nil
            self.type = .header
            self.accessibilityLabel = nil
            self.accessibilityValue = nil
        }

        init(_ stop: Stop, accessibilityLabel: String, accessibilityValue: String? = nil) {
            self.title = stop.nameWithLocalizedDirectionAbbreviation
            self.subtitle = stop.subtitle
            self.image = Icons.transportIcon(from: stop.prioritizedRouteTypeForDisplay)
            self.type = .stop(stopID: stop.id)
            self.accessibilityLabel = accessibilityLabel
            self.accessibilityValue = accessibilityValue
        }

        init(_ alert: AgencyAlert) {
            self.title = alert.title(forLocale: .current) ?? ""
            self.subtitle = nil
            self.image = Icons.unreadAlert
            self.type = .alert(alert)
            self.accessibilityLabel = nil
            self.accessibilityValue = nil
        }
    }

    private typealias SectionType = Section
    private typealias ItemType = Item

    // MARK: - Scrollable methods
    var scrollView: UIScrollView {
        collectionView
    }

    // MARK: - Data management
    public weak var delegate: NearbyStopsListDelegate?
    public weak var dataSource: NearbyStopsListDataSource?

    // MARK: - UICollectionView properties
    private var collectionView: UICollectionView!
    private var diffableDataSource: UICollectionViewDiffableDataSource<Section, ItemType>!
    private var headerCellRegistration: UICollectionView.CellRegistration<UICollectionViewListCell, ItemType>!
    private var cellRegistration: UICollectionView.CellRegistration<UICollectionViewListCell, ItemType>!
    private var stopAccessibilityByID: [Stop.ID: (label: String, value: String?)] = [:]
    private var emptyStateHostingController: UIViewController?

    // MARK: - UIViewController lifecycle
    override func viewDidLoad() {
        super.viewDidLoad()

        self.headerCellRegistration = UICollectionView.CellRegistration<UICollectionViewListCell, ItemType> { cell, _, item in
            var config = cell.defaultContentConfiguration()
            config.text = item.title
            config.textProperties.font = .preferredFont(forTextStyle: .headline)
            cell.contentConfiguration = config
            cell.accessibilityTraits.insert(.header)
        }

        self.cellRegistration = UICollectionView.CellRegistration<UICollectionViewListCell, ItemType> { [weak self] cell, _, item in
            var config = cell.defaultContentConfiguration()
            config.text = item.title
            config.secondaryText = item.subtitle
            config.image = item.image
            config.imageProperties.tintColor = .label
            config.imageProperties.maximumSize = CGSize(width: 24, height: 24)

            cell.contentConfiguration = config
            // The title abbreviates the direction, "(W)", which VoiceOver reads as a letter.
            if case let .stop(stopID) = item.type, let accessibility = self?.stopAccessibilityByID[stopID] {
                cell.accessibilityLabel = accessibility.label
                cell.accessibilityValue = accessibility.value
            } else {
                cell.accessibilityLabel = item.accessibilityLabel
                cell.accessibilityValue = item.accessibilityValue
            }
            // Activating a row opens the stop or the alert.
            cell.accessibilityTraits.insert(.button)
            if case .stop = item.type {
                cell.accessibilityHint = StopAnnotationView.accessibilityHint
            } else {
                cell.accessibilityHint = nil
            }
        }

        self.collectionView = .init(frame: .zero, collectionViewLayout: createLayout())
        self.collectionView.backgroundColor = .clear
        self.diffableDataSource = .init(collectionView: collectionView, cellProvider: cellFor(_:indexPath:itemIdentifier:))
        self.collectionView.dataSource = diffableDataSource
        self.collectionView.delegate = self

        self.view.addSubview(collectionView)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.pinToSuperview(.edges)
    }

    private func createLayout() -> UICollectionViewLayout {
        return UICollectionViewCompositionalLayout { _, layoutEnvironment in
            var config = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
            config.backgroundColor = .clear
            config.headerMode = .firstItemInSection

            return NSCollectionLayoutSection.readableContentGuideList(using: config, layoutEnvironment: layoutEnvironment)
        }
    }

    private func cellFor(_ collectionView: UICollectionView, indexPath: IndexPath, itemIdentifier: ItemType) -> UICollectionViewCell? {
        switch itemIdentifier.type {
        case .header:
            return collectionView.dequeueConfiguredReusableCell(using: headerCellRegistration, for: indexPath, item: itemIdentifier)
        case .alert, .stop:
            return collectionView.dequeueConfiguredReusableCell(using: cellRegistration, for: indexPath, item: itemIdentifier)
        }
    }

    private func toggleEmptyDataView(isShowing: Bool) {
        if isShowing {
            guard emptyStateHostingController == nil else { return }
            let emptyStateView = VStack(spacing: 20) {
                VStack(spacing: 8) {
                    Text(OBALoc("nearby_controller.empty_set.title", value: "No Nearby Stops", comment: "Title for the empty set indicator on the Nearby controller"))
                        .font(.headline)
                        .foregroundColor(.primary)

                    Text(OBALoc("nearby_controller.empty_set.body", value: "Zoom out or pan around to find some stops.", comment: "Body for the empty set indicator on the Nearby controller."))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 40)

                TaskButton(OBALoc("nearby_controller.empty_set.button", value: "Search Wider Area", comment: "Button to search wider area"), actionOptions: []) { [weak self] in
                    self?.onExpandSearchTapped?()
                }
                .buttonStyle(.borderedProminent)
                // A fill under white text: `brandTint` lightens in dark mode,
                // leaving white at 2.7:1; `brandAccent` keeps AA in both.
                .tint(Color(uiColor: ThemeColors.shared.brandAccent))
                .clipShape(Capsule())
            }

            let hostingController = UIHostingController(rootView: emptyStateView)
            hostingController.view.backgroundColor = .clear

            self.addChild(hostingController)
            collectionView.backgroundView = hostingController.view
            hostingController.didMove(toParent: self)

            self.emptyStateHostingController = hostingController
        } else {
            if let hostingController = emptyStateHostingController {
                hostingController.willMove(toParent: nil)
                hostingController.view.removeFromSuperview()
                hostingController.removeFromParent()
                self.emptyStateHostingController = nil
            }
            collectionView.backgroundView = nil
        }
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

        var snapshot = NSDiffableDataSourceSnapshot<SectionType, ItemType>()
        var nextStopAccessibilityByID: [Stop.ID: (label: String, value: String?)] = [:]

        // Add alerts, if any.
        let alerts = dataSource.highSeverityAlerts
        if !alerts.isEmpty {
            let alertHeader = Item(headerForSection: .alert)
            let items = alerts.map(Item.init)
            snapshot.appendSections([.alert])
            snapshot.appendItems([alertHeader] + items, toSection: .alert)
        }

        // Add nearby stops.
        let stops = dataSource.stops
        if !stops.isEmpty {
            let nearbyStopsHeader = Item(headerForSection: .nearbyStops)
            let userLocation = dataSource.userLocation
            var nearbyStops: [ItemType] = []
            nearbyStops.reserveCapacity(stops.count)
            for stop in stops {
                let label = Self.accessibilityLabel(for: stop, from: userLocation)
                let value = self.dataSourceHasAlert(for: stop) ? Strings.serviceAlert : nil
                nextStopAccessibilityByID[stop.id] = (label, value)
                nearbyStops.append(Item(stop, accessibilityLabel: label, accessibilityValue: value))
            }

            snapshot.appendSections([.nearbyStops])
            snapshot.appendItems([nearbyStopsHeader] + nearbyStops, toSection: .nearbyStops)
        }

        self.stopAccessibilityByID = nextStopAccessibilityByID

        let currentSnapshot = self.diffableDataSource.snapshot()
        let existingNearbyItems: Set<ItemType> = currentSnapshot.sectionIdentifiers.contains(.nearbyStops)
            ? Set(currentSnapshot.itemIdentifiers(inSection: .nearbyStops))
            : []

        if snapshot.sectionIdentifiers.contains(.nearbyStops), !existingNearbyItems.isEmpty {
            // Rows whose identity didn't change aren't redrawn, so their VoiceOver
            // distance or alert value would stay at whatever it was when they first appeared.
            let survivingStops = snapshot.itemIdentifiers(inSection: .nearbyStops).filter {
                if case .stop = $0.type {
                    return existingNearbyItems.contains($0)
                }
                return false
            }
            if !survivingStops.isEmpty {
                snapshot.reconfigureItems(survivingStops)
            }
        }

        let hasStructuralChange =
            currentSnapshot.sectionIdentifiers != snapshot.sectionIdentifiers ||
            currentSnapshot.itemIdentifiers != snapshot.itemIdentifiers
        let animatingDifferences = !currentSnapshot.itemIdentifiers.isEmpty && hasStructuralChange

        self.diffableDataSource.apply(snapshot, animatingDifferences: animatingDifferences)

        toggleEmptyDataView(isShowing: snapshot.sectionIdentifiers.isEmpty)
    }

    // MARK: - Accessibility

    private func dataSourceHasAlert(for stop: Stop) -> Bool {
        guard let alerts = dataSource?.highSeverityAlerts else { return false }
        return alerts.contains { $0.applies(to: stop) }
    }

    /// The map pin's label (name, direction, routes, stop ID), then how far away the stop is.
    static func accessibilityLabel(for stop: Stop, from userLocation: CLLocation?) -> String {
        let label = Formatters.formattedAccessibilityLabel(stop: stop)
        guard let userLocation else { return label }

        let distance = Formatters.spokenDistanceFormatter.string(fromDistance: stop.location.distance(from: userLocation))
        let fmt = OBALoc("nearby_stops.accessibility_distance_fmt", value: "%@ away", comment: "How far a nearby stop is from the rider, read by VoiceOver after the stop's name. e.g. '500 feet away'")
        return [label, String(format: fmt, distance)].joined(separator: "; ")
    }

    // MARK: - UICollectionViewDelegate methods
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let delegate, let item = diffableDataSource.itemIdentifier(for: indexPath) else {
            return
        }

        switch item.type {
        case .stop(let id):
            delegate.didSelect(stopID: id)
        case .alert(let alert):
            delegate.didSelect(agencyAlert: alert)
        case .header:
            // Do nothing.
            return
        }
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint) -> UIContextMenuConfiguration? {
        guard let delegate else {
            return nil
        }

        // Supports only single selection.
        guard indexPaths.count == 1, let indexPath = indexPaths.first else {
            return nil
        }

        guard let item = diffableDataSource.itemIdentifier(for: indexPath) else {
            return nil
        }

        guard case let .stop(stopID) = item.type else {
            return nil
        }

        guard let viewController = delegate.previewViewController(for: stopID) else {
            return nil
        }

        if let previewable = viewController as? Previewable {
            previewable.enterPreviewMode()
        }

        return UIContextMenuConfiguration(previewProvider: {
            viewController
        }, actionProvider: nil)
    }

    func collectionView(_ collectionView: UICollectionView, willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration, animator: UIContextMenuInteractionCommitAnimating) {
        guard let viewController = animator.previewViewController else {
            return
        }

        animator.addCompletion { [weak self] in
            guard let self else {
                return
            }

            if let previewable = viewController as? Previewable {
                previewable.exitPreviewMode()
            }

            self.delegate?.commitPreviewViewController(viewController)
        }
    }
}

//
//  SearchResultsController.swift
//  OBANext
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import UIKit
import Combine
import OBAKitCore
import MapKit

public class SearchResultsController: UIViewController, AppContext, OBAListViewDataSource {
    var scrollView: UIScrollView { listView }

    private weak var delegate: ModalDelegate?

    let application: Application

    private let viewModel: SearchViewModel

    private let listView = OBAListView()
    private let titleView = StackedTitleView.autolayoutNew()
    private var cancellables = Set<AnyCancellable>()
    private var loadingVehicleID: String?
    private var failedVehicleID: String?
    private var vehicleError: Error?
    private(set) var activeVehicleTask: Task<Void, Never>?

    public init(searchResponse: SearchResponse, application: Application, delegate: ModalDelegate?) {
        self.viewModel = SearchViewModel(searchResponse: searchResponse, application: application)
        self.application = application
        self.delegate = delegate
        super.init(nibName: nil, bundle: nil)

        title = OBALoc("search_results_controller.title", value: "Search Results", comment: "The title of the Search Results controller.")
        titleView.titleLabel.text = title
        titleView.subtitleLabel.text = viewModel.subtitle

        listView.obaDataSource = self
        view.addSubview(listView)
        listView.pinToSuperview(.edges)
    }

    required init?(coder aDecoder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - UIViewController Lifecycle

    override public func viewDidLoad() {
        super.viewDidLoad()

        navigationItem.titleView = titleView
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(close))

        view.backgroundColor = ThemeColors.shared.systemBackground

        bindViewModel()
    }

    private func bindViewModel() {
        viewModel.$vehicleSearchResponse
            .compactMap { $0 }
            .sink { [weak self] response in
                guard let self else { return }
                self.application.mapRegionManager.searchResponse = response
                self.delegate?.dismissModalController(self)
            }
            .store(in: &cancellables)

        // `@Published` fires from `willSet`, so reading `viewModel.failedVehicleID` inside
        // `sink` would see the previous value. Capture the emitted values directly and
        // reload the list so loading, failed, and retry states render inline on the row.
        Publishers.CombineLatest3(
            viewModel.$loadingVehicleID,
            viewModel.$failedVehicleID,
            viewModel.$vehicleError
        )
        .dropFirst()
        .sink { [weak self] loadingVehicleID, failedVehicleID, vehicleError in
            guard let self else { return }
            self.loadingVehicleID = loadingVehicleID
            self.failedVehicleID = failedVehicleID
            self.vehicleError = vehicleError
            self.listView.applyData(animated: false)
        }
        .store(in: &cancellables)
    }

    override public func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        listView.applyData()
    }

    // MARK: - Actions

    isolated deinit {
        activeVehicleTask?.cancel()
        viewModel.cancelVehicleLookup()
    }

    override public func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isBeingDismissed || isMovingFromParent || navigationController?.isBeingDismissed == true {
            cancelActiveVehicleLookup()
        }
    }

    @objc func close() {
        cancelActiveVehicleLookup()
        delegate?.dismissModalController(self)
    }

    private func cancelActiveVehicleLookup() {
        activeVehicleTask?.cancel()
        activeVehicleTask = nil
        viewModel.cancelVehicleLookup()
    }

    // MARK: - Rows

    private func row(for mapItem: MKMapItem, tapHandler: VoidBlock?) -> AnyOBAListViewItem? {
        guard let name = mapItem.name else { return nil }
        return OBAListRowView.DefaultViewModel(title: name, accessoryType: .none) { _ in
            tapHandler?()
        }.typeErased
    }

    private func row(for route: Route, tapHandler: VoidBlock?) -> AnyOBAListViewItem? {
        return OBAListRowView.SubtitleViewModel(title: route.displayName, subtitle: route.agency?.name, accessoryType: .none) { _ in
            tapHandler?()
        }.typeErased
    }

    private func row(for stop: Stop, tapHandler: VoidBlock?) -> AnyOBAListViewItem? {
        return OBAListRowView.DefaultViewModel(title: stop.name, accessoryType: .none) { _ in
            tapHandler?()
        }.typeErased
    }

    private func row(for agencyVehicle: AgencyVehicle) -> AnyOBAListViewItem? {
        guard let vehicleID = agencyVehicle.vehicleID, application.apiService != nil else { return nil }

        let isLoading = loadingVehicleID == vehicleID
        let subtitle: String?
        let image: UIImage?

        if isLoading {
            subtitle = Strings.loading
            image = nil
        } else if failedVehicleID == vehicleID {
            let retryText = OBALoc(
                "search_controller.placemarks.error_retry",
                value: "Tap to retry",
                comment: "Subtitle on search error row prompting the user to retry."
            )
            if let errorMessage = vehicleError?.localizedDescription {
                subtitle = "\(errorMessage) · \(retryText)"
            } else {
                subtitle = retryText
            }
            image = UIImage(systemName: "arrow.clockwise")
        } else {
            subtitle = agencyVehicle.agencyName
            image = nil
        }

        let onSelectAction: OBAListViewAction<OBAListRowView.SubtitleViewModel>? = isLoading ? nil : { [weak self] _ in
            guard let self, self.loadingVehicleID == nil else { return }
            self.activeVehicleTask?.cancel()
            self.activeVehicleTask = Task(priority: .userInitiated) { [weak self] in
                await self?.viewModel.selectVehicle(vehicleID: vehicleID)
            }
        }

        return OBAListRowView.SubtitleViewModel(
            image: image,
            title: vehicleID,
            subtitle: subtitle,
            accessoryType: .none,
            onSelectAction: onSelectAction
        ).typeErased
    }

    private func listViewItem(for item: Any) -> AnyOBAListViewItem? {
        let tapHandler: VoidBlock = { [weak self] in
            guard let self else { return }
            self.cancelActiveVehicleLookup()
            self.application.mapRegionManager.searchResponse = self.viewModel.response(substituting: item)
            self.delegate?.dismissModalController(self)
        }

        switch item {
        case let mapItem as MKMapItem:
            return row(for: mapItem, tapHandler: tapHandler)
        case let route as Route:
            return row(for: route, tapHandler: tapHandler)
        case let stop as Stop:
            return row(for: stop, tapHandler: tapHandler)
        case let vehicle as AgencyVehicle:
            return row(for: vehicle)
        default:
            return nil
        }
    }

    // MARK: - OBAListView
    public func items(for listView: OBAListView) -> [OBAListViewSection] {
        let rows = viewModel.results.compactMap { listViewItem(for: $0) }
        guard !rows.isEmpty else { return [] }
        return [OBAListViewSection(id: "results", contents: rows)]
    }

    public func emptyData(for listView: OBAListView) -> OBAListView.EmptyData? {
        let trimmedQuery = viewModel.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let title: String
        if !viewModel.results.isEmpty {
            // There were results, but none of them can be shown as a row (for example,
            // vehicles when the region has no API service).
            title = OBALoc(
                "search_results_controller.results_unavailable.title",
                value: "Results can't be shown",
                comment: "Title shown when a search found results but none of them can be displayed in the list."
            )
        } else if trimmedQuery.isEmpty {
            title = OBALoc(
                "search_controller.placemarks.no_results",
                value: "No results found",
                comment: "No results message for placemark search"
            )
        } else {
            let format = OBALoc(
                "search_results_controller.empty_set.title_fmt",
                value: "No results found for '%@'",
                comment: "Title shown when a search query returns no results. %@ is the search query."
            )
            title = String(format: format, trimmedQuery)
        }

        return .standard(.init(
            title: title,
            body: nil,
            image: UIImage(systemName: "magnifyingglass")
        ))
    }
}

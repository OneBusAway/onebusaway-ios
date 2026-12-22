//
//  SearchResultsController.swift
//  OBANext
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import UIKit
import OBAKitCore

/// The classic layout's list for a search that matched several things. The list is
/// `SearchResultsList`, the one the map panel's results sheet shows; this controller
/// hands the picked result to the map and closes.
public class SearchResultsController: UIViewController, AppContext {
    private weak var delegate: ModalDelegate?

    let application: Application

    private let viewModel: SearchViewModel

    private(set) var vehicleResponseObservation: Task<Void, Never>?
    private(set) var activeVehicleTask: Task<Void, Never>?

    private(set) lazy var hostingController = UIHostingController(rootView: SearchResultsList(
        viewModel: viewModel,
        application: application,
        onSelect: { [weak self] result in
            self?.select(result)
        },
        onSelectVehicle: { [weak self] vehicleID in
            self?.selectVehicle(vehicleID)
        }
    ))

    public init(searchResponse: SearchResponse, application: Application, delegate: ModalDelegate?) {
        self.viewModel = SearchViewModel(searchResponse: searchResponse, application: application)
        self.application = application
        self.delegate = delegate
        super.init(nibName: nil, bundle: nil)

        title = OBALoc("search_results_controller.title", value: "Search Results", comment: "The title of the Search Results controller.")
    }

    required init?(coder aDecoder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - UIViewController Lifecycle

    override public func viewDidLoad() {
        super.viewDidLoad()

        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(close))

        view.backgroundColor = .systemGroupedBackground

        hostingController.view.backgroundColor = .clear
        addChild(hostingController)
        view.addSubview(hostingController.view)
        hostingController.view.pinToSuperview(.edges)
        hostingController.didMove(toParent: self)

        bindViewModel()
    }

    private func bindViewModel() {
        vehicleResponseObservation = observeTracking(
            track: { [viewModel] in viewModel.vehicleSearchResponse },
            apply: { [weak self] response in
                guard let self, let response else { return }
                self.application.mapRegionManager.searchResponse = response
                self.delegate?.dismissModalController(self)
            }
        )
    }

    // MARK: - Actions

    isolated deinit {
        vehicleResponseObservation?.cancel()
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

    /// Shows just `result` on the map, which opens it, and closes the list.
    func select(_ result: Any) {
        cancelActiveVehicleLookup()
        application.mapRegionManager.searchResponse = viewModel.response(substituting: result)
        delegate?.dismissModalController(self)
    }

    /// Fetches the vehicle's details. The list closes once they arrive; a failure
    /// stays on the list, with a retry.
    func selectVehicle(_ vehicleID: String) {
        guard viewModel.loadingVehicleID == nil else { return }
        activeVehicleTask?.cancel()
        activeVehicleTask = Task(priority: .userInitiated) { [weak self] in
            await self?.viewModel.selectVehicle(vehicleID: vehicleID)
        }
    }
}

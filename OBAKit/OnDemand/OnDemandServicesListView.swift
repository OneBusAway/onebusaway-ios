//
//  OnDemandServicesListView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore
import Observation
import SwiftUI

/// Loads one agency's on-demand services (`services-for-agency`).
@Observable
@MainActor
final class OnDemandServicesListModel {

    enum State: Equatable {
        case loading
        case loaded([OnDemandService])
        case failed(String)
    }

    private(set) var state: State = .loading

    @ObservationIgnored private let agencyID: String
    @ObservationIgnored private let apiService: RESTAPIService?
    @ObservationIgnored private let regionName: String?

    /// Bumped by every `load()`, so an earlier load that finishes late can tell
    /// it has been superseded and leave the newer result in place.
    @ObservationIgnored private var loadGeneration = 0

    init(agencyID: String, apiService: RESTAPIService?, regionName: String?) {
        self.agencyID = agencyID
        self.apiService = apiService
        self.regionName = regionName
    }

    /// Safe to call again (retry, or the view reappearing). A retry from the
    /// failed state shows the spinner so the tap has visible feedback; a
    /// loaded list stays on screen until the new result arrives.
    func load() async {
        loadGeneration += 1
        let generation = loadGeneration
        if case .failed = state {
            state = .loading
        }
        let newState = await fetchState()
        // A cancelled load (the view went away) must not report the
        // cancellation as a failure; the next appearance loads again.
        guard generation == loadGeneration, !Task.isCancelled else { return }
        if state != newState {
            state = newState
        }
    }

    private func fetchState() async -> State {
        // Without a region there is no server to ask and nothing to retry.
        guard let apiService else { return .loaded([]) }
        // The map layer's probe already found no `/api/ondemand` here.
        if apiService.onDemandSupport.isKnownUnsupported(baseURL: apiService.baseURL) {
            return .loaded([])
        }
        do {
            let list = try await apiService.getOnDemandServices(agencyID: agencyID, geometryDetail: .simplified).list
            return .loaded(list.sorted { $0.id < $1.id })
        } catch APIError.requestNotFound {
            // An unknown agency ID is a 404 (wiki §3.3), and a legacy server may
            // answer with the blank 200 that `APIService+GetData` maps to the same
            // case. The agency was listed a moment ago, so "no services" is the
            // honest reading either way; this screen never shows a failure for it.
            return .loaded([])
        } catch {
            return .failed(ErrorClassifier.classify(error, regionName: regionName).localizedDescription)
        }
    }
}

/// The agency's on-demand services, one row each, pushing the service page.
struct OnDemandServicesListView: View {
    let model: OnDemandServicesListModel
    let onSelect: (OnDemandService) -> Void

    init(model: OnDemandServicesListModel, onSelect: @escaping (OnDemandService) -> Void) {
        self.model = model
        self.onSelect = onSelect
    }

    var body: some View {
        Group {
            switch model.state {
            case .loading:
                ProgressView()
            case .failed(let text):
                EmptyStateView(title: text, systemImage: "exclamationmark.triangle") {
                    Button(Strings.retry) {
                        Task { await model.load() }
                    }
                }
            case .loaded(let services) where services.isEmpty:
                EmptyStateView(title: Strings.onDemandNoServices, systemImage: "car")
            case .loaded(let services):
                List(services, id: \.id) { service in
                    Button {
                        onSelect(service)
                    } label: {
                        OnDemandServicesListRow(listing: OnDemandServiceListing(service))
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .task { await model.load() }
    }
}

/// One service: its name and a disclosure chevron.
private struct OnDemandServicesListRow: View {
    let listing: OnDemandServiceListing

    var body: some View {
        HStack {
            Text(listing.title).foregroundStyle(.primary)
            Spacer()
            Image(systemName: "chevron.forward")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
    }
}

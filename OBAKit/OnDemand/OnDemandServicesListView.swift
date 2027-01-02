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

        /// Content-aware equality for `.loaded`: `OnDemandService.isEqual` is
        /// intentionally identity-only (`id` + `regionIdentifier`), so using
        /// synthesized `Equatable` would let `@Observable` suppress updates when
        /// a reload refreshes a service's name, rules, areas, or booking data.
        static func == (lhs: State, rhs: State) -> Bool {
            switch (lhs, rhs) {
            case (.loading, .loading):
                return true
            case let (.failed(lhsMessage), .failed(rhsMessage)):
                return lhsMessage == rhsMessage
            case let (.loaded(lhsServices), .loaded(rhsServices)):
                return lhsServices.count == rhsServices.count &&
                    zip(lhsServices, rhsServices).allSatisfy(serviceContentEqual)
            default:
                return false
            }
        }

        private static func serviceContentEqual(_ lhs: OnDemandService, _ rhs: OnDemandService) -> Bool {
            guard lhs.id == rhs.id,
                  lhs.regionIdentifier == rhs.regionIdentifier,
                  lhs.agencyID == rhs.agencyID,
                  lhs.routeID == rhs.routeID,
                  lhs.name == rhs.name,
                  lhs.serviceKind == rhs.serviceKind,
                  lhs.serviceDescription == rhs.serviceDescription,
                  lhs.url == rhs.url else {
                return false
            }
            return lhs.rules == rhs.rules &&
                lhs.matchReason == rhs.matchReason &&
                lhs.eligibility == rhs.eligibility &&
                lhs.route == rhs.route &&
                agenciesEqual(lhs.agency, rhs.agency) &&
                lhs.locationGroups == rhs.locationGroups &&
                lhs.bookingRules == rhs.bookingRules &&
                lhs.calendars == rhs.calendars &&
                serviceAreasEqual(lhs.areas, rhs.areas)
        }

        private static func agenciesEqual(_ lhs: Agency?, _ rhs: Agency?) -> Bool {
            switch (lhs, rhs) {
            case (nil, nil):
                return true
            case let (left?, right?):
                return left.id == right.id &&
                    left.name == right.name &&
                    left.phone == right.phone &&
                    left.timeZone == right.timeZone &&
                    left.agencyURL == right.agencyURL &&
                    left.disclaimer == right.disclaimer &&
                    left.email == right.email &&
                    left.fareURL == right.fareURL &&
                    left.language == right.language &&
                    left.isPrivateService == right.isPrivateService
            default:
                return false
            }
        }

        private static func serviceAreasEqual(_ lhs: [ServiceArea], _ rhs: [ServiceArea]) -> Bool {
            guard lhs.count == rhs.count else { return false }
            return zip(lhs, rhs).allSatisfy { left, right in
                left.id == right.id &&
                    left.name == right.name &&
                    left.areaDescription == right.areaDescription &&
                    left.bbox == right.bbox &&
                    left.distanceToArea == right.distanceToArea &&
                    left.nearestPointOnBoundary?.latitude == right.nearestPointOnBoundary?.latitude &&
                    left.nearestPointOnBoundary?.longitude == right.nearestPointOnBoundary?.longitude &&
                    polygonsEqual(left.polygons, right.polygons)
            }
        }

        private static func polygonsEqual(
            _ lhs: [[[CLLocationCoordinate2D]]],
            _ rhs: [[[CLLocationCoordinate2D]]]
        ) -> Bool {
            guard lhs.count == rhs.count else { return false }
            return zip(lhs, rhs).allSatisfy { leftPolygon, rightPolygon in
                guard leftPolygon.count == rightPolygon.count else { return false }
                return zip(leftPolygon, rightPolygon).allSatisfy { leftRing, rightRing in
                    guard leftRing.count == rightRing.count else { return false }
                    return zip(leftRing, rightRing).allSatisfy {
                        $0.latitude == $1.latitude && $0.longitude == $1.longitude
                    }
                }
            }
        }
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
        state = newState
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

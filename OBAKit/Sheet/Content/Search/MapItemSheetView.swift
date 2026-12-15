//
//  MapItemSheetView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import MapKit
import OBAKitCore

/// `AppSheetRoute.mapItem` — the place-detail card, at the medium detent so the map
/// stays visible behind it.
///
/// Wraps the shared `MapItemView` with sheet-native actions: Close pops the stacked
/// sheet, Nearby Stops pushes its own route, and the website opens in a local Safari
/// sheet rather than being presented from a view controller.
///
/// The searched place marker is drawn by `MapPanelRootView`, which drops it when this
/// route leaves the sheet stack — the sheet doesn't clear the map itself. See
/// `MapSearchDisplayModel.owner`.
struct MapItemSheetView: View {
    let application: Application
    let mapItem: MKMapItem
    /// The on-demand address check (spec 3.7); nil hides the coverage line.
    let coverageProbe: OnDemandCoverageProbe?

    @SheetCoordinatorEnvironment var coordinator: SheetCoordinator<AppSheetRoute>
    @Environment(\.dismiss) private var dismiss

    @State private var website: WebsiteLink?
    @State private var viewModel: MapItemViewModel?

    var body: some View {
        Group {
            if let viewModel {
                MapItemView(viewModel: viewModel, showsShareButton: false)
                    // Top-*leading*, matching where `MapItemView` puts Share in the
                    // UIKit host. `.topTrailing` would land on top of that view's
                    // own Close button and swallow its taps.
                    .overlay(alignment: .topLeading) {
                        if let shareURL = viewModel.shareURL {
                            ShareLink(item: shareURL)
                                .labelStyle(.iconOnly)
                                .padding()
                        }
                    }
            } else {
                Color.clear
            }
        }
        // Built here rather than in `init`: `MapItemViewModel.init` kicks off a Look
        // Around scene request, and `@State`'s initial value would be re-evaluated on
        // every body pass of the sheet container — one network request per detent
        // drag frame.
        .onAppear {
            guard viewModel == nil else { return }
            // The same gate as the rental sheets and the planner itself: OTP in the
            // region *and* trip planning left on. `supportsOTP` alone offered a
            // button that opened a planner which could only say "unavailable".
            let offersTripPlanning = AppSheetViewFactory.offersTripPlanning(
                in: application.regionsService.currentRegion,
                userDataStore: application.userDataStore
            )
            let planTripHandler: (() -> Void)? = offersTripPlanning ? {
                coordinator.push(.tripPlanner(TripPlannerRequest(destination: mapItem)))
            } : nil

            viewModel = MapItemViewModel(
                mapItem: mapItem,
                application: application,
                actions: MapItemActions(
                    openWebsite: { url in
                        if url.isHTTPOrHTTPS {
                            website = WebsiteLink(url: url)
                        } else if !url.isBlockedExternalURL {
                            application.open(url, options: [:], completionHandler: nil)
                        }
                    },
                    showNearbyStops: { coordinator.push(.nearbyStops(coordinate: $0)) },
                    dismiss: { dismiss() },
                    openOnDemandDetail: { match, check in
                        coordinator.push(.onDemandService(match.service, locationCheck: check))
                    }
                ),
                removePinHandler: nil,
                // When the region offers trip planning, push the planner with this map
                // item as the destination. Otherwise, `nil` hides the button entirely.
                planTripHandler: planTripHandler,
                coverageProbe: coverageProbe
            )
        }
        .sheet(item: $website) { link in
            SafariSheetView(url: link.url)
        }
    }
}

/// `.sheet(item:)` needs an `Identifiable` payload. A local wrapper rather than a
/// retroactive `Identifiable` conformance on `URL` — protocol conformances aren't
/// access-controlled, so conforming a Foundation type here would make it OBAKit's
/// answer for every consumer of the framework and collide with any other module
/// (or a future Foundation version) that declares the same thing.
private struct WebsiteLink: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

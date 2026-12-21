//
//  RoutesOnMapView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore
import SwiftUI

/// The routes serving the stops on screen, pushed from the Map sheet. Picking
/// one filters the map down to that route.
///
/// Route search already did this, but only for riders who knew a route's name
/// to type — a campus shuttle network rarely has names a rider would guess.
///
/// See: https://github.com/OneBusAway/onebusaway-ios/issues/1414
struct RoutesOnMapView: View {

    @ObservedObject var model: MapSheetModel

    var body: some View {
        content
            .navigationTitle(Strings.routesOnMapTitle)
            .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private var content: some View {
        switch model.routeFilterContent {
        case .zoomedOut:
            EmptyStateView(title: Strings.routesOnMapZoomedOut, systemImage: "plus.magnifyingglass")
        case .noRoutes:
            EmptyStateView(title: Strings.routesOnMapEmpty, systemImage: AppSymbol.bus)
        case .routes(let routes):
            List(routes, id: \.id) { route in
                RouteListRow(route: route, subtitle: Self.subtitle(for: route)) {
                    model.selectRoute(route)
                }
            }
            .scrollContentBackground(.hidden) // show the sheet's background, not the List's
        }
    }

    /// Long name and agency together: a shuttle's long name alone ("Campus Loop")
    /// doesn't say whose shuttle it is when two operators share the curb.
    static func subtitle(for route: Route) -> String? {
        RouteListRow.subtitle(for: route, joining: [route.longName, route.agency?.name])
    }
}

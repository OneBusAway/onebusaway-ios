//
//  SavedRouteRows.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore
import SwiftUI

/// The rows of the Bookmarks list's Routes section. Tapping one shows the route
/// on the map; deleting works as it does on the bookmarks above.
struct SavedRouteRows: View {
    let model: SavedRoutesModel

    /// Header of the section these rows go in.
    static var sectionTitle: String {
        OBALoc("bookmarks_controller.routes_section.title", value: "Routes", comment: "Header of the Bookmarks list section holding the transit routes the rider saved, shown below the bookmarked stops and trips.")
    }

    var body: some View {
        ForEach(model.routes) { savedRoute in
            RouteListRow(route: savedRoute.route, subtitle: Self.subtitle(for: savedRoute.route)) {
                model.open(savedRoute)
            }
            // No full swipe, as on a bookmark: a stray swipe while scrolling
            // shouldn't be enough to lose one.
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button(Strings.delete, role: .destructive) {
                    model.delete(savedRoute)
                }
            }
            .contextMenu {
                Menu {
                    Button(role: .destructive) {
                        model.delete(savedRoute)
                    } label: {
                        Label(Strings.confirmDelete, systemImage: "trash.fill")
                    }
                } label: {
                    Label(SavedRouteButton.title(isSaved: true), systemImage: "trash.fill")
                }
            }
        }
    }

    /// Where the route goes, then who runs it.
    static func subtitle(for route: Route) -> String? {
        RouteListRow.subtitle(for: route, joining: [route.distinctLongName ?? route.routeDescription, route.agency?.name])
    }
}

//
//  Strings+AgencyRoutes.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OBAKitCore

/// Localized strings for an agency's route list, opened from the Agencies screen.
public extension Strings {

    static let agenciesRoutes = OBALoc(
        "agencies_controller.routes",
        value: "Routes",
        comment: "Action on the agency action sheet that opens the list of every route the agency runs."
    )

    static let agencyRoutesSearchPrompt = OBALoc(
        "agency_routes.search_prompt",
        value: "Search routes",
        comment: "Placeholder in the search field above an agency's route list."
    )

    static let agencyRoutesEmpty = OBALoc(
        "agency_routes.empty",
        value: "This agency has no routes",
        comment: "Shown on an agency's route list when the server lists no routes for it."
    )

    static let agencyRoutesUnableToLoad = OBALoc(
        "agency_routes.unable_to_load",
        value: "Couldn't load routes",
        comment: "Headline shown when an agency's route list fails to load. A Retry button sits below it."
    )
}

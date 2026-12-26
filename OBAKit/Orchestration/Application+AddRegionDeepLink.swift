//
//  Application+AddRegionDeepLink.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import MapKit
import OBAKitCore

/// `onebusaway://add-region?…`: add a custom region from a link and switch to it.
extension Application {

    /// Adds the region `regionData` describes and makes it the current region.
    ///
    /// Throws if the region can't be added; the caller tells the rider the link was invalid.
    func addCustomRegion(from regionData: AddRegionURLData) async throws {
        // Query the new region's OBA server directly rather than `self.apiService`
        // (which is bound to the active region and is nil before onboarding completes).
        let agencies = try await regionsService.fetchAgenciesWithCoverage(baseURL: regionData.obaURL)
        guard let regionCoordinate = agencies.first?.region else {
            throw UnstructuredError("The transit server at \(regionData.obaURL.absoluteString) returned no agency coverage.")
        }

        // Adjustments for coordinate span
        var adjustedRegionCoordinate = regionCoordinate
        adjustedRegionCoordinate.span.latitudeDelta = 2
        adjustedRegionCoordinate.span.longitudeDelta = 2

        // Create region provider
        let regionProvider = RegionPickerCoordinator(regionsService: regionsService, userDataStore: userDataStore)

        func makeRegion(identifier: Int) -> Region {
            Region(
                name: regionData.name,
                OBABaseURL: regionData.obaURL,
                coordinateRegion: adjustedRegionCoordinate,
                contactEmail: "example@example.com",
                regionIdentifier: identifier,
                openTripPlannerURL: regionData.otpURL,
                openTripPlannerGraphQLURL: regionData.otpGraphQLURL,
                supportsOTPGraphQLBikeshare: regionData.supportsOTPGraphQLBikeshare,
                sidecarBaseURL: regionData.sidecarURL,
                umamiAnalytics: regionData.umamiAnalytics)
        }

        if let identifier = regionData.regionID {
            // Sidecar requests must use the identifier supplied by the region.
            try await regionProvider.add(customRegion: makeRegion(identifier: identifier))
        } else {
            try await regionProvider.addNewCustomRegion(makeRegion(identifier:))
        }
    }
}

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
import UIKit

/// `onebusaway://add-region?…`: confirm, add a custom region from a link, and switch to it.
extension Application {

    /// Stashes a decoded `add-region` deep link for rider confirmation (or queues an
    /// invalid-link error when `regionData` is `nil`) and drains if the UI is ready.
    @MainActor
    func handleAddRegionDeepLink(_ regionData: AddRegionURLData?) {
        guard let regionData else {
            pendingAddRegionConfirmation = nil
            presentAddRegionAlertOnActive = true
            drainPendingUIPresentations()
            return
        }

        // Require explicit confirmation before probing an external server
        // or switching the active transit region.
        presentAddRegionAlertOnActive = false
        pendingAddRegionConfirmation = regionData
        drainPendingUIPresentations()
    }

    /// Presents any pending add-region confirmation or error alert on `topViewController`.
    /// Returns `true` when an alert was presented.
    @MainActor
    @discardableResult
    func drainPendingAddRegionPresentation() -> Bool {
        guard let topViewController, !topViewController.isBeingDismissed else { return false }

        if let regionData = pendingAddRegionConfirmation {
            pendingAddRegionConfirmation = nil
            presentAddRegionConfirmation(for: regionData, from: topViewController)
            return true
        }

        if presentAddRegionAlertOnActive {
            let alertController = UIAlertController(
                title: Strings.error,
                message: OBALoc(
                    "region_url.error_messsage",
                    value: "The provided region URL is invalid or does not point to a functional OBA server.",
                    comment: "Error message of Custom Region URL if it's invalid or does not point to a functional OBA server"
                ),
                preferredStyle: .alert
            )
            alertController.addAction(UIAlertAction(title: Strings.ok, style: .default))
            topViewController.present(alertController, animated: true)
            presentAddRegionAlertOnActive = false
            return true
        }

        return false
    }

    /// Displays the server host (and explicit port, if any) in the confirmation alert,
    /// falling back to the full URL string when no host is present.
    static func serverDisplayName(for url: URL) -> String {
        if let host = url.host, !host.isEmpty {
            if let port = url.port {
                return "\(host):\(port)"
            }
            return host
        }
        return url.absoluteString
    }

    @MainActor
    func presentAddRegionConfirmation(for regionData: AddRegionURLData, from presentingViewController: UIViewController) {
        let alertController = makeAddRegionConfirmationAlert(for: regionData)
        presentingViewController.present(alertController, animated: true)
    }

    @MainActor
    func makeAddRegionConfirmationAlert(for regionData: AddRegionURLData) -> UIAlertController {
        let title = OBALoc(
            "region_url.confirm_title",
            value: "Add Custom Region?",
            comment: "Title of the confirmation alert shown before adding a custom transit region from a link."
        )
        let messageFormat = OBALoc(
            "region_url.confirm_message_fmt",
            value: "Connect to \"%1$@\" (%2$@) and switch your active transit region?",
            comment: "Message of the confirmation alert shown before adding a custom transit region from a link. %1$@ is the region name and %2$@ is the server host."
        )
        let serverDisplay = Self.serverDisplayName(for: regionData.obaURL)
        let message = String(format: messageFormat, regionData.name, serverDisplay)

        let alertController = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alertController.addAction(UIAlertAction(title: Strings.cancel, style: .cancel))
        alertController.addAction(UIAlertAction(
            title: OBALoc(
                "region_url.confirm_action",
                value: "Add Region",
                comment: "Confirm button title in the alert shown before adding a custom transit region from a link."
            ),
            style: .default
        ) { [weak self] _ in
            self?.confirmAddCustomRegion(from: regionData)
        })
        return alertController
    }

    /// Runs after the rider confirms the alert: switches to the map, probes the
    /// custom server, and reports an error alert if probing fails.
    @MainActor
    func confirmAddCustomRegion(from regionData: AddRegionURLData) {
        viewRouter.rootNavigateTo(page: .map)
        addRegionTask?.cancel()
        addRegionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.addCustomRegion(from: regionData)
            } catch {
                guard !Task.isCancelled else { return }
                self.presentAddRegionAlertOnActive = true
                self.drainPendingUIPresentations()
            }
        }
    }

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

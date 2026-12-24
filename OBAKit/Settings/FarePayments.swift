//
//  FarePayments.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import UIKit
import StoreKit
import OBAKitCore

// MARK: - Protocol

@objc(OBAFarePaymentsDelegate)
public protocol FarePaymentsDelegate {
    func farePayments(_ farePayments: FarePayments, present viewController: UIViewController, animated: Bool, completion: VoidBlock?)
    func farePayments(_ farePayments: FarePayments, present error: Error)
}

/// Abstracts URL capability checks and launching for unit testing without `UIApplication`.
@MainActor
protocol FarePaymentsURLHandling: AnyObject {
    func canOpenURL(_ url: URL) -> Bool
    func open(_ url: URL, options: [UIApplication.OpenExternalURLOptionsKey: Any], completionHandler completion: ((Bool) -> Void)?)
}

extension Application: FarePaymentsURLHandling {}

/// Action resolved for a region's fare payment workflow.
enum FarePaymentAction: Equatable {
    case none
    case presentWarning(regionID: Int, title: String?, message: String?)
    case openApp(URL)
    case presentAppStore(appIdentifier: String)
}

// MARK: - Fare Payments

/// Manages interoperability with fare payments applications compatible with the current region
@objc(OBAFarePayments)
public class FarePayments: NSObject, SKStoreProductViewControllerDelegate {

    private let userDefaults: UserDefaults
    private let urlHandler: FarePaymentsURLHandling
    private let analytics: Analytics?
    private let currentRegion: () -> Region?
    private weak var delegate: FarePaymentsDelegate?

    /// Default initializer for this class
    /// - Parameter application: The OBA application object
    /// - Parameter delegate: The object's delegate.
    convenience init(application: Application, delegate: FarePaymentsDelegate) {
        self.init(
            userDefaults: application.userDefaults,
            urlHandler: application,
            analytics: application.analytics,
            currentRegion: { application.currentRegion },
            delegate: delegate
        )
    }

    init(
        userDefaults: UserDefaults,
        urlHandler: FarePaymentsURLHandling,
        analytics: Analytics? = nil,
        currentRegion: @escaping () -> Region?,
        delegate: FarePaymentsDelegate?
    ) {
        self.userDefaults = userDefaults
        self.urlHandler = urlHandler
        self.analytics = analytics
        self.currentRegion = currentRegion
        self.delegate = delegate

        super.init()
    }

    // MARK: - Public

    /// Call this method to either launch the fare payment app, show a confirmation alert, or open the App Store.
    public func beginFarePaymentsWorkflow() {
        guard let region = currentRegion() else { return }

        switch resolveInitialAction(for: region) {
        case .none:
            return
        case .presentWarning(_, let title, let message):
            displayPaymentAppWarningForRegion(region, title: title, message: message)
        case .openApp, .presentAppStore:
            launchAppOrShowAppStoreForRegion(region)
        }
    }

    // MARK: - Decision Helpers

    func resolveInitialAction(for region: Region) -> FarePaymentAction {
        userDefaults.register(defaults: [
            showWarningDefaultsKey(region): true
        ])

        if region.paymentAppDoesNotCoverFullRegion, userDefaults.bool(forKey: showWarningDefaultsKey(region)) {
            return .presentWarning(
                regionID: region.regionIdentifier,
                title: region.paymentWarningTitle,
                message: region.paymentWarningBody
            )
        }

        return resolveLaunchAction(for: region)
    }

    func resolveLaunchAction(for region: Region) -> FarePaymentAction {
        guard let deepLinkURL = region.paymentAppDeepLinkURL else { return .none }
        if urlHandler.canOpenURL(deepLinkURL) {
            return .openApp(deepLinkURL)
        }
        if let identifier = region.paymentiOSAppStoreIdentifier {
            return .presentAppStore(appIdentifier: identifier)
        }
        return .none
    }

    func confirmWarning(for region: Region, suppressFutureWarnings: Bool) {
        if suppressFutureWarnings {
            userDefaults.set(false, forKey: showWarningDefaultsKey(region))
        }
        launchAppOrShowAppStoreForRegion(region)
    }

    // MARK: - Private Helpers

    /// Calculates the `UserDefaults` key for whether a warning should be displayed for the specified region.
    /// - Parameter region: The region used to calculate the key.
    func showWarningDefaultsKey(_ region: Region) -> String {
        return "ShowPaymentWarning_Region_\(region.regionIdentifier)"
    }

    /// Shows an alert controller warning the user that the fare payment app for this region does not work across the entire region.
    ///
    /// Depends on the delegate existing to display the `UIAlertController` that is generated.
    /// - Parameter region: The region for which an alert will be displayed.
    private func displayPaymentAppWarningForRegion(_ region: Region, title: String?, message: String?) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)

        // "Cancel" Button
        alert.addAction(UIAlertAction.cancelAction)

        // "Continue and Don't Show Again" Button
        alert.addAction(title: OBALoc("fare_payments.dont_show_again", value: "Continue and Don't Show Again", comment: "A button that says continue and don't show again.")) { [weak self] _ in
            self?.confirmWarning(for: region, suppressFutureWarnings: true)
        }

        // "Continue" Button
        alert.addAction(title: Strings.continue) { [weak self] _ in
            self?.confirmWarning(for: region, suppressFutureWarnings: false)
        }

        delegate?.farePayments(self, present: alert, animated: true, completion: nil)
    }

    /// Launches the fare payment app for the specified region, if it is available. Otherwise, shows the App Store listing.
    /// - Parameter region: The region for which the app or App Store will be displayed.
    private func launchAppOrShowAppStoreForRegion(_ region: Region) {
        switch resolveLaunchAction(for: region) {
        case .openApp(let deepLinkURL):
            analytics?.reportEvent(pageURL: "app://localhost/fare-payments", label: AnalyticsLabels.farePayment, value: "open_app")
            urlHandler.open(deepLinkURL, options: [:], completionHandler: nil)
        case .presentAppStore(let identifier):
            analytics?.reportEvent(pageURL: "app://localhost/fare-payments", label: AnalyticsLabels.farePayment, value: "download_app")
            displayAppStorePage(appIdentifier: identifier)
        case .none, .presentWarning:
            break
        }
    }

    /// Shows the App Store listing for the specified app.
    /// - Parameter appIdentifier: The unique App Store identifier of the app to display.
    private func displayAppStorePage(appIdentifier: String) {
        let storeController = SKStoreProductViewController()
        storeController.delegate = self
        storeController.loadProduct(withParameters: [SKStoreProductParameterITunesItemIdentifier: appIdentifier], completionBlock: nil)
        delegate?.farePayments(self, present: storeController, animated: true, completion: nil)
    }
}

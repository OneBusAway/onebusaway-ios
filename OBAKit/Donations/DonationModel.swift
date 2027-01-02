//
//  DonationModel.swift
//  OBAKit
//
//  Created by Aaron Brethorst on 11/11/23.
//

import Observation
import SwiftUI
import OBAKitCore

/// `DonationModel` is an `@Observable` model for use in SwiftUI that manages the donation process.
///
/// It manages the donation data, communicates with the server, and provides updates to the UI.
/// The `DonationModel` class is responsible for handling the donation process, including
/// creating payment intents, presenting the payment sheet, and reporting analytics events.
///
/// Usage:
///     - Create an instance of `DonationModel` with the required dependencies.
///     - Call the `donate()` method to open the donation page and record analytics.
///     - Observe `donationComplete` for updates on the donation process.
///
@Observable
final class DonationModel {
    @ObservationIgnored let obacoService: ObacoAPIService
    @ObservationIgnored let donationsManager: DonationsManager
    @ObservationIgnored let analytics: Analytics?
    @ObservationIgnored let donationPushNotificationID: String?
    var donationComplete = false

    init(
        obacoService: ObacoAPIService,
        donationsManager: DonationsManager,
        analytics: Analytics?,
        donationPushNotificationID: String?
    ) {
        self.obacoService = obacoService
        self.donationsManager = donationsManager
        self.analytics = analytics
        self.donationPushNotificationID = donationPushNotificationID
    }

    // MARK: - Donation Sheet

    @MainActor
    func donate() {
        donationsManager.dismissDonationsRequests()
        analytics?.reportEvent(pageURL: "app://localhost/donations", label: AnalyticsLabels.donateButtonTapped, value: nil)
        UIApplication.shared.open(URL(string: "https://opentransitsoftwarefoundation.org/donate/")!)
    }
}

//
//  ServiceAlertViewModel.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Observation
import OBAKitCore

/// Shared ViewModel for `ServiceAlertViewController` and `ServiceAlertDetailView`.
///
/// Owns the sanitized native `ServiceAlertDetailContent` for a single
/// `ServiceAlert` and the idempotent mark-as-read side effect.
@MainActor
@Observable
final class ServiceAlertViewModel {

    // MARK: - State

    /// Sanitized native content rendered by `ServiceAlertDetailView`.
    let content: ServiceAlertDetailContent

    /// Tracks whether the alert has already been marked as read.
    private(set) var hasMarkedRead = false

    // MARK: - Private

    private let serviceAlert: ServiceAlert
    private let application: Application

    // MARK: - Init

    init(serviceAlert: ServiceAlert, application: Application) {
        self.serviceAlert = serviceAlert
        self.application = application
        self.content = ServiceAlertDetailContent(
            serviceAlert: serviceAlert,
            formatters: application.formatters
        )
    }

    // MARK: - Intent

    /// Marks the alert as read once per ViewModel instance. Idempotent.
    func viewDidAppear() {
        guard !hasMarkedRead else { return }
        application.userDataStore.markRead(serviceAlert: serviceAlert)
        hasMarkedRead = true
    }
}

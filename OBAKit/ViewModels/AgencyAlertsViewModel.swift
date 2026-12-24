//
//  AgencyAlertsViewModel.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Combine
import OBAKitCore

/// ViewModel for `MoreAlertsView`, the Alerts screen in both layouts.
///
/// Owns the deduplicated `[AgencyAlert]` list, loading state, and the
/// collapsed-section set. Adopts `AgencyAlertsDelegate` directly so the view
/// doesn't need to bridge store updates.
@MainActor
final class AgencyAlertsViewModel: NSObject, ObservableObject, AgencyAlertsDelegate {

    // MARK: - Published State

    /// Deduplicated alerts (by `id`), in the order returned by the store.
    @Published private(set) var alerts: [AgencyAlert] = []

    /// `true` while a refresh is in flight; flips to `false` on the next
    /// `agencyAlertsUpdated()` callback.
    @Published private(set) var isLoading: Bool = false

    /// The last refresh failed, so an empty `alerts` doesn't mean there are none.
    @Published private(set) var loadFailed: Bool = false

    /// IDs of collapsed sections.
    @Published var collapsedSections: Set<String> = []

    // MARK: - Private

    private let application: Application
    private let alertsStore: AgencyAlertsStore

    // MARK: - Init

    init(application: Application) {
        self.application = application
        self.alertsStore = application.alertsStore
        super.init()
        self.alertsStore.addDelegate(self)
        self.alerts = dedupedAlerts()
    }

    // MARK: - Intent

    func reloadServerData() {
        // Without an API service (no region resolved yet) the store's update
        // returns without ever calling its delegates, so setting isLoading
        // would leave the spinner/refresh control spinning forever. Publish
        // false explicitly so the VC ends refreshing.
        guard application.apiService != nil else {
            isLoading = false
            return
        }
        isLoading = true
        alertsStore.checkForUpdates()
    }

    /// Reloads, and returns once the load has finished, so a pull to refresh
    /// keeps its spinner until then.
    func refresh() async {
        reloadServerData()
        // Ends with the pull's task too, so leaving the screen never strands it.
        for await isLoading in $isLoading.values where !isLoading { return }
    }

    /// Collapses the section a tapped header belongs to, or expands it again.
    func toggleCollapsed(_ sectionID: String) {
        if collapsedSections.contains(sectionID) {
            collapsedSections.remove(sectionID)
        } else {
            collapsedSections.insert(sectionID)
        }
    }

    /// What sharing an alert sends.
    enum ShareItem: Equatable {
        case link(URL)
        case text(String)
    }

    /// The alert's link when it has one, otherwise its title and body.
    static func shareItem(for alert: AgencyAlert, locale: Locale = .current) -> ShareItem {
        if let url = alert.url(forLocale: locale) {
            return .link(url)
        }
        let title = alert.title(forLocale: locale) ?? ""
        let body = alert.body(forLocale: locale) ?? ""
        return .text("\(title)\n\n\(body)")
    }

    /// The title shown in place of an empty list. "No Alerts" would be a claim
    /// the app can't make when it couldn't ask.
    var emptyStateTitle: String {
        loadFailed ? ErrorReport.Subject.serviceAlerts.title : Strings.emptyAlertTitle
    }

    /// Shown under `emptyStateTitle`: the region the alerts would be for.
    var emptyStateDescription: String? {
        application.currentRegion?.name
    }

    // MARK: - AgencyAlertsDelegate

    func agencyAlertsUpdated() {
        alerts = dedupedAlerts()
        loadFailed = false
        isLoading = false
    }

    func agencyAlertsStore(_ store: AgencyAlertsStore, displayError error: Error) {
        loadFailed = true
        isLoading = false
    }

    // MARK: - Sections

    /// Alerts grouped by agency name for list presentation.
    struct AlertSection: Identifiable {
        let id: String
        let title: String
        let alerts: [AgencyAlert]
    }

    /// Groups `alerts` by agency name, sorted by section ID and localized alert title.
    static func groupedAlertSections(from alerts: [AgencyAlert], locale: Locale = .current) -> [AlertSection] {
        let groupedAlerts = Dictionary(grouping: alerts, by: { $0.agency?.agency.name ?? "" })
        return groupedAlerts.map { group in
            let sortedAlerts = group.value.sorted {
                ($0.title(forLocale: locale) ?? "") < ($1.title(forLocale: locale) ?? "")
            }
            return AlertSection(id: "agency_alerts_\(group.key)", title: group.key, alerts: sortedAlerts)
        }.sorted(by: \.id)
    }

    func isAlertUnread(_ alert: AgencyAlert) -> Bool {
        alertsStore.isAlertUnread(alert)
    }

    // MARK: - Helpers

    private func dedupedAlerts() -> [AgencyAlert] {
        var seenIDs = Set<String>()
        return alertsStore.agencyAlerts.filter { seenIDs.insert($0.id).inserted }
    }
}

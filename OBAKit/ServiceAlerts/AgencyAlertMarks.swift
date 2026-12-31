//
//  AgencyAlertMarks.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Observation
import SwiftUI
import OBAKitCore

extension AgencyAlert {
    /// The alert's title in the rider's language, or "Service Alert" for one
    /// the agency sent without a title.
    var displayTitle: String {
        guard let title = title(forLocale: .current)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
            return Strings.serviceAlert
        }
        return title
    }
}

/// The mark for a service alert on a bookmark or a route's page: the stop
/// page's alert glyph, in its colour (`warningText`, which holds its contrast
/// in light, dark and Increase Contrast). Decorative: where it shows, the alert
/// is also said in words.
struct ServiceAlertGlyph: View {
    static let systemImage = "exclamationmark.triangle"

    var body: some View {
        Image(systemName: Self.systemImage)
            .fontWeight(.semibold)
            .foregroundStyle(Color(uiColor: ThemeColors.shared.warningText))
            .accessibilityHidden(true)
    }
}

/// Opens one of `alerts`: the only one straight away, or with several, the one
/// picked from a menu of their titles.
struct ServiceAlertPicker<Label: View>: View {
    let alerts: [AgencyAlert]
    let onSelect: (AgencyAlert) -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        if alerts.count == 1, let alert = alerts.first {
            Button { onSelect(alert) } label: { label() }
        } else {
            Menu {
                ServiceAlertMenuItems(alerts: alerts, onSelect: onSelect)
            } label: {
                label()
            }
        }
    }
}

/// An item for each alert, by its title, to open it: in a picker's menu and a
/// bookmark's context menu.
struct ServiceAlertMenuItems: View {
    let alerts: [AgencyAlert]
    let onSelect: (AgencyAlert) -> Void

    var body: some View {
        ForEach(alerts) { alert in
            Button {
                onSelect(alert)
            } label: {
                Label(alert.displayTitle, systemImage: ServiceAlertGlyph.systemImage)
            }
        }
    }
}

extension View {
    /// A VoiceOver action for each alert, named by its title, that opens it:
    /// for a row or card that speaks as one element, where the alert's own
    /// control can't be reached.
    func serviceAlertActions(_ alerts: [AgencyAlert], onSelect: @escaping (AgencyAlert) -> Void) -> some View {
        accessibilityActions {
            ForEach(alerts) { alert in
                Button(alert.displayTitle) { onSelect(alert) }
            }
        }
    }
}

/// Counts `AgencyAlertsStore`'s updates, for a view that looks its alerts up
/// as it draws: a view that reads them through `alerts(forRoute:in:)` draws
/// again when the alerts change.
@Observable
final class AgencyAlertsObserver: NSObject, AgencyAlertsDelegate {
    private var revision = 0

    @ObservationIgnored private weak var store: AgencyAlertsStore?

    /// Starts listening to `store`. The store holds its delegates weakly, so
    /// nothing needs removing when the view goes.
    func observe(_ store: AgencyAlertsStore) {
        guard self.store !== store else { return }
        self.store?.removeDelegate(self)
        self.store = store
        store.addDelegate(self)
    }

    /// `store`'s active alerts for `routeID`. Reads `revision`, so the view
    /// that draws them draws again at the store's next update.
    func alerts(forRoute routeID: RouteID, in store: AgencyAlertsStore) -> [AgencyAlert] {
        _ = revision
        return store.alertIndex.alerts(forRoute: routeID)
    }

    func agencyAlertsUpdated() {
        revision &+= 1
    }
}

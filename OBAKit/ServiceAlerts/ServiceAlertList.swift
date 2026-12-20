//
//  ServiceAlertList.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// A stop's service alerts in one section, each row opening its alert. The
/// classic layout's `ServiceAlertListController` shows it.
struct ServiceAlertList: View {
    let alerts: [ServiceAlert]
    let onSelect: (ServiceAlert) -> Void

    /// "Service Alerts (3)", or "Service Alert" for just one.
    static func headerTitle(count: Int) -> String {
        count > 1 ? "\(Strings.serviceAlerts) (\(count))" : Strings.serviceAlert
    }

    var body: some View {
        List {
            Section {
                ForEach(alerts) { alert in
                    ServiceAlertListRow(alert: alert) { onSelect(alert) }
                }
            } header: {
                Text(Self.headerTitle(count: alerts.count))
            }
            .textCase(nil)
        }
    }
}

/// The alert's title and the start of its summary, as the UIKit row showed
/// them, with the chevron the Nearby Stops rows have.
private struct ServiceAlertListRow: View {
    let alert: ServiceAlert
    let onSelect: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Agencies often write long summaries; the row shows only the start.
    private static let summaryLength = 256

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.circle")
                    // The UIKit controls' tint, which the row's glyph had.
                    .foregroundStyle(Color(uiColor: ThemeColors.shared.brandTint))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(alert.title(forLocale: .current) ?? "")
                        // Not `.primary`, which in a List button is the tint.
                        .foregroundStyle(Color(uiColor: .label))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 5 : 2)
                    Text(String((alert.body(forLocale: .current) ?? "").prefix(Self.summaryLength)))
                        .font(.subheadline)
                        .foregroundStyle(Color(uiColor: .secondaryLabel))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 8 : 3)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                HomeRowChevron()
            }
            .contentShape(Rectangle())
        }
    }
}

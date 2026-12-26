//
//  WatchAlertDetailView.swift
//  OBAKitWatch
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

extension WatchServiceAlertSeverity {
    var systemImageName: String {
        switch self {
        case .severe:
            return "exclamationmark.octagon.fill"
        case .warning:
            return "exclamationmark.triangle.fill"
        case .info:
            return "info.circle.fill"
        }
    }

    var tintColor: Color {
        switch self {
        case .severe:
            return .red
        case .warning:
            return .orange
        case .info:
            return .blue
        }
    }

    var localizedTitle: String {
        switch self {
        case .severe:
            return OBALoc("alerts.severity.severe", value: "Severe Alert", comment: "Label for a severe transit service alert on Apple Watch")
        case .warning:
            return OBALoc("alerts.severity.warning", value: "Service Warning", comment: "Label for a warning-level transit service alert on Apple Watch")
        case .info:
            return OBALoc("alerts.severity.info", value: "Service Info", comment: "Label for an informational transit service alert on Apple Watch")
        }
    }
}

/// Compact severity badge rendered inside `WatchBookmarkRow` when an alert matches.
struct WatchAlertBadge: View {
    let alerts: [WatchServiceAlert]

    private var highestSeverity: WatchServiceAlertSeverity? {
        alerts.map(\.severity).max()
    }

    var body: some View {
        if let highestSeverity {
            HStack(spacing: 3) {
                Image(systemName: highestSeverity.systemImageName)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(highestSeverity.tintColor)
                if alerts.count > 1 {
                    Text("\(alerts.count)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(highestSeverity.tintColor)
                }
            }
            .accessibilityHidden(true)
        }
    }
}

/// Tappable banner summarizing active service alerts for a stop or bookmark set.
struct WatchAlertBannerButton: View {
    let alerts: [WatchServiceAlert]
    let action: () -> Void

    private var highestSeverity: WatchServiceAlertSeverity {
        alerts.map(\.severity).max() ?? .info
    }

    private var summaryTitle: String {
        if alerts.count == 1 {
            return alerts.first?.title ?? Strings.serviceAlert
        }
        return String.localizedStringWithFormat(
            OBALoc("alerts.banner_count_fmt", value: "%d Service Alerts", comment: "Banner title showing how many active service alerts affect a stop on Apple Watch"),
            alerts.count
        )
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: highestSeverity.systemImageName)
                    .foregroundStyle(highestSeverity.tintColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(highestSeverity.localizedTitle)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(highestSeverity.tintColor)
                    Text(summaryTitle)
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 2)
        }
    }
}

/// Native scrollable service alert reader for Apple Watch.
struct WatchAlertDetailView: View {
    let alerts: [WatchServiceAlert]
    @Environment(WatchAppHost.self) private var host
    @Environment(\.dismiss) private var dismiss

    @ViewBuilder
    private func shareButton(for alert: WatchServiceAlert) -> some View {
        if let url = alert.sourceURL {
            ShareLink(item: url) {
                Label(Strings.share, systemImage: "square.and.arrow.up")
            }
        } else {
            ShareLink(item: alert.shareText) {
                Label(Strings.share, systemImage: "square.and.arrow.up")
            }
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if alerts.isEmpty {
                    MessageView(
                        text: OBALoc("alerts.detail.empty", value: "No active service alerts.", comment: "Empty state when viewing service alerts on Apple Watch"),
                        systemImage: "checkmark.circle"
                    )
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(alerts) { alert in
                                alertCard(alert)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                    }
                }
            }
            .navigationTitle(Strings.serviceAlerts)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(Strings.done) {
                        dismiss()
                    }
                }
            }
        }
    }

    private func alertCard(_ alert: WatchServiceAlert) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: alert.severity.systemImageName)
                    .foregroundStyle(alert.severity.tintColor)
                    .accessibilityHidden(true)
                Text(alert.severity.localizedTitle)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(alert.severity.tintColor)
            }

            Text(alert.title)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)

            if let timeframe = formattedTimeframe(for: alert) {
                Text(timeframe)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if let body = alert.body, !body.isEmpty {
                Text(body)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            shareButton(for: alert)
                .font(.footnote)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.secondary.opacity(0.16))
        )
    }

    private func formattedTimeframe(for alert: WatchServiceAlert) -> String? {
        guard let period = alert.activePeriod() else { return nil }
        let formatter = host.formatters.shortDateTimeFormatter
        switch (period.startDate, period.endDate) {
        case (let start?, let end?):
            return "\(formatter.string(from: start)) – \(formatter.string(from: end))"
        case (let start?, nil):
            return formatter.string(from: start)
        case (nil, let end?):
            return formatter.string(from: end)
        case (nil, nil):
            return nil
        }
    }

}

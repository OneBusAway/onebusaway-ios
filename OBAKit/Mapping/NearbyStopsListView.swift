//
//  NearbyStopsListView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import CoreLocation
import OBAKitCore

/// What the classic map panel's list shows: high-severity alerts, then the stops on the map.
struct NearbyStopsListContent {
    /// A stop, with what VoiceOver reads for it.
    struct StopRow: Identifiable {
        let stop: Stop
        /// The map pin's label, then how far away the stop is.
        let accessibilityLabel: String
        /// "Service alert" when one of the alerts applies to the stop.
        let accessibilityValue: String?

        var id: Stop.ID { stop.id }
    }

    let alerts: [AgencyAlert]
    let stops: [StopRow]

    static let empty = NearbyStopsListContent(alerts: [], stops: [], userLocation: nil)

    var isEmpty: Bool {
        alerts.isEmpty && stops.isEmpty
    }

    init(alerts: [AgencyAlert], stops: [Stop], userLocation: CLLocation?) {
        self.alerts = alerts
        self.stops = stops.map { stop in
            StopRow(
                stop: stop,
                accessibilityLabel: NearbyStopsListViewController.accessibilityLabel(for: stop, from: userLocation),
                accessibilityValue: alerts.contains { $0.applies(to: stop) } ? Strings.serviceAlert : nil
            )
        }
    }
}

/// Holds the list's content, so `NearbyStopsListViewController` can replace it and the list redraws.
@Observable
final class NearbyStopsListModel {
    var content = NearbyStopsListContent.empty
}

/// The classic map panel's list when it isn't searching. Hosted by `NearbyStopsListViewController`.
struct NearbyStopsListView: View {
    /// What the list's rows and button do.
    struct Actions {
        var selectStop: (Stop.ID) -> Void
        var selectAlert: (AgencyAlert) -> Void
        var expandSearch: () -> Void
        /// The stop page to show as a row's long-press preview.
        var previewStop: (Stop.ID) -> UIViewController?
    }

    /// An item in a stop row's long-press menu.
    struct StopMenuItem {
        let title: String
        let systemImage: String
        let action: () -> Void
    }

    let model: NearbyStopsListModel
    let actions: Actions

    /// A stop row's long-press menu, shown with the stop page's preview.
    ///
    /// Never empty: SwiftUI drops a context menu that has no items, and its
    /// preview with it. Open does what tapping the row does, since SwiftUI
    /// can't commit a preview.
    func stopMenuItems(for stopID: Stop.ID) -> [StopMenuItem] {
        [
            StopMenuItem(
                title: OBALoc("nearby_controller.context_menu.open", value: "Open", comment: "The verb 'to open'. An item in the long-press menu of a nearby stop, which opens the stop."),
                systemImage: "arrow.right.circle",
                action: { actions.selectStop(stopID) }
            )
        ]
    }

    var body: some View {
        // A list even when there's nothing in it: the floating panel tracks the
        // list's scroll view, and an empty state in its place would take it away.
        List {
            if !model.content.alerts.isEmpty {
                Section {
                    ForEach(model.content.alerts) { alert in
                        alertRow(alert)
                    }
                } header: {
                    header(Strings.serviceAlerts)
                }
                .textCase(nil)
            }

            if !model.content.stops.isEmpty {
                Section {
                    ForEach(model.content.stops) { row in
                        NearbyStopRow(row: row) {
                            actions.selectStop(row.id)
                        }
                        .contextMenu {
                            ForEach(stopMenuItems(for: row.id), id: \.title) { item in
                                Button(action: item.action) {
                                    Label(item.title, systemImage: item.systemImage)
                                }
                            }
                        } preview: {
                            NearbyStopPreview(makeController: { actions.previewStop(row.id) })
                                .frame(width: 320, height: 400)
                        }
                    }
                } header: {
                    header(Strings.nearbyStops)
                }
                .textCase(nil)
            }
        }
        .searchListChrome()
        .overlay {
            if model.content.isEmpty {
                NearbyStopsEmptyState(onExpandSearch: actions.expandSearch)
            }
        }
    }

    private func header(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
    }

    /// As the map panel's Home sheet shows an alert.
    private func alertRow(_ alert: AgencyAlert) -> some View {
        Button {
            actions.selectAlert(alert)
        } label: {
            Label {
                Text(alert.title(forLocale: .current) ?? Strings.serviceAlerts)
                    .foregroundStyle(Color(uiColor: .label))
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
        }
    }
}

/// A stop in the look of the map panel's `HomeStopRow`, but with the direction
/// letter in its title, as this list has always shown it, and the distance in
/// what VoiceOver reads.
struct NearbyStopRow: View {
    let row: NearbyStopsListContent.StopRow
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 12) {
                Image(uiImage: Icons.squircleTransportIcon(for: row.stop.prioritizedRouteTypeForDisplay))
                    .frame(width: Icons.squircleIconSize, height: Icons.squircleIconSize)

                VStack(alignment: .leading, spacing: 0) {
                    Text(row.stop.nameWithLocalizedDirectionAbbreviation)
                        .font(.stopRowTitle)
                        .foregroundStyle(.primary)

                    Text(row.stop.subtitle(separator: " · "))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                HomeRowChevron()
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // The title abbreviates the direction, "(W)", which VoiceOver reads as a letter.
        .accessibilityElement()
        .accessibilityLabel(row.accessibilityLabel)
        .accessibilityValue(row.accessibilityValue ?? "")
        .accessibilityHint(StopAnnotationView.accessibilityHint)
        .accessibilityAddTraits(.isButton)
    }
}

/// A row's long-press preview: the stop page, built only when the preview opens.
private struct NearbyStopPreview: UIViewControllerRepresentable {
    let makeController: () -> UIViewController?

    func makeUIViewController(context: Context) -> UIViewController {
        guard let controller = makeController() else { return UIViewController() }
        // SwiftUI can't commit a preview, so it stays in preview mode.
        (controller as? Previewable)?.enterPreviewMode()
        return controller
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
}

/// Shown when there are no stops on the map and no alerts.
private struct NearbyStopsEmptyState: View {
    let onExpandSearch: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            VStack(spacing: 8) {
                Text(OBALoc("nearby_controller.empty_set.title", value: "No Nearby Stops", comment: "Title for the empty set indicator on the Nearby controller"))
                    .font(.headline)
                    .foregroundColor(.primary)

                Text(OBALoc("nearby_controller.empty_set.body", value: "Zoom out or pan around to find some stops.", comment: "Body for the empty set indicator on the Nearby controller."))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 40)

            TaskButton(OBALoc("nearby_controller.empty_set.button", value: "Search Wider Area", comment: "Button to search wider area"), actionOptions: []) {
                onExpandSearch()
            }
            .buttonStyle(.borderedProminent)
            // A fill under white text: `brandTint` lightens in dark mode,
            // leaving white at 2.7:1; `brandAccent` keeps AA in both.
            .tint(Color(uiColor: ThemeColors.shared.brandAccent))
            .clipShape(Capsule())
        }
    }
}

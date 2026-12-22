//
//  MoreAlertsView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// Displays regional service alerts grouped by agency inside `MoreSheetView`'s `NavigationStack`.
struct MoreAlertsView: View {
    let application: Application

    @StateObject private var viewModel: AgencyAlertsViewModel
    @State private var collapsedSections: Set<String> = []
    @State private var hasLoaded = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(application: Application) {
        self.application = application
        _viewModel = StateObject(wrappedValue: AgencyAlertsViewModel(application: application))
    }

    private var sections: [AgencyAlertsViewModel.AlertSection] {
        AgencyAlertsViewModel.groupedAlertSections(from: viewModel.alerts, locale: .current)
    }

    var body: some View {
        Group {
            if sections.isEmpty {
                let title = viewModel.loadFailed ? ErrorReport.Subject.serviceAlerts.title : Strings.emptyAlertTitle
                EmptyStateView(
                    title: title,
                    description: application.currentRegion?.name,
                    systemImage: "exclamationmark.triangle"
                )
            } else {
                List {
                    ForEach(sections) { section in
                        Section {
                            if !collapsedSections.contains(section.id) {
                                ForEach(section.alerts, id: \.id) { alert in
                                    alertRow(alert)
                                }
                            }
                        } header: {
                            sectionHeader(for: section)
                        }
                        .textCase(nil)
                    }
                }
                .searchListChrome()
            }
        }
        .navigationTitle(Text(OBALoc(
            "agency_alerts_controller.title",
            value: "Alerts",
            comment: "The title of the Agency Alerts controller."
        )))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if viewModel.isLoading {
                ToolbarItem(placement: .topBarTrailing) {
                    ProgressView()
                        .accessibilityLabel(Text(Strings.loading))
                }
            }
        }
        .refreshable {
            viewModel.reloadServerData()
        }
        .onAppear {
            guard !hasLoaded else { return }
            hasLoaded = true
            viewModel.reloadServerData()
        }
    }

    private func sectionHeader(for section: AgencyAlertsViewModel.AlertSection) -> some View {
        let isCollapsed = collapsedSections.contains(section.id)
        return Button {
            withAnimation {
                if isCollapsed {
                    collapsedSections.remove(section.id)
                } else {
                    collapsedSections.insert(section.id)
                }
                viewModel.collapsedSections = collapsedSections
            }
        } label: {
            HStack {
                Text(section.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Spacer()
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isHeader)
    }

    private func alertRow(_ alert: AgencyAlert) -> some View {
        let title = alert.title(forLocale: .current) ?? ""
        let bodyText = alert.body(forLocale: .current) ?? ""
        let preview = String(bodyText.prefix(256))
        let isUnread = viewModel.isAlertUnread(alert)
        let isAX = dynamicTypeSize.isAccessibilitySize

        return NavigationLink(value: MoreDestination.alertDetail(alert)) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: isUnread ? "exclamationmark.circle.fill" : "exclamationmark.circle")
                    .foregroundStyle(isUnread ? Color(uiColor: ThemeColors.shared.brandAccent) : .secondary)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(isAX ? 5 : 2)
                    if !preview.isEmpty {
                        Text(preview)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(isAX ? 8 : 3)
                    }
                }
            }
        }
        .contextMenu {
            if let url = alert.url(forLocale: .current) {
                ShareLink(item: url) {
                    Label(Strings.share, systemImage: "square.and.arrow.up")
                }
            } else {
                ShareLink(item: "\(title)\n\n\(bodyText)") {
                    Label(Strings.share, systemImage: "square.and.arrow.up")
                }
            }
        }
    }
}

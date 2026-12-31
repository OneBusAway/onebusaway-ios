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

/// Displays regional service alerts grouped by agency: inside `MoreSheetView`'s
/// `NavigationStack` on the map panel, and hosted by `AgencyAlertsViewController`
/// on the classic tabs.
struct MoreAlertsView: View {
    /// What the classic tabs' `AgencyAlertsViewController` does for the list.
    struct Host {
        /// Opens an alert.
        let open: (AgencyAlert) -> Void
        /// Builds the controller a long press on an alert previews.
        let preview: (AgencyAlert) -> UIViewController?
    }

    let application: Application

    /// Nil inside a `NavigationStack`, where a row is a navigation link to
    /// `MoreDestination.alertDetail` and its long-press menu has no preview.
    var host: Host?

    @StateObject private var viewModelOwner: ViewModelOwner<AgencyAlertsViewModel>
    @State private var hasLoaded = false
    @State private var timingFilter = AgencyAlertTimingFilter.all
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(application: Application, host: Host? = nil) {
        self.application = application
        self.host = host
        _viewModelOwner = StateObject(wrappedValue: ViewModelOwner(AgencyAlertsViewModel(application: application)))
    }

    private var viewModel: AgencyAlertsViewModel { viewModelOwner.viewModel }

    var body: some View {
        let unreadIDs = viewModel.unreadAlertIDs

        VStack(spacing: 0) {
            if !viewModel.alerts.isEmpty {
                timingFilterPicker
                    .padding(.horizontal)
                    .padding(.vertical, 8)
            }
            if timingFilter == .all {
                alertList(asOf: Date(), unreadIDs: unreadIDs)
            } else {
                let dates = AgencyAlertTimingFilter.transitionDates(for: viewModel.alerts, now: Date())
                TimelineView(.explicit(dates)) { context in
                    alertList(asOf: context.date, unreadIDs: unreadIDs)
                }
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
            await viewModel.refresh()
        }
        .sensoryFeedback(.selection, trigger: viewModel.collapsedSections)
        .onAppear {
            guard !hasLoaded else { return }
            hasLoaded = true
            viewModel.reloadServerData()
        }
    }

    private var picker: some View {
        Picker(
            OBALoc("agency_alerts_controller.timing.label", value: "Alert Timing", comment: "Label for the service alert timing filter"),
            selection: $timingFilter
        ) {
            ForEach(AgencyAlertTimingFilter.allCases, id: \.self) { filter in
                Text(filter.title).tag(filter)
            }
        }
    }

    @ViewBuilder
    private var timingFilterPicker: some View {
        if dynamicTypeSize.isAccessibilitySize {
            picker.pickerStyle(.menu)
        } else {
            picker.pickerStyle(.segmented)
        }
    }

    @ViewBuilder
    private func alertList(asOf date: Date, unreadIDs: Set<String>) -> some View {
        let alerts = viewModel.alerts.filter { timingFilter.includes($0, at: date) }
        let sections = AgencyAlertsViewModel.groupedAlertSections(from: alerts, locale: .current)
        let collapsedSections = viewModel.collapsedSections
        if sections.isEmpty {
            GeometryReader { geometry in
                ScrollView {
                    EmptyStateView(
                        title: viewModel.loadFailed ? viewModel.emptyStateTitle : timingFilter.emptyTitle,
                        description: viewModel.emptyStateDescription,
                        systemImage: "exclamationmark.triangle"
                    )
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height)
                }
            }
        } else {
            List {
                ForEach(sections) { section in
                    Section {
                        if !collapsedSections.contains(section.id) {
                            ForEach(section.alerts, id: \.id) { alert in
                                alertRow(alert, isUnread: unreadIDs.contains(alert.id))
                            }
                        }
                    } header: {
                        sectionHeader(for: section, isCollapsed: collapsedSections.contains(section.id))
                    }
                    .textCase(nil)
                }
            }
            .searchListChrome()
        }
    }

    private func sectionHeader(for section: AgencyAlertsViewModel.AlertSection, isCollapsed: Bool) -> some View {
        Button {
            withAnimation {
                viewModel.toggleCollapsed(section.id)
            }
        } label: {
            HStack {
                Text(section.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Spacer()
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .font(.caption.weight(.semibold))
                    // Brand green on the classic tabs, as the rows' chevrons are.
                    .foregroundStyle(host == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color(uiColor: ThemeColors.shared.brand)))
                    .accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isHeader)
        // The chevron is the only visible cue and it is hidden from VoiceOver.
        .accessibilityValue(isCollapsed
            ? OBALoc("stop_page.grouped.a11y_collapsed", value: "collapsed", comment: "VoiceOver value of a collapsible header or grouped route card whose contents are hidden.")
            : OBALoc("stop_page.grouped.a11y_expanded", value: "expanded", comment: "VoiceOver value of a collapsible header or grouped route card whose contents are showing."))
    }

    /// On the classic tabs a row opens the alert through the host, and its
    /// long-press menu comes with the host's preview. Open does what tapping
    /// the row does, since SwiftUI can't commit a preview.
    @ViewBuilder
    private func alertRow(_ alert: AgencyAlert, isUnread: Bool) -> some View {
        if let host {
            Button {
                host.open(alert)
            } label: {
                HStack {
                    alertLabel(alert, isUnread: isUnread)
                    Spacer(minLength: 8)
                    HomeRowChevron()
                }
            }
            // Or the row's text takes the button's tint.
            .foregroundStyle(.primary)
            .contextMenu {
                Button {
                    host.open(alert)
                } label: {
                    Label(
                        OBALoc("agency_alerts_controller.context_menu.open", value: "Open", comment: "The verb 'to open'. An item in the long-press menu of a service alert, which opens the alert."),
                        systemImage: "arrow.right.circle"
                    )
                }
                shareLink(for: alert)
            } preview: {
                AlertPreview(makeController: { host.preview(alert) })
                    .frame(width: 320, height: 400)
            }
        } else {
            NavigationLink(value: MoreDestination.alertDetail(alert)) {
                alertLabel(alert, isUnread: isUnread)
            }
            .contextMenu {
                shareLink(for: alert)
            }
        }
    }

    private func alertLabel(_ alert: AgencyAlert, isUnread: Bool) -> some View {
        let title = alert.title(forLocale: .current) ?? ""
        let preview = String((alert.body(forLocale: .current) ?? "").prefix(256))
        let isAX = dynamicTypeSize.isAccessibilitySize

        return HStack(alignment: .top, spacing: 12) {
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
        // The filled icon is the only sign an alert is unread, and it is hidden.
        .accessibilityElement(children: .combine)
        .accessibilityValue(isUnread
            ? OBALoc("agency_alerts_controller.a11y_unread", value: "Unread", comment: "VoiceOver value of a service alert row the rider has not opened yet. Sighted riders see a filled icon.")
            : "")
    }

    @ViewBuilder
    private func shareLink(for alert: AgencyAlert) -> some View {
        switch AgencyAlertsViewModel.shareItem(for: alert) {
        case .link(let url):
            ShareLink(item: url) {
                Label(Strings.share, systemImage: "square.and.arrow.up")
            }
        case .text(let text):
            ShareLink(item: text) {
                Label(Strings.share, systemImage: "square.and.arrow.up")
            }
        }
    }
}

/// An alert's long-press preview: the controller its host builds, made only
/// when the preview opens.
private struct AlertPreview: UIViewControllerRepresentable {
    let makeController: () -> UIViewController?

    func makeUIViewController(context: Context) -> UIViewController {
        makeController() ?? UIViewController()
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
}

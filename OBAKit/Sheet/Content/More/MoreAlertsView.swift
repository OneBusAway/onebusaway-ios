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

    @StateObject private var viewModel: AgencyAlertsViewModel
    @State private var hasLoaded = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(application: Application, host: Host? = nil) {
        self.application = application
        self.host = host
        _viewModel = StateObject(wrappedValue: AgencyAlertsViewModel(application: application))
    }

    private var sections: [AgencyAlertsViewModel.AlertSection] {
        AgencyAlertsViewModel.groupedAlertSections(from: viewModel.alerts, locale: .current)
    }

    var body: some View {
        Group {
            if sections.isEmpty {
                // In a scroll view, so a pull refreshes here as it does on the list.
                GeometryReader { geometry in
                    ScrollView {
                        EmptyStateView(
                            title: viewModel.emptyStateTitle,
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
                            if !viewModel.collapsedSections.contains(section.id) {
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
            await viewModel.refresh()
        }
        .sensoryFeedback(.selection, trigger: viewModel.collapsedSections)
        .onAppear {
            guard !hasLoaded else { return }
            hasLoaded = true
            viewModel.reloadServerData()
        }
    }

    private func sectionHeader(for section: AgencyAlertsViewModel.AlertSection) -> some View {
        let isCollapsed = viewModel.collapsedSections.contains(section.id)
        return Button {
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
    }

    /// On the classic tabs a row opens the alert through the host, and its
    /// long-press menu comes with the host's preview. Open does what tapping
    /// the row does, since SwiftUI can't commit a preview.
    @ViewBuilder
    private func alertRow(_ alert: AgencyAlert) -> some View {
        if let host {
            Button {
                host.open(alert)
            } label: {
                HStack {
                    alertLabel(alert)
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
                alertLabel(alert)
            }
            .contextMenu {
                shareLink(for: alert)
            }
        }
    }

    private func alertLabel(_ alert: AgencyAlert) -> some View {
        let title = alert.title(forLocale: .current) ?? ""
        let preview = String((alert.body(forLocale: .current) ?? "").prefix(256))
        let isUnread = viewModel.isAlertUnread(alert)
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

/// Native SwiftUI detail view for a service alert pushed from `MoreAlertsView`.
struct MoreAlertDetailView: View {
    let alert: AgencyAlert
    @State private var safariLink: MoreSafariLink?

    private var content: TransitAlertDetailContent {
        TransitAlertDetailContent(alert: alert, locale: .current)
    }

    private var attributedBody: AttributedString {
        let nsAttributed = content.attributedBody(
            textColor: ThemeColors.shared.label,
            linkColor: ThemeColors.shared.brandAccent
        )
        return (try? AttributedString(nsAttributed, including: \.uiKit)) ?? AttributedString(content.body)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(content.title)
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)

                Text(attributedBody)
                    .font(.body)
                    .textSelection(.enabled)
                    .environment(\.openURL, OpenURLAction { url in
                        guard TransitAlertDetailContent.isValidAlertURL(url) else {
                            return .discarded
                        }
                        safariLink = MoreSafariLink(url: url)
                        return .handled
                    })

                if let url = content.destinationURL {
                    Button {
                        safariLink = MoreSafariLink(url: url)
                    } label: {
                        Text(Strings.learnMore)
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(uiColor: ThemeColors.shared.brandAccent))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .navigationTitle(Text(Strings.serviceAlert))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $safariLink) { link in
            SafariSheetView(url: link.url)
        }
    }
}

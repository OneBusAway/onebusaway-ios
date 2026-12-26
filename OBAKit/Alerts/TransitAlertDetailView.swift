//
//  TransitAlertDetailView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import UIKit
import OBAKitCore

/// The page for one service alert: its title, when it applies, the routes it is
/// about, its text, and a link to the agency's page for it.
///
/// Every way into an alert opens this page: stop and trip pages and the classic
/// alerts list through `Router.navigateTo(alert:)`, Home through
/// `AppSheetViewFactory`, and the More tab's alerts list.
struct TransitAlertDetailView: View {
    @State private var model: TransitAlertDetailModel
    @State private var safariLink: MoreSafariLink?

    /// Set when the page stands on its own, as a sheet: it then brings its own
    /// navigation bar with a Close button. Pushed onto a navigation stack, the back
    /// button closes it instead.
    let onClose: (() -> Void)?

    init(model: TransitAlertDetailModel, onClose: (() -> Void)? = nil) {
        _model = State(initialValue: model)
        self.onClose = onClose
    }

    /// The model the page was built with, for tests.
    var modelForTesting: TransitAlertDetailModel { model }

    var body: some View {
        if let onClose {
            NavigationStack {
                page
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            SheetDismissButton(.close, action: onClose)
                        }
                    }
            }
        } else {
            page
        }
    }

    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(model.content.title)
                    .font(.title2.bold())
                    .accessibilityLabel(Text(model.content.spokenTitle ?? ""), isEnabled: model.content.spokenTitle != nil)
                    .accessibilityAddTraits(.isHeader)

                if !model.timeframe.isEmpty {
                    timeframe
                }

                if !model.routes.isEmpty {
                    routes
                }

                let body = model.content.attributedBody
                let spokenBody = model.content.spokenBody
                Text(body)
                    // Leave linked text accessible as individual link actions.
                    .accessibilityLabel(Text(spokenBody ?? ""), isEnabled: spokenBody != nil && !body.runs.contains { $0.link != nil })
                    .font(.body)
                    .textSelection(.enabled)
                    .environment(\.openURL, OpenURLAction { url in
                        guard let link = Self.safariLink(for: url) else { return .discarded }
                        safariLink = link
                        return .handled
                    })

                if let url = model.content.destinationURL {
                    Button {
                        safariLink = MoreSafariLink(url: url)
                    } label: {
                        Text(Strings.learnMore)
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .tint(Color(uiColor: ThemeColors.shared.brandAccent))
        .navigationTitle(Text(Strings.serviceAlert))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $safariLink) { link in
            SafariSheetView(url: link.url)
        }
        .task {
            await model.loadUnresolvedRoutes()
        }
    }

    // MARK: - When

    private var timeframe: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "calendar")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(model.timeframe.enumerated()), id: \.offset) { _, line in
                    Text(line)
                }
            }
        }
        .font(.subheadline.weight(.semibold))
        .accessibilityElement(children: .combine)
    }

    // MARK: - Routes

    private var routes: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(Self.affectedRoutesTitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)

            FlowLayout(hSpacing: 6, vSpacing: 6) {
                ForEach(model.routes, id: \.id) { route in
                    routeChip(route)
                }
            }
            // One element that reads the list, rather than a stop per chip.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(model.routes.map(TransitAlertDetailModel.displayName(of:)).formatted(.list(type: .and))))
        }
    }

    /// The stop page header's route chip, without its map focus: a capsule with
    /// the route's name and a dot in its color.
    private func routeChip(_ route: Route) -> some View {
        HStack(spacing: 5) {
            if let color = route.color {
                Circle()
                    .fill(Color(uiColor: color))
                    .frame(width: 7, height: 7)
            }
            Text(TransitAlertDetailModel.displayName(of: route))
                .font(.footnote.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(Color(uiColor: .secondarySystemFill)))
    }

    // MARK: - Helpers

    /// A tapped web link opens in Safari over the page; a link with any other
    /// scheme does nothing.
    static func safariLink(for url: URL) -> MoreSafariLink? {
        TransitAlertDetailContent.isValidAlertURL(url) ? MoreSafariLink(url: url) : nil
    }

    static var affectedRoutesTitle: String {
        OBALoc(
            "transit_alert.affected_routes",
            value: "Affected Routes",
            comment: "Heading above the routes a service alert is about, on the alert's page."
        )
    }
}

// MARK: - UIKit hosts

extension TransitAlertDetailView {
    /// The page for a UIKit navigation controller to push. Its back button closes it.
    static func makePushedController(
        alert: TransitAlertViewModel,
        application: Application,
        locale: Locale = .current
    ) -> UIHostingController<TransitAlertDetailView> {
        let model = TransitAlertDetailModel(alert: alert, application: application, locale: locale)
        let controller = UIHostingController(rootView: TransitAlertDetailView(model: model))
        controller.title = Strings.serviceAlert
        controller.navigationItem.largeTitleDisplayMode = .never
        return controller
    }

    /// The page to present modally, with its own navigation bar and a Close
    /// button that dismisses it.
    static func makePresentedController(
        alert: TransitAlertViewModel,
        application: Application,
        locale: Locale = .current
    ) -> UIHostingController<TransitAlertDetailView> {
        let model = TransitAlertDetailModel(alert: alert, application: application, locale: locale)
        let controller = UIHostingController(rootView: TransitAlertDetailView(model: model))
        controller.rootView = TransitAlertDetailView(model: model) { [weak controller] in
            controller?.dismiss(animated: true)
        }
        return controller
    }
}

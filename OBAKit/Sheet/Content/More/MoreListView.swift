//
//  MoreListView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// The More screen's list: the app header, then `MoreViewModel.sections`.
///
/// Both layouts show this one. The map panel's `MoreSheetView` puts it in a
/// `NavigationStack`; the classic tab's `MoreViewController` hosts it in its
/// UIKit navigation controller. Whichever shows it opens what its rows ask for.
struct MoreListView: View {
    let viewModel: MoreViewModel

    /// Opens a screen a row pushes. Nil inside a `NavigationStack`, where those
    /// rows are navigation links to the matching `MoreDestination` instead.
    var onPush: ((MoreViewModel.PushedScreen) -> Void)?

    /// Opens what only the screen showing the list can present.
    let onPresent: (MoreViewModel.Presentation) -> Void

    var body: some View {
        List {
            headerSection
            ForEach(viewModel.sections) { section in
                Section(section.title) {
                    ForEach(section.rows) { row in
                        rowView(row)
                    }
                }
            }
        }
        .searchListChrome()
    }

    private var headerSection: some View {
        Section {
            VStack(spacing: 4) {
                Image("header", bundle: .obaKit)
                    .resizable()
                    .scaledToFit()
                    .frame(height: 60)
                    .padding(.bottom, ThemeMetrics.controllerMargin / 2)
                    .accessibilityHidden(true)

                Text(Bundle.main.appName)
                    .font(.body.bold())
                Text(Bundle.main.appVersion)
                    .font(.footnote)
                Text(Bundle.main.copyright)
                    .font(.footnote)
                Text(viewModel.headerSupportText)
                    .font(.footnote)
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(Color(uiColor: ThemeColors.shared.lightText))
            .frame(maxWidth: .infinity)
            .padding(ThemeMetrics.controllerMargin)
            .listRowBackground(Color(uiColor: ThemeColors.shared.brandAccent))
            .listRowInsets(EdgeInsets())
        }
    }

    @ViewBuilder
    private func rowView(_ row: MoreViewModel.Row) -> some View {
        if let onPush {
            Button {
                viewModel.select(row, push: onPush, present: onPresent)
            } label: {
                // Every row on the classic tabs ends in a chevron, as its
                // UIKit rows did, and shows its value in grey beside it.
                HStack(spacing: 12) {
                    if let value = row.value {
                        LabeledContent {
                            Text(value).foregroundStyle(.secondary)
                        } label: {
                            Text(row.title)
                        }
                        // At the largest text sizes the value goes under the
                        // title, and the pair no longer fills the row.
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text(row.title)
                        Spacer()
                    }
                    HomeRowChevron()
                }
            }
            .foregroundStyle(.primary)
        } else if case .push(let screen) = row.action {
            NavigationLink(value: screen.destination) {
                Text(row.title)
            }
        } else {
            Button {
                viewModel.select(row, push: { _ in }, present: onPresent)
            } label: {
                if let value = row.value {
                    LabeledContent(row.title, value: value)
                } else {
                    Text(row.title)
                }
            }
            .foregroundStyle(.primary)
        }
    }
}

private extension MoreViewModel.PushedScreen {
    /// The same screen in `MoreSheetView`'s `NavigationStack`.
    var destination: MoreDestination {
        switch self {
        case .alerts: .alerts
        case .agencies: .agencies
        case .credits: .credits
        case .logs: .logs
        }
    }
}

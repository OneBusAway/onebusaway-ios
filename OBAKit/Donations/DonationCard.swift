//
//  DonationCard.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// The inline donation request on a stop's departures.
///
/// All three buttons present modals the stop page owns (the donation flow and
/// the dismiss action sheet), so the page supplies what each one does.
struct DonationCard: View {
    let onDonate: () -> Void
    let onLearnMore: () -> Void
    /// The close (×) button, which asks the rider whether to dismiss or snooze.
    let onClose: () -> Void

    /// The HIG's minimum hit target, as the UIKit close button had.
    private static let closeButtonSide: CGFloat = 44

    /// The close glyph grows with the text, as the UIKit button's did, up to
    /// the button's own size.
    @ScaledMetric(relativeTo: .body) private var closeGlyphSide: CGFloat = 22

    // The fill carries a white title; `brandAccent` keeps it at AA in both appearances.
    private static let accent = Color(uiColor: ThemeColors.shared.brandAccent)

    /// The card's title, naming the app.
    static func title(appName: String) -> String {
        String(
            format: OBALoc("donation_cell.title", value: "🚨 %@ needs your help", comment: "Title of the donation widget that appears on the stop view controller. %@ is the app name."),
            appName
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ThemeMetrics.compactPadding) {
            titleRow
            Text(OBALoc("donation_cell.body", value: "This app is currently built with 100% volunteer labor, and we need you to help us fund future development.", comment: "Body of the donation widget that appears on the stop view controller"))
                // Wraps rather than truncating at large text sizes, where a
                // List row otherwise offers it too little height.
                .fixedSize(horizontal: false, vertical: true)
            buttons
                .padding(.top, ThemeMetrics.padding)
        }
        .padding(ThemeMetrics.padding)
    }

    /// The title, centred on the close button while it is the shorter of the
    /// two, with the button at the top once the title wraps past it.
    private var titleRow: some View {
        HStack(alignment: .top, spacing: 0) {
            Text(Self.title(appName: Bundle.main.appName))
                .font(.title3.bold())
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: Self.closeButtonSide, alignment: .leading)
            Button(action: onClose) {
                let glyphSide = min(closeGlyphSide, Self.closeButtonSide)
                Image(systemName: "xmark.circle.fill")
                    .resizable()
                    .scaledToFit()
                    .frame(width: glyphSide, height: glyphSide)
                    // The UIKit controls' tint, which the button had.
                    .foregroundStyle(Color(uiColor: ThemeColors.shared.brandTint))
                    .frame(width: Self.closeButtonSide, height: Self.closeButtonSide)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(Strings.close)
        }
    }

    /// Side by side while they fit, stacked with Donate Now first when they
    /// don't, as at the largest text sizes.
    private var buttons: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: ThemeMetrics.compactPadding) {
                learnMoreButton
                donateButton
            }
            VStack(spacing: ThemeMetrics.compactPadding) {
                donateButton
                learnMoreButton
            }
        }
    }

    private var learnMoreButton: some View {
        Button(action: onLearnMore) {
            Text(OBALoc("donation_cell.learn_more_button_title", value: "Learn More", comment: "Title of the button that shows the donation explanation UI."))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        // Grey with a label-coloured title, as the UIKit button was, so only
        // Donate Now carries the brand colour.
        .tint(Color(uiColor: .label))
    }

    private var donateButton: some View {
        Button(action: onDonate) {
            Text(OBALoc("donation_cell.donate_button_title", value: "Donate Now", comment: "Title of the button that shows the donation UI."))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(Self.accent)
    }
}

// MARK: - Previews

#Preview {
    List {
        DonationCard(onDonate: {}, onLearnMore: {}, onClose: {})
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

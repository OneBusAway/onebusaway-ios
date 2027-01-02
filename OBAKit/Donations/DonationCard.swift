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

    /// Shut, the card is its title on one row: a stop's departures are what the
    /// rider came for, and the whole card above them pushed the first one off
    /// the sheet at its middle height, and every one off it at the largest
    /// text sizes. The title opens the rest.
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: ThemeMetrics.compactPadding) {
            titleRow
            if isExpanded {
                Text(OBALoc("donation_cell.body", value: "This app is currently built with 100% volunteer labor, and we need you to help us fund future development.", comment: "Body of the donation widget that appears on the stop view controller"))
                    // Wraps rather than truncating at large text sizes, where a
                    // List row otherwise offers it too little height.
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.trailing, 10)
                buttons
                    .padding(.top, ThemeMetrics.compactPadding)
                    .padding(.trailing, 10)
            }
        }
        // The leading edge and the fill are the service alerts card's, which
        // sits directly below (`StopPageTintedCard`, `StopPageCardHeader`).
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .padding(.vertical, isExpanded ? 10 : 0)
        .background(Color(uiColor: .secondarySystemFill), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    /// The title, which opens and shuts the card, and the close button beside it.
    private var titleRow: some View {
        HStack(alignment: .center, spacing: 0) {
            Button {
                withAnimation(.snappy(duration: 0.25)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: ThemeMetrics.compactPadding) {
                    Text(Self.title(appName: Bundle.main.appName))
                        .font(isExpanded ? .title3.bold() : .subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.down")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        .accessibilityHidden(true)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: Self.closeButtonSide, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded
                ? OBALoc("stop_page.grouped.a11y_expanded", value: "expanded", comment: "VoiceOver value of a collapsible header or grouped route card whose contents are showing.")
                : OBALoc("stop_page.grouped.a11y_collapsed", value: "collapsed", comment: "VoiceOver value of a collapsible header or grouped route card whose contents are hidden."))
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

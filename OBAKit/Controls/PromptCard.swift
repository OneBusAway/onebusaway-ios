//
//  PromptCard.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// A prompt shown over the whole app: a title, an optional badge, message and rows of its own,
/// and up to two buttons. `PromptCardPresenter` puts it on screen and closes it after any button.
struct PromptCard {
    /// A button on the card.
    struct Action {
        let title: String
        let perform: () -> Void
    }

    /// A decorative image under the title.
    var badge: UIImage?
    let title: String
    var message: String?
    /// Rows of the card's own under the message, such as the alarm picker's lead time wheel.
    var content: AnyView?
    /// The filled button.
    var primary: Action?
    /// The plain button under it.
    var secondary: Action?
}

/// Draws a `PromptCard`: centred text, a filled button with a plain one under it, and a close
/// button in the corner.
struct PromptCardView: View {
    let card: PromptCard
    let onAction: (PromptCard.Action) -> Void
    let onClose: () -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @AccessibilityFocusState private var titleIsFocused: Bool

    /// The close button's circle: 28 pt, growing with the text up to the button's own size.
    @ScaledMetric(relativeTo: .body) private var closeCircleSide: CGFloat = 28

    /// The HIG's minimum hit target.
    private static let closeButtonSide: CGFloat = 44
    /// The close button's distance from the card's corner.
    private static let closeButtonInset: CGFloat = 12
    private static let cornerRadius: CGFloat = 36

    // The fill carries a white title; `brandAccent` keeps it at AA in both appearances.
    private static let accent = Color(uiColor: ThemeColors.shared.brandAccent)
    private static let tint = Color(uiColor: ThemeColors.shared.brandTint)

    /// The card's insets: wider on a regular width screen, where the card is narrower.
    private var inset: CGFloat {
        horizontalSizeClass == .regular ? 32 : 24
    }

    var body: some View {
        // At the largest text sizes the card can be taller than the screen; then it scrolls.
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
                // A cue that the buttons may be further down.
                .scrollIndicatorsFlash(onAppear: true)
        }
        .background(Color(uiColor: .systemBackground), in: .rect(cornerRadius: Self.cornerRadius, style: .continuous))
        .overlay(alignment: .topTrailing) { closeButton }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, onClose)
        .onAppear { titleIsFocused = true }
    }

    private var content: some View {
        VStack(spacing: inset) {
            Text(card.title)
                .font(.system(.title, weight: .medium))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                // Room for the close button on both sides keeps the title centred.
                .padding(.horizontal, Self.closeButtonSide + Self.closeButtonInset - inset)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($titleIsFocused)

            if let badge = card.badge {
                Image(uiImage: badge)
                    .accessibilityHidden(true)
            }

            if let message = card.message {
                Text(message)
                    .font(.title3)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let content = card.content {
                content
            }

            VStack(spacing: 10) {
                if let primary = card.primary {
                    Button { onAction(primary) } label: {
                        Text(primary.title)
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    // A rounded rectangle, not the default capsule.
                    .buttonBorderShape(.roundedRectangle(radius: 12))
                    .tint(Self.accent)
                }
                if let secondary = card.secondary {
                    Button { onAction(secondary) } label: {
                        Text(secondary.title)
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: Self.closeButtonSide)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .tint(Self.tint)
                }
            }
        }
        .padding(.top, inset + ThemeMetrics.padding)
        .padding([.horizontal, .bottom], inset)
    }

    private var closeButton: some View {
        Button(action: onClose) {
            let circleSide = min(closeCircleSide, Self.closeButtonSide)
            // A grey cross on a neutral fill, never the brand tint.
            Image(systemName: "xmark")
                .font(.system(size: circleSide * 12 / 28, weight: .bold))
                .foregroundStyle(Color(uiColor: .secondaryLabel))
                .frame(width: circleSide, height: circleSide)
                .background(Color(uiColor: .tertiarySystemFill), in: .circle)
                .frame(width: Self.closeButtonSide, height: Self.closeButtonSide)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(Strings.close)
        .padding(Self.closeButtonInset)
    }
}

// MARK: - Previews

#Preview {
    PromptCardView(
        card: PromptCard(
            title: "Change Region?",
            message: "Your region is set to Puget Sound, but you appear to be in San Diego.",
            primary: PromptCard.Action(title: "Change to San Diego") {},
            secondary: PromptCard.Action(title: "Show Puget Sound on the map") {}
        ),
        onAction: { _ in },
        onClose: {}
    )
    .padding(12)
}

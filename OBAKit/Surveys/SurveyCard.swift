//
//  SurveyCard.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// The survey card at the top of a stop's departures: the survey's hero
/// question, answered in place.
///
/// The answer lives in the card's own state, so it survives the stop page's
/// refreshes. Give the card `.id(survey.id)` so a different survey starts over.
struct SurveyCard: View {
    let onNext: (String) -> Void
    let onDismiss: () -> Void
    let onOpenExternalSurvey: () -> Void

    @State private var state: SurveyCardState

    // The tile grows with the question's text, up to a cap: uncapped, an AX5
    // tile leaves the question one word per line.
    @ScaledMetric(relativeTo: .headline) private var tileSize: CGFloat = 42
    @ScaledMetric(relativeTo: .headline) private var tileGlyphSize: CGFloat = 20
    private static let maxTileSize: CGFloat = 72
    private static let maxTileGlyphSize: CGFloat = 34

    /// An option glyph's layout height: under a line of body text, so the
    /// glyph, drawn larger than the text, doesn't make the row taller.
    @ScaledMetric(relativeTo: .body) private var optionGlyphHeight: CGFloat = 18

    /// Matches `SurveyLauncherCardView`, so the survey cards look alike.
    private static let cardRadius: CGFloat = 16
    private static let optionRadius: CGFloat = 10

    // White on `brand` is under 3:1, so filled things use `brandAccent`.
    private static let accent = Color(uiColor: ThemeColors.shared.brandAccent)
    private static let brand = Color(uiColor: ThemeColors.shared.brand)

    init(
        survey: Survey,
        onNext: @escaping (String) -> Void,
        onDismiss: @escaping () -> Void,
        onOpenExternalSurvey: @escaping () -> Void
    ) {
        _state = State(initialValue: SurveyCardState(survey: survey))
        self.onNext = onNext
        self.onDismiss = onDismiss
        self.onOpenExternalSurvey = onOpenExternalSurvey
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ThemeMetrics.padding) {
            header
            answerArea
            actionRow
        }
        .padding(16)
        // The secondary background style, not `Color(uiColor:
        // .secondarySystemBackground)`: on the map's glass sheet it lets the
        // glass through, as the UIKit card did, where the colour is opaque.
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: Self.cardRadius, style: .continuous))
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            let side = min(tileSize, Self.maxTileSize)
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Self.accent)
                .frame(width: side, height: side)
                .overlay {
                    Image(systemName: "questionmark.bubble")
                        .font(.system(size: min(tileGlyphSize, Self.maxTileGlyphSize), weight: .semibold))
                        .foregroundStyle(.white)
                }
                // Decorative: the question beside it says what the card is.
                .accessibilityHidden(true)

            Text(state.prompt)
                .font(.headline)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Answer

    @ViewBuilder
    private var answerArea: some View {
        switch state.kind {
        case let .choices(options, allowsMultiple, _) where !options.isEmpty:
            VStack(spacing: ThemeMetrics.padding) {
                ForEach(options.indices, id: \.self) { index in
                    optionRow(options[index], index: index, allowsMultiple: allowsMultiple)
                }
            }
        case .text:
            TextField(
                OBALoc("survey_vc.text_placeholder", value: "Enter your answer...", comment: "Placeholder for text answer field"),
                text: $state.text
            )
            .textFieldStyle(.roundedBorder)
            .submitLabel(.done)
        default:
            EmptyView()
        }
    }

    private func optionRow(_ title: String, index: Int, allowsMultiple: Bool) -> some View {
        let isSelected = state.isSelected(index)
        let glyph = switch (allowsMultiple, isSelected) {
        case (false, false): "circle"
        case (false, true): "circle.fill"
        case (true, false): "square"
        case (true, true): "checkmark.square.fill"
        }
        let shape = RoundedRectangle(cornerRadius: Self.optionRadius, style: .continuous)

        return Button {
            state.choose(index)
        } label: {
            HStack(spacing: ThemeMetrics.padding) {
                // The selected trait below says the same thing to VoiceOver.
                Image(systemName: glyph)
                    .imageScale(.large)
                    .foregroundStyle(Self.accent)
                    .frame(height: optionGlyphHeight)
                    .accessibilityHidden(true)
                Text(title)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    // Wraps rather than truncating at large text sizes, where a
                    // List row otherwise offers it too little height.
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.body)
            .padding(.vertical, 12)
            .padding(.horizontal, 14)
            // The page's background, not a grey: the card is grey already.
            .background(isSelected ? Self.brand.opacity(0.12) : Color(uiColor: .systemBackground), in: shape)
            .overlay {
                shape.strokeBorder(isSelected ? Self.brand : Color(uiColor: .separator), lineWidth: 1)
            }
            .contentShape(shape)
        }
        // An explicit style, so in a List row the button takes only its own taps
        // rather than the whole row's.
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - Actions

    /// Dismiss sits beside the main button, trailing. When the two don't fit
    /// on one line, as at the largest text sizes, they stack.
    private var actionRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: ThemeMetrics.compactPadding) {
                Spacer(minLength: 0)
                dismissButton
                primaryButton
            }
            VStack(spacing: ThemeMetrics.compactPadding) {
                primaryButton
                dismissButton
            }
        }
    }

    private var dismissButton: some View {
        Button(action: onDismiss) {
            Text(OBALoc("survey_cell.dismiss_button", value: "Dismiss", comment: "Button to dismiss the survey"))
                // Not `.secondary`, which in a button is relative to the tint.
                .foregroundStyle(Color(uiColor: .secondaryLabel))
                .padding(.vertical, 10)
                .padding(.horizontal, 6)
        }
        .buttonStyle(.borderless)
    }

    @ViewBuilder
    private var primaryButton: some View {
        if case let .external(buttonTitle) = state.kind {
            prominentButton(buttonTitle, action: onOpenExternalSurvey)
        } else {
            prominentButton(OBALoc("survey_cell.next_button", value: "Next", comment: "Button to proceed to next survey question")) {
                if let answer = state.pendingAnswer { onNext(answer) }
            }
            .disabled(!state.isNextEnabled)
        }
    }

    private func prominentButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(ProminentButtonStyle(fill: Self.accent))
    }
}

/// The card's filled button. Disabled, it greys out but keeps its shape, so a
/// Next that's waiting for an answer still reads as a button.
private struct ProminentButtonStyle: ButtonStyle {
    let fill: Color

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isEnabled ? Color.white : Color(uiColor: .tertiaryLabel))
            .padding(.vertical, 10)
            .padding(.horizontal, 20)
            .background(
                isEnabled ? fill : Color(uiColor: .tertiarySystemFill),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

// MARK: - Previews

/// A survey whose only question, the hero, is of `type`.
private func previewSurvey(type: QuestionType, labelText: String, required: Bool = false, options: [String]? = nil) -> Survey {
    Survey(
        id: 1,
        name: "Preview Survey",
        createdAt: Date(),
        updatedAt: Date(),
        showOnMap: false,
        showOnStops: true,
        startDate: nil,
        endDate: nil,
        visibleStopsList: nil,
        visibleRoutesList: nil,
        allowsMultipleResponses: false,
        alwaysVisible: true,
        study: Study(id: 1, name: "Preview Study", description: nil),
        questions: [
            SurveyQuestion(
                id: 1,
                position: 1,
                required: required,
                content: QuestionContent(labelText: labelText, type: type, options: options)
            )
        ]
    )
}

private func previewCard(_ survey: Survey) -> some View {
    SurveyCard(survey: survey, onNext: { _ in }, onDismiss: {}, onOpenExternalSurvey: {})
        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
}

#Preview("Survey cards") {
    List {
        previewCard(previewSurvey(type: .radio, labelText: "How was your trip today?", options: ["Great", "Fine", "Not great"]))
        previewCard(previewSurvey(type: .checkbox, labelText: "What would make your trip better?", options: ["More buses", "Shelters", "Real-time signs", "Lighting"]))
        previewCard(previewSurvey(type: .text, labelText: "What could we do better?", required: true))
        previewCard(previewSurvey(type: .label, labelText: "Share your transit story"))
        previewCard(previewSurvey(type: .externalSurvey, labelText: "Help us plan future service"))
    }
    .listStyle(.plain)
}

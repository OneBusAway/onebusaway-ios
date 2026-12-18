//
//  ServiceAlertDetailView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore
import SwiftUI

/// Native SwiftUI reader for a single `ServiceAlert`.
///
/// Renders sanitized `AttributedString` content with native Dynamic Type,
/// Dark Mode, High Contrast, and VoiceOver link navigation.
struct ServiceAlertDetailView: View {
    let content: ServiceAlertDetailContent
    var onOpenURL: ((URL) -> Void)?
    var onAppearAction: (() -> Void)?

    @Environment(\.openURL) private var systemOpenURL
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    init(
        content: ServiceAlertDetailContent,
        onOpenURL: ((URL) -> Void)? = nil,
        onAppearAction: (() -> Void)? = nil
    ) {
        self.content = content
        self.onOpenURL = onOpenURL
        self.onAppearAction = onAppearAction
    }

    init(
        viewModel: ServiceAlertViewModel,
        onOpenURL: ((URL) -> Void)? = nil
    ) {
        self.content = viewModel.content
        self.onOpenURL = onOpenURL
        self.onAppearAction = { [weak viewModel] in
            viewModel?.viewDidAppear()
        }
    }

    private var linkColor: Color {
        Color(uiColor: ThemeColors.shared.brandAccent)
    }

    private var secondaryTextColor: Color {
        colorSchemeContrast == .increased
            ? Color(uiColor: ThemeColors.shared.label)
            : Color(uiColor: ThemeColors.shared.secondaryLabel)
    }

    private var styledBody: AttributedString? {
        guard var attributed = content.body else { return nil }
        for run in attributed.runs where run.link != nil {
            attributed[run.range].swiftUI.foregroundColor = linkColor
            attributed[run.range].swiftUI.underlineStyle = .single
        }
        return attributed
    }

    private var buttonForegroundColor: Color {
        Color(uiColor: UIColor { traits in
            ThemeColors.shared.brandAccent.resolvedColor(with: traits).contrastingTextColor
        })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerSection

                if let styledBody {
                    Text(styledBody)
                        .font(.body)
                        .foregroundStyle(Color(uiColor: ThemeColors.shared.label))
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let learnMoreURL = content.learnMoreURL {
                    learnMoreButton(for: learnMoreURL)
                }

                ForEach(content.sections) { section in
                    detailSectionView(section)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 20)
        }
        .background(Color(uiColor: ThemeColors.shared.systemBackground))
        .tint(linkColor)
        .environment(\.openURL, OpenURLAction { url in
            handleOpenURL(url)
        })
        .onAppear {
            onAppearAction?()
        }
    }

    @ViewBuilder
    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(content.title)
                .font(.title2.weight(.bold))
                .foregroundStyle(Color(uiColor: ThemeColors.shared.label))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            if !content.createdAtText.isEmpty {
                Text(content.createdAtText)
                    .font(.subheadline)
                    .foregroundStyle(secondaryTextColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func learnMoreButton(for url: URL) -> some View {
        Button {
            _ = handleOpenURL(url)
        } label: {
            HStack(spacing: 8) {
                Text(Strings.learnMore)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                Image(systemName: "arrow.up.right")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .padding(.horizontal, 16)
            .foregroundStyle(buttonForegroundColor)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(linkColor)
            )
            .overlay {
                if colorSchemeContrast == .increased {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color(uiColor: ThemeColors.shared.label), lineWidth: 1.5)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityHint(url.absoluteString)
    }

    @ViewBuilder
    private func detailSectionView(_ section: ServiceAlertDetailSection) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(section.title)
                .font(.headline)
                .foregroundStyle(Color(uiColor: ThemeColors.shared.label))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(section.items.enumerated()), id: \.offset) { index, item in
                    if index > 0 {
                        Divider()
                            .overlay(Color(uiColor: ThemeColors.shared.separator))
                    }
                    Text(item)
                        .font(.body)
                        .foregroundStyle(Color(uiColor: ThemeColors.shared.label))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(uiColor: ThemeColors.shared.secondaryBackgroundColor))
            )
            .overlay {
                if colorSchemeContrast == .increased {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color(uiColor: ThemeColors.shared.label), lineWidth: 1)
                }
            }
        }
    }

    @discardableResult
    private func handleOpenURL(_ url: URL) -> OpenURLAction.Result {
        guard ServiceAlertHTMLSanitizer.isAllowedLinkURL(url) else {
            return .discarded
        }
        if let onOpenURL {
            onOpenURL(url)
        } else {
            systemOpenURL(url)
        }
        return .handled
    }
}

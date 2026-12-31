//
//  SearchListRowView.swift
//  OBAKit
//
//  Created by Mohamed Sliem on 08/03/2026.
//

import SwiftUI
import OBAKitCore

struct SearchListRowView: View {
    let row: SearchListRow
    var onActivate: (() -> Void)?

    private let brandColor = Color(uiColor: ThemeColors.shared.brandTint)

    /// Icon sizes below are design points at the default text size; growth scales
    /// with Dynamic Type and is capped by `effectiveIconScale`.
    @ScaledMetric(relativeTo: .body) private var iconScale: CGFloat = 1
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Caps icon growth at accessibility sizes so icons stay legible without
    /// crowding wrapped text into a narrow column.
    private var effectiveIconScale: CGFloat {
        min(iconScale, 2.0)
    }

    /// Ensures a 44pt tap target floor at accessibility text sizes without inflating
    /// standard single-line `List` rows at default sizes.
    private var accessibilityMinRowHeight: CGFloat? {
        dynamicTypeSize.isAccessibilitySize ? 44 : nil
    }

    init(row: SearchListRow, onActivate: (() -> Void)? = nil) {
        self.row = row
        self.onActivate = onActivate
    }

    var body: some View {
        switch row.kind {
        case .loading:
            loadingRow
        case .noResults:
            statusRow
        case .error:
            errorRow
        case .clearRecents:
            clearRecentsRow
        case .route(let route):
            RouteListRow(route: route, subtitle: row.subtitle) { row.action?() }
        case .quickSearch, .recentStop, .bookmark, .placemark, .searchResult:
            actionRow
        }
    }

    // MARK: - Row Variants

    /// Standard tappable row — stops, bookmarks, placemarks, quick search.
    private var actionRow: some View {
        Button {
            if row.dismissesSearchPresentation {
                onActivate?()
            }
            row.action?()
        } label: {
            HStack(alignment: dynamicTypeSize.isAccessibilitySize ? .top : .center, spacing: 12) {
                leadingIcon
                labelStack()
                Spacer()
                if row.accessory == .disclosureIndicator {
                    Image(systemName: "chevron.forward")
                        .font(.footnote)
                        .fontWeight(.semibold)
                        .foregroundStyle(brandColor)
                        .accessibilityHidden(true) // the button trait already says it acts
                }
            }
            .frame(minHeight: accessibilityMinRowHeight)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(row.accessibilityLabel))
        .accessibilityHint(row.accessibilityHint.map { Text($0) } ?? Text(""))
        .accessibilityAddTraits(.isButton)
    }

    /// Non-interactive status row — no results.
    private var statusRow: some View {
        HStack(spacing: 12) {
            leadingIcon
            labelStack(titleColor: .secondary)
            Spacer()
        }
    }

    /// Tappable error row — tapping retries the failed search.
    private var errorRow: some View {
        Button {
            row.action?()
        } label: {
            HStack(spacing: 16) {
                leadingIcon
                labelStack(
                    spacing: 4,
                    titleFont: .subheadline,
                    subtitleFont: .footnote.bold(),
                    subtitleColor: brandColor
                )

                Spacer()

                if row.action != nil {
                    retryBadge
                }
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 4)
            .frame(minHeight: accessibilityMinRowHeight)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(row.action == nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(row.accessibilityLabel))
        .accessibilityHint(row.accessibilityHint.map { Text($0) } ?? Text(""))
        .accessibilityAddTraits(row.action == nil ? [] : .isButton)
    }

    private var retryBadge: some View {
        Image(systemName: "arrow.clockwise")
            .font(.system(size: 14 * effectiveIconScale, weight: .bold))
            .foregroundStyle(brandColor)
            .padding(8)
            .background(brandColor.opacity(0.1))
            .clipShape(.circle)
            .accessibilityHidden(true)
    }

    /// Animated loading indicator row.
    private var loadingRow: some View {
        HStack(spacing: 12) {
            ProgressView()
                .controlSize(.small)
            if let title = row.title {
                Text(title)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(minHeight: accessibilityMinRowHeight)
    }

    /// Destructive clear recents row.
    private var clearRecentsRow: some View {
        Button(role: .destructive) {
            row.action?()
        } label: {
            HStack(spacing: 12) {
                if let icon = row.icon, case let .system(name) = icon {
                    Image(systemName: name)
                        .accessibilityHidden(true)
                }
                if let title = row.title {
                    Text(title)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(minHeight: accessibilityMinRowHeight)
            .contentShape(.rect)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(row.accessibilityLabel))
        }
    }

    // MARK: - Shared Subviews

    /// Decorative in every row: the title says what the row is, and a stock
    /// SF Symbol name ("mappin", "magnifyingglass") spoken ahead of it is noise.
    private var leadingIcon: some View {
        Group {
            if let icon = row.icon {
                switch row.kind {
                case .placemark:
                    badgedIcon(icon, size: 32, iconInset: 14)
                case .quickSearch, .recentStop, .bookmark, .searchResult:
                    badgedIcon(icon, size: 24, iconInset: 8)
                case .error:
                    plainIcon(icon, size: 20, tint: Color(uiColor: ThemeColors.shared.warningText))
                case .clearRecents, .loading, .noResults, .route:
                    plainIcon(icon)
                }
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func labelStack(
        spacing: CGFloat = 2,
        titleFont: Font = .body,
        titleColor: Color = .primary,
        subtitleFont: Font = .callout,
        subtitleColor: Color = .secondary
    ) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            if let attributed = row.attributedTitle {
                Text(AttributedString(attributed))
                    .foregroundStyle(titleColor)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let title = row.title {
                Text(title)
                    .font(titleFont)
                    .fontWeight(row.kind.isPlacemark ? .semibold : .regular)
                    .foregroundStyle(titleColor)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let subtitle = row.subtitle {
                Text(subtitle)
                    .font(subtitleFont)
                    .foregroundStyle(subtitleColor)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// `iconInset` is how many points smaller the glyph is than its badge.
    @ViewBuilder
    private func badgedIcon(_ icon: SearchListRow.Icon, size: CGFloat, iconInset: CGFloat = 0) -> some View {
        iconImage(icon, size: size, iconInset: iconInset)
            .foregroundStyle(.white)
            .frame(width: size * effectiveIconScale, height: size * effectiveIconScale)
            .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 8))
    }

    /// Plain icon — status rows, loading, and error.
    @ViewBuilder
    private func plainIcon(_ icon: SearchListRow.Icon, size: CGFloat = 16, tint: Color = .secondary) -> some View {
        let frameSize = max(size, 32) * effectiveIconScale
        iconImage(icon, size: size)
            .frame(width: frameSize, height: frameSize)
            .foregroundStyle(tint)
    }

    /// Resolves Icon enum to a SwiftUI Image.
    @ViewBuilder
    private func iconImage(_ icon: SearchListRow.Icon, size: CGFloat, iconInset: CGFloat = 0) -> some View {
        switch icon {
        case .system(let name):
            Image(systemName: name)
                .font(.system(size: (size - iconInset) * effectiveIconScale, weight: .medium))
        case .uiImage(let image):
            Image(uiImage: image)
                .resizable()
                .frame(width: (size - iconInset) * effectiveIconScale, height: (size - iconInset) * effectiveIconScale)
                .scaledToFit()
        }
    }
}

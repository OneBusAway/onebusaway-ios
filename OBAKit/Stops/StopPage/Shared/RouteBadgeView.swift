//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// Rounded-square route identity badge — the only place route color appears in
/// the departure list rows; the trip panel separately uses it for the vehicle
/// glyph and approach timeline. The stop-page-rethink spec's §4.3 still holds:
/// route color never tints countdowns or adherence text.
///
/// Text color and fill are decided by `RouteBadgeStyle` (WCAG-aware; see
/// docs/superpowers/specs/2026-07-20-stop-ui-accessibility-design.md).
struct RouteBadgeView: View {
    let routeShortName: String
    let routeColor: Color
    var routeTextColor: Color?
    var size: CGFloat = 44
    /// When true (Settings > Accessibility > "Reduce colors on stop page"),
    /// route color shrinks to a thin vertical bar and the route number uses
    /// the standard label color — same information, minimal color area.
    var reducedColors: Bool = false

    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    @ScaledMetric(relativeTo: .body) private var barWidth: CGFloat = 5
    @Environment(\.colorSchemeContrast) private var contrast

    private var resolvedTextColor: Color {
        RouteBadgeStyle.textColor(routeColor: routeColor, routeTextColor: routeTextColor, contrast: contrast)
    }

    private var backgroundStyle: AnyShapeStyle {
        RouteBadgeStyle.backgroundStyle(routeColor: routeColor, contrast: contrast)
    }

    private var borderColor: Color? {
        RouteBadgeStyle.borderColor(routeColor: routeColor, contrast: contrast)
    }

    /// How a route's name is set inside the square.
    ///
    /// Most routes are a number or a short code, on one line. A few have only a
    /// name ("First Hill Streetcar"), which one line shrank to about 6 points
    /// and still cut short. A name sets on up to three lines instead, in a
    /// narrow width, at the smallest size the platform calls legible.
    struct TextLayout: Equatable {
        let pointSize: CGFloat
        let lineLimit: Int
        let width: Font.Width
        let minimumScaleFactor: CGFloat

        /// The longest name that still sets on one line at the code size, such
        /// as "C Line".
        static let longestCode = 6

        /// The platform's floor for legible text.
        static let namePointSize: CGFloat = 11
        /// A line of a name at that size, set tight.
        static let nameLineHeight: CGFloat = 12

        /// - Parameter side: The badge's side at the default text size. A
        ///   smaller badge has room for fewer lines of a name.
        init(for name: String, side: CGFloat = 44) {
            switch name.count {
            case ...2:
                self.init(pointSize: 18, lineLimit: 1, width: .standard, minimumScaleFactor: 0.6)
            case ...Self.longestCode:
                self.init(pointSize: 13, lineLimit: 1, width: .standard, minimumScaleFactor: 0.6)
            default:
                let lines = min(3, max(1, Int((side - 4) / Self.nameLineHeight)))
                self.init(pointSize: Self.namePointSize, lineLimit: lines, width: .compressed, minimumScaleFactor: 1)
            }
        }

        private init(pointSize: CGFloat, lineLimit: Int, width: Font.Width, minimumScaleFactor: CGFloat) {
            self.pointSize = pointSize
            self.lineLimit = lineLimit
            self.width = width
            self.minimumScaleFactor = minimumScaleFactor
        }
    }

    private var textLayout: TextLayout { TextLayout(for: routeShortName, side: size) }

    /// A point size times `scale` rather than a text style: the number has to
    /// keep its proportion to the square, which scales by `scale` too. A text
    /// style follows its own curve, and would outgrow the square or shrink
    /// inside it as the text size changes.
    private var badgeFont: Font {
        .system(size: textLayout.pointSize * scale, weight: textLayout.lineLimit > 1 ? .bold : .heavy).width(textLayout.width)
    }

    /// The name as the badge sets it: one line for a code, and for a name, as
    /// many as it needs up to three, centred and set tight.
    private var badgeText: some View {
        Text(routeShortName)
            .font(badgeFont)
            .monospacedDigit()
            .multilineTextAlignment(.center)
            .lineSpacing(-1)
            .minimumScaleFactor(textLayout.minimumScaleFactor)
            .lineLimit(textLayout.lineLimit)
            .padding(.horizontal, textLayout.lineLimit > 1 ? scale : 0)
    }

    var body: some View {
        Group {
            if reducedColors {
                reducedBody
            } else {
                standardBody
            }
        }
        .frame(width: size * scale, height: size * scale)
        .accessibilityHidden(true) // route name is in the row's combined label
    }

    private var standardBody: some View {
        let shape = RoundedRectangle(cornerRadius: size * scale * 0.28, style: .continuous)
        return badgeText
            .foregroundStyle(resolvedTextColor)
            .frame(width: size * scale, height: size * scale)
            .background(backgroundStyle, in: shape)
            .overlay {
                if let borderColor {
                    shape.strokeBorder(borderColor, lineWidth: RouteBadgeStyle.borderWidth(for: contrast))
                }
            }
    }

    /// Same frame as the standard badge so departure rows keep their column
    /// alignment when the setting flips. The thin color bar is drawn as a
    /// leading overlay offset into the row's leading gap (negative leading), so
    /// the route name keeps the full badge width instead of being squeezed by
    /// the bar + spacing — otherwise `minimumScaleFactor` shrinks it to an
    /// illegible size for names like "C Line".
    private var reducedBody: some View {
        // Both `.overlay(alignment: .leading)` and `.offset(x:)` mirror under RTL,
        // so a negative x offset always shifts outward past the leading edge.
        badgeText
            .foregroundStyle(.primary)
            .frame(width: size * scale, height: size * scale, alignment: .leading)
            .overlay(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(routeColor)
                    .frame(width: barWidth, height: size * scale)
                    .offset(x: -(barWidth + 6 * scale))
            }
    }
}

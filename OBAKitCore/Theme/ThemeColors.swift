//
//  ThemeColors.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import UIKit

// Every stored property is an immutable UIColor (Sendable); @unchecked only because NSObject is not Sendable.
public final class ThemeColors: NSObject, @unchecked Sendable {

    /// Primary theme color/brand color.
    public let brand: UIColor

    /// The darker brand shade for links, focus and primary buttons (`#486621`,
    /// `#5B802A` in dark mode, unless the app bundle names a `brandAccent` colour).
    public let brandAccent: UIColor

    /// The docked bar's background when the rider is outside every zone.
    public let onDemandOutside: UIColor

    /// The weight of "Open" in on-demand status lines.
    public let onDemandOpenGreen: UIColor

    /// Light text color, used on dark backgrounds.
    public let lightText: UIColor

    /// A gray text color, used on light backgrounds for de-emphasized text.
    public let secondaryLabel: UIColor

    /// Map annotation view stroke color.
    public let stopAnnotationStrokeColor: UIColor

    /// Map annotation view fill color
    public let stopAnnotationFillColor: UIColor

    /// The fill color for a directional arrow on a map annotation.
    public let stopArrowFillColor: UIColor

    /// The color used to represent early departures.
    public let departureEarly: UIColor

    /// Solid early-departure red fill that carries white text on departure badges
    /// (clears WCAG AA in normal appearances and AAA in high-contrast modes).
    public let departureEarlyBackground: UIColor

    /// The color used to represent late departures.
    public let departureLate: UIColor

    /// Solid late-departure blue fill that carries white text on departure badges
    /// (clears WCAG AA in normal appearances and AAA in high-contrast modes).
    public let departureLateBackground: UIColor

    /// The color used to represent on-time departures.
    public let departureOnTime: UIColor

    /// Solid on-time green fill that carries white text on departure badges
    /// (clears WCAG AA in normal appearances and AAA in high-contrast modes).
    public let departureOnTimeBackground: UIColor

    /// Solid on-time green for a fill that carries white text or a white glyph
    /// (the walk chip, a set alarm, the Live Activity button).
    ///
    /// `departureOnTime` can't do that job: in dark mode it is `systemGreen`,
    /// tuned to be read *as* text on a dark background, and white on it is
    /// 2.0:1. This token is darker in dark mode so white clears WCAG AA in
    /// both appearances (light 6.1:1, dark 5.4:1).
    public let departureOnTimeFill: UIColor

    /// The color used to represent departures with an unknown status. (i.e. We don't know if they are early/late/on-time.)
    public let departureUnknown: UIColor

    /// The background color used to represent unknown departures on smaller user interfaces like a Today View extension.
    public let departureUnknownBackground: UIColor

    /// The color used to highlight changing properties in the UI.
    public let propertyChanged: UIColor

    /// The background color of a grouped table.
    public let groupedTableBackground: UIColor

    /// The background color of a row in a grouped table.
    public let groupedTableRowBackground: UIColor

    /// The system background color. Works with Dark Mode in iOS 13 and above.
    public let systemBackground: UIColor

    /// A gray color; useful for de-emphasized UI elements.
    public let gray: UIColor

    public let label: UIColor

    public let separator: UIColor

    public let highlightedBackgroundColor: UIColor

    public let secondaryBackgroundColor: UIColor

    public let systemFill: UIColor

    public let errorColor: UIColor

    /// Orange for warning *text and glyphs* on the page background (service
    /// alerts, a stale Live Activity). `systemOrange` reads well on dark, but
    /// on white it is 2.2:1; light mode gets a burnt orange at 5.3:1 instead.
    public let warningText: UIColor

    public let green: UIColor

    public let blue: UIColor

    public static let shared = ThemeColors()

    public override convenience init() {
        self.init(bundle: Bundle.main)
    }

    public convenience init(bundle: Bundle) {
        self.init(brand: Palette.brand(in: bundle), brandAccent: Palette.brandAccent(in: bundle), palette: .platformDefault)
    }

    #if !os(watchOS)
    // watchOS has neither `UITraitCollection` nor `UIColor(named:in:compatibleWith:)`.
    // This and `Palette.system` below are the only platform conditionals in the
    // theme; keep it that way.
    public convenience init(bundle: Bundle, traitCollection: UITraitCollection?) {
        self.init(
            brand: UIColor(named: "brand", in: bundle, compatibleWith: traitCollection),
            brandAccent: UIColor(named: "brandAccent", in: bundle, compatibleWith: traitCollection),
            palette: .system
        )
    }
    #endif

    private init(brand: UIColor?, brandAccent: UIColor?, palette: Palette) {
        self.brand = brand ?? UIColor(red: 0.471, green: 0.667, blue: 0.212, alpha: 1.0)  // fallback for swiftui previews
        self.brandAccent = brandAccent ?? palette.brandAccent
        onDemandOutside = UIColor(red: 0x63 / 255.0, green: 0x63 / 255.0, blue: 0x66 / 255.0, alpha: 1.0)
        onDemandOpenGreen = UIColor(red: 0x24 / 255.0, green: 0x8a / 255.0, blue: 0x3d / 255.0, alpha: 1.0)

        departureEarly = palette.earlyText
        departureEarlyBackground = palette.earlyFill

        departureOnTime = palette.onTime
        departureOnTimeBackground = palette.onTimeFill
        departureOnTimeFill = palette.onTimeFill

        departureUnknown = palette.label
        departureUnknownBackground = palette.gray

        departureLate = palette.lateText
        departureLateBackground = palette.lateFill

        gray = palette.gray
        green = palette.green
        blue = palette.blue
        groupedTableBackground = palette.groupedBackground
        groupedTableRowBackground = .white
        systemBackground = palette.background
        label = palette.label
        secondaryLabel = palette.secondaryLabel
        separator = palette.separator
        highlightedBackgroundColor = palette.fill
        secondaryBackgroundColor = palette.secondaryBackground
        propertyChanged = palette.yellow

        stopAnnotationFillColor = palette.gray6
        stopAnnotationStrokeColor = .darkGray
        stopArrowFillColor = palette.red
        systemFill = palette.fill
        lightText = .white
        errorColor = palette.red
        warningText = palette.warningText
    }

    /// The system-provided colors the theme is built from.
    ///
    /// iOS uses the semantic, light/dark-adaptive `UIColor`s. watchOS's
    /// `UIColor` has none of them, so the watch gets fixed values — Apple's
    /// published dark-appearance values, since a watch face is always dark.
    struct Palette {
        let red: UIColor
        let blue: UIColor
        let green: UIColor
        let onTime: UIColor
        let onTimeFill: UIColor
        let earlyFill: UIColor
        let lateFill: UIColor
        /// Early and late as text. Separate from `red` and `blue`, which also
        /// draw errors and icons, because systemRed and systemBlue fall short of
        /// 4.5:1 as small text on light backgrounds.
        let earlyText: UIColor
        let lateText: UIColor
        let gray: UIColor
        let yellow: UIColor
        let warningText: UIColor
        let label: UIColor
        let secondaryLabel: UIColor
        let separator: UIColor
        let fill: UIColor
        let background: UIColor
        let secondaryBackground: UIColor
        let groupedBackground: UIColor
        let gray6: UIColor
        let brandAccent: UIColor

        static let lightBrandAccent = UIColor(red: 0x48 / 255.0, green: 0x66 / 255.0, blue: 0x21 / 255.0, alpha: 1.0)
        /// Lighter, so accent text keeps 4.5:1 on a black card; still dark
        /// enough that a pill's white label keeps 4.5:1 on it.
        static let darkBrandAccent = UIColor(red: 0x5b / 255.0, green: 0x80 / 255.0, blue: 0x2a / 255.0, alpha: 1.0)

        /// Defined on every platform — not just watchOS — so the iOS-hosted
        /// test suite can check it.
        static let watch = Palette(
            red: UIColor(red: 1.000, green: 0.271, blue: 0.227, alpha: 1),
            blue: UIColor(red: 0.039, green: 0.518, blue: 1.000, alpha: 1),
            green: UIColor(red: 0.188, green: 0.820, blue: 0.345, alpha: 1),
            onTime: UIColor(red: 0.188, green: 0.820, blue: 0.345, alpha: 1),
            // Same values as the iOS dark appearance: a watch face is always dark.
            onTimeFill: UIColor(red: 0.122, green: 0.478, blue: 0.208, alpha: 1),
            earlyFill: UIColor(red: 0xC4 / 255.0, green: 0x2B / 255.0, blue: 0x23 / 255.0, alpha: 1),
            lateFill: UIColor(red: 0x0B / 255.0, green: 0x65 / 255.0, blue: 0xC2 / 255.0, alpha: 1),
            earlyText: UIColor(red: 1.000, green: 0.271, blue: 0.227, alpha: 1),
            lateText: UIColor(red: 0.039, green: 0.518, blue: 1.000, alpha: 1),
            gray: UIColor(red: 0.557, green: 0.557, blue: 0.576, alpha: 1),
            yellow: UIColor(red: 1.000, green: 0.839, blue: 0.039, alpha: 1),
            // systemOrange's dark value: 10:1 on black.
            warningText: UIColor(red: 1.000, green: 0.624, blue: 0.039, alpha: 1),
            label: .white,
            secondaryLabel: UIColor(red: 0.922, green: 0.922, blue: 0.961, alpha: 0.6),
            separator: UIColor(red: 0.329, green: 0.329, blue: 0.345, alpha: 0.6),
            fill: UIColor(red: 0.471, green: 0.471, blue: 0.502, alpha: 0.36),
            background: .black,
            secondaryBackground: UIColor(red: 0.110, green: 0.110, blue: 0.118, alpha: 1),
            groupedBackground: .black,
            gray6: UIColor(red: 0.110, green: 0.110, blue: 0.118, alpha: 1),
            brandAccent: darkBrandAccent
        )

        #if os(watchOS)
        static let platformDefault = watch

        static func brand(in bundle: Bundle) -> UIColor? {
            // watchOS can only look a named color up in the main bundle.
            UIColor(named: "brand")
        }

        static func brandAccent(in bundle: Bundle) -> UIColor? {
            UIColor(named: "brandAccent")
        }
        #else
        static let platformDefault = system

        static func brand(in bundle: Bundle) -> UIColor? {
            UIColor(named: "brand", in: bundle, compatibleWith: nil)
        }

        static func brandAccent(in bundle: Bundle) -> UIColor? {
            UIColor(named: "brandAccent", in: bundle, compatibleWith: nil)
        }

        // High-contrast (HC) variants achieve WCAG AAA ≥7:1 on the system background.
        // Light HC: #A00000 is 8.43:1 on white. Dark HC: #FF7070 is 7.80:1 on black.
        static let highContrastAwareRed = UIColor { traitCollection in
            if traitCollection.accessibilityContrast == .high {
                return traitCollection.userInterfaceStyle == .dark
                    ? UIColor(red: 1.000, green: 0.439, blue: 0.439, alpha: 1.00) // #FF7070, 7.80:1 on black
                    : UIColor(red: 0.627, green: 0.000, blue: 0.000, alpha: 1.00) // #A00000, 8.43:1 on white
            }
            return .systemRed
        }

        // HC light: #0040CC is 8.06:1 on white. HC dark: #409CFF is 7.42:1 on black.
        static let highContrastAwareBlue = UIColor { traitCollection in
            if traitCollection.accessibilityContrast == .high {
                return traitCollection.userInterfaceStyle == .dark
                    ? UIColor(red: 0.251, green: 0.612, blue: 1.000, alpha: 1.00) // #409CFF, 7.42:1 on black
                    : UIColor(red: 0.000, green: 0.251, blue: 0.800, alpha: 1.00) // #0040CC, 8.06:1 on white
            }
            return .systemBlue
        }

        static let system = Palette(
            red: highContrastAwareRed,
            blue: highContrastAwareBlue,
            green: .systemGreen,
            // Hex #007300 (red: 0.00, green: 0.45, blue: 0.00) has a 6.1:1 contrast ratio against white in
            // light mode, clearing the WCAG AA minimum of 4.5:1 for normal-size text.
            // UIColor.systemGreen is better visibility for small text in dark mode.
            // See #506, #508, and #599 for user feedback.
            // HC light: #005C00 is 8.29:1 on white. HC dark: #5AE87A is 13.26:1 on black.
            onTime: UIColor { traitCollection in
                if traitCollection.accessibilityContrast == .high {
                    return traitCollection.userInterfaceStyle == .dark
                        ? UIColor(red: 0.353, green: 0.910, blue: 0.478, alpha: 1.00) // #5AE87A, 13.26:1 on black
                        : UIColor(red: 0.000, green: 0.361, blue: 0.000, alpha: 1.00) // #005C00, 8.29:1 on white
                }
                if traitCollection.userInterfaceStyle == .dark {
                    return UIColor.systemGreen
                } else {
                    return UIColor(red: 0.00, green: 0.45, blue: 0.00, alpha: 1.00)
                }
            },
            // Light: the same #007300 as `onTime` (white on it is 6.1:1). Dark:
            // #1F7A35 — white on it is 5.4:1, where white on systemGreen is 2.0:1.
            // HC light: #005C00 (8.29:1 under white). HC dark: #145E28 (7.88:1 under white).
            onTimeFill: UIColor { traitCollection in
                if traitCollection.accessibilityContrast == .high {
                    return traitCollection.userInterfaceStyle == .dark
                        ? UIColor(red: 0.078, green: 0.369, blue: 0.157, alpha: 1.00) // #145E28, 7.88:1 under white
                        : UIColor(red: 0.000, green: 0.361, blue: 0.000, alpha: 1.00) // #005C00, 8.29:1 under white
                }
                if traitCollection.userInterfaceStyle == .dark {
                    return UIColor(red: 0.122, green: 0.478, blue: 0.208, alpha: 1.00)
                } else {
                    return UIColor(red: 0.00, green: 0.45, blue: 0.00, alpha: 1.00)
                }
            },
            // Light: #C92A22 (5.47:1 under white). Dark: #C42B23 (5.65:1 under white).
            // HC light: #A00000 (8.42:1 under white). HC dark: #A01914 (7.94:1 under white).
            earlyFill: UIColor { traitCollection in
                if traitCollection.accessibilityContrast == .high {
                    return traitCollection.userInterfaceStyle == .dark
                        ? UIColor(red: 0xA0 / 255.0, green: 0x19 / 255.0, blue: 0x14 / 255.0, alpha: 1.00) // #A01914, 7.94:1 under white
                        : UIColor(red: 0xA0 / 255.0, green: 0x00 / 255.0, blue: 0x00 / 255.0, alpha: 1.00) // #A00000, 8.42:1 under white
                }
                if traitCollection.userInterfaceStyle == .dark {
                    return UIColor(red: 0xC4 / 255.0, green: 0x2B / 255.0, blue: 0x23 / 255.0, alpha: 1.00) // #C42B23, 5.65:1 under white
                } else {
                    return UIColor(red: 0xC9 / 255.0, green: 0x2A / 255.0, blue: 0x22 / 255.0, alpha: 1.00) // #C92A22, 5.47:1 under white
                }
            },
            // Light: #0066CC (5.57:1 under white). Dark: #0B65C2 (5.75:1 under white).
            // HC light: #0040CC (8.06:1 under white). HC dark: #0047B3 (8.23:1 under white).
            lateFill: UIColor { traitCollection in
                if traitCollection.accessibilityContrast == .high {
                    return traitCollection.userInterfaceStyle == .dark
                        ? UIColor(red: 0x00 / 255.0, green: 0x47 / 255.0, blue: 0xB3 / 255.0, alpha: 1.00) // #0047B3, 8.23:1 under white
                        : UIColor(red: 0x00 / 255.0, green: 0x40 / 255.0, blue: 0xCC / 255.0, alpha: 1.00) // #0040CC, 8.06:1 under white
                }
                if traitCollection.userInterfaceStyle == .dark {
                    return UIColor(red: 0x0B / 255.0, green: 0x65 / 255.0, blue: 0xC2 / 255.0, alpha: 1.00) // #0B65C2, 5.75:1 under white
                } else {
                    return UIColor(red: 0x00 / 255.0, green: 0x66 / 255.0, blue: 0xCC / 255.0, alpha: 1.00) // #0066CC, 5.57:1 under white
                }
            },
            // Light: systemRed is 3.55:1 on white and 3.2:1 on grouped grey, so
            // light mode uses the `earlyFill` shade, #C92A22: 5.47:1 on white,
            // 4.9:1 on #F2F2F7. Dark: systemRed (#FF453A) is 6.2:1 on black and
            // 5.0:1 on #1C1C1E. High contrast keeps the `red` values.
            earlyText: UIColor { traitCollection in
                if traitCollection.accessibilityContrast != .high, traitCollection.userInterfaceStyle != .dark {
                    return UIColor(red: 0xC9 / 255.0, green: 0x2A / 255.0, blue: 0x22 / 255.0, alpha: 1.00) // #C92A22
                }
                return Self.highContrastAwareRed.resolvedColor(with: traitCollection)
            },
            // Light: systemBlue is 4.0:1 on white and 3.6:1 on grouped grey, so
            // light mode uses the `lateFill` shade, #0066CC: 5.57:1 on white,
            // 5.0:1 on #F2F2F7. Dark: systemBlue (#0A84FF) is 5.4:1 on black and
            // 4.7:1 on #1C1C1E. High contrast keeps the `blue` values.
            lateText: UIColor { traitCollection in
                if traitCollection.accessibilityContrast != .high, traitCollection.userInterfaceStyle != .dark {
                    return UIColor(red: 0x00 / 255.0, green: 0x66 / 255.0, blue: 0xCC / 255.0, alpha: 1.00) // #0066CC
                }
                return Self.highContrastAwareBlue.resolvedColor(with: traitCollection)
            },
            gray: .systemGray,
            yellow: .systemYellow,
            // Light: #C93400, 5.3:1 on white. Dark: systemOrange, 10:1 on black.
            // HC light: #8B2000 is 9.12:1 on white. HC dark: #FFAD70 is 11.45:1 on black.
            warningText: UIColor { traitCollection in
                if traitCollection.accessibilityContrast == .high {
                    return traitCollection.userInterfaceStyle == .dark
                        ? UIColor(red: 1.000, green: 0.678, blue: 0.439, alpha: 1.00) // #FFAD70, 11.45:1 on black
                        : UIColor(red: 0.545, green: 0.125, blue: 0.000, alpha: 1.00) // #8B2000, 9.12:1 on white
                }
                if traitCollection.userInterfaceStyle == .dark {
                    return UIColor.systemOrange
                } else {
                    return UIColor(red: 0.788, green: 0.204, blue: 0.000, alpha: 1.00)
                }
            },
            label: .label,
            secondaryLabel: .secondaryLabel,
            separator: .separator,
            fill: .systemFill,
            background: .systemBackground,
            secondaryBackground: .secondarySystemBackground,
            groupedBackground: .systemGroupedBackground,
            gray6: .systemGray6,
            // HC light: #374D19 is 9.38:1 on white and under white labels.
            // HC dark keeps darkBrandAccent (#5B802A): brandAccent serves as both
            // fill behind white labels (4.60:1) and card text (4.57:1 on black), and
            // lightening it for black cards would drop white labels below 4.5:1.
            brandAccent: UIColor { traitCollection in
                if traitCollection.accessibilityContrast == .high, traitCollection.userInterfaceStyle != .dark {
                    return UIColor(red: 0.216, green: 0.302, blue: 0.098, alpha: 1.00) // #374D19, 9.38:1 on white
                }
                return traitCollection.userInterfaceStyle == .dark ? darkBrandAccent : lightBrandAccent
            }
        )
        #endif
    }

    // MARK: - Adaptive Sheet & Overlay Surface Tokens

    /// Returns a high-legibility background surface color honoring Reduce Transparency
    /// and Increase Contrast across light and dark appearances while keeping grouped
    /// sheet backgrounds distinct from their white/elevated rows.
    public func adaptiveSurfaceFill(
        isDark: Bool,
        increaseContrast: Bool,
        reduceTransparency: Bool,
        isGrouped: Bool = true
    ) -> UIColor {
        if isGrouped {
            if reduceTransparency || increaseContrast {
                // Keep grouped sheet chrome distinct from secondarySystemGroupedBackground rows
                // (#FFFFFF in light mode, #1C1C1E/#2C2C2E in dark mode).
                return isDark
                    ? .black
                    : UIColor(red: 0xE5 / 255.0, green: 0xE5 / 255.0, blue: 0xEA / 255.0, alpha: 1.0)
            }
            return groupedTableBackground
        }
        if reduceTransparency || increaseContrast {
            return isDark ? .black : .white
        }
        return systemBackground
    }

    /// Returns a crisp hairline separator/border color ensuring card/sheet boundaries
    /// stay distinguishable against satellite or dense map tiles under Increase Contrast.
    public func adaptiveSurfaceBorderColor(
        isDark: Bool,
        increaseContrast: Bool,
        reduceTransparency: Bool
    ) -> UIColor {
        if increaseContrast {
            return isDark
                ? UIColor.white.withAlphaComponent(0.65)
                : UIColor.black.withAlphaComponent(0.45)
        }
        let alpha: CGFloat = reduceTransparency ? 0.30 : 0.14
        return isDark
            ? UIColor.white.withAlphaComponent(alpha)
            : UIColor.black.withAlphaComponent(alpha)
    }
}

//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// The "{n}m" countdown with its real-time glyph. Color encodes adherence
/// status, never route (§4.3).
struct CountdownView: View {
    let minutes: Int
    let isRealTime: Bool
    let color: Color
    /// true = card-header size (grouped card / chrono row), false = compact.
    var emphasized: Bool = true
    /// "Arrives" / "Departs" under the minutes. Nil on surfaces that are
    /// already one-sided (trip card = arriving, bookmark = departing).
    var caption: String?
    /// When set, a live departure also shows its early, late or on-time glyph
    /// while Differentiate Without Color is on, as the stop page's chips do
    /// (`StatusGlyphLabel`). Without it the minutes' colour is the only sign.
    /// A scheduled time needs none: `RealtimeGlyph` already draws its clock.
    var status: DepartureStatus?

    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    var body: some View {
        VStack(spacing: 1) {
            HStack(alignment: .top, spacing: 2) {
                if differentiateWithoutColor, let status, status.isRealTime {
                    Image(systemName: status.glyphName)
                        .font(emphasized ? .system(.footnote, weight: .bold) : .system(.caption2, weight: .bold))
                        .foregroundStyle(color)
                        .padding(.top, emphasized ? 6 : 3)
                }
                Text(minutes == 0 ? Formatters.isolateRTLString(OBALoc("stop_page.countdown.now", value: "NOW", comment: "Shown in place of the minutes countdown when the vehicle is departing now"), locale: .autoupdatingCurrent) : Formatters.shortMinutesText(minutes))
                    .font(emphasized ? .system(.title2, design: .rounded, weight: .heavy) : .system(.callout, design: .rounded, weight: .heavy))
                    .monospacedDigit()
                    .foregroundStyle(color)
                RealtimeGlyph(isRealTime: isRealTime, color: color, size: emphasized ? 11 : 9)
                    .padding(.top, 1)
            }
            if let caption {
                Text(caption)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(color)
            }
        }
        // Hidden outright rather than an empty `children: .ignore` element:
        // every consumer (departure rows, grouped cards) speaks the countdown
        // in its own combined label, and a label-less element would otherwise
        // be a silent VoiceOver stop wherever an ancestor doesn't swallow it.
        .accessibilityHidden(true)
    }
}

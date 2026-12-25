//
//  WidgetCountdownText.swift
//  OBAWidget
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore
import SwiftUI
import WidgetKit

/// A departure's countdown in its schedule status color. It ticks while the
/// screen is lit; dimmed, or in its final minute, it reads as it did at the
/// entry's date, which the timeline keeps current.
struct WidgetCountdownText: View {
    let departure: SmallBookmarkWidgetContent.Departure
    let font: Font
    let formatters: Formatters

    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.widgetRenderingMode) private var widgetRenderingMode

    var body: some View {
        if isLuminanceReduced || departure.isDue {
            Text(verbatim: departure.countdownText)
                .font(font)
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
        } else {
            TickingCountdownText(departure: departure.date, font: font, color: color)
                .minimumScaleFactor(0.75)
        }
    }

    private var color: Color {
        Self.color(for: departure, renderingMode: widgetRenderingMode, formatters: formatters)
    }

    /// The schedule status color in full color. Tinted, accented and vibrant
    /// modes replace colors anyway, and gray on them would only read as dimmed.
    static func color(
        for departure: SmallBookmarkWidgetContent.Departure,
        renderingMode: WidgetRenderingMode,
        formatters: Formatters
    ) -> Color {
        guard renderingMode == .fullColor else { return .primary }
        return Color(formatters.colorForScheduleStatus(departure.scheduleStatus))
    }
}

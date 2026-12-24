//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI

/// The "{n}m" countdown with its real-time glyph. Public so the widget extension can use it.
public struct CountdownView: View {
    /// What the number shows.
    public enum Countdown: Equatable, Sendable {
        /// A fixed count, redrawn by the caller. Stop-page rows pass this.
        case minutes(Int)
        /// A departure the number ticks toward on its own.
        case departure(Date)
    }

    public let countdown: Countdown
    public let isRealTime: Bool
    public let color: Color
    /// `true` = card-header size, `false` = compact.
    public var emphasized: Bool = true
    /// Drawn on the Lock Screen, which can't tick our own `8m` style (#1583):
    /// there `TickingCountdownText` ticks it with Apple's format style instead.
    /// Only a `.departure` countdown ticks, so only it reads this.
    public var isLiveActivity: Bool = false

    public init(minutes: Int, isRealTime: Bool, color: Color, emphasized: Bool = true) {
        self.countdown = .minutes(minutes)
        self.isRealTime = isRealTime
        self.color = color
        self.emphasized = emphasized
    }

    public init(departure: Date, isRealTime: Bool, color: Color, emphasized: Bool = true, isLiveActivity: Bool = false) {
        self.countdown = .departure(departure)
        self.isRealTime = isRealTime
        self.color = color
        self.emphasized = emphasized
        self.isLiveActivity = isLiveActivity
    }

    public var body: some View {
        HStack(alignment: .top, spacing: 2) {
            countdownLabel
                .font(emphasized ? .system(.title2, design: .rounded, weight: .heavy) : .system(.callout, design: .rounded, weight: .heavy))
                .monospacedDigit()
                .foregroundStyle(color)
            RealtimeGlyph(isRealTime: isRealTime, color: color, size: emphasized ? 11 : 9)
                .padding(.top, 1)
        }
        .accessibilityHidden(true)
    }

    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    @ViewBuilder
    private var countdownLabel: some View {
        switch countdown {
        case .departure(let departure) where isLiveActivity:
            TickingCountdownText(
                departure: departure,
                font: emphasized ? .system(.title2, design: .rounded, weight: .heavy) : .system(.callout, design: .rounded, weight: .heavy),
                color: color
            )
        case .departure(let departure):
            let style = TripCountdownFormatStyle(departure: departure)
            // Reduced luminance redacts a custom style's digits to dashes, so
            // the dim watch face shows a static snapshot instead.
            if isLuminanceReduced {
                Text(style.format(Date()))
            } else {
                Text(.currentDate, format: style)
            }
        case .minutes(let minutes):
            let now = OBALoc("stop_page.countdown.now", value: "NOW", comment: "Shown in place of the minutes countdown when the vehicle is departing now")
            Text(minutes == 0 ? Formatters.isolateRTLString(now, locale: .autoupdatingCurrent) : Formatters.shortMinutesText(minutes))
        }
    }
}

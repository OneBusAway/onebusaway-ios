//
//  ScheduleDateLabel.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

enum ScheduleDateLabel {
    /// GTFS times can fall after midnight on the chosen service date.
    /// Keep the usual clock-only label unless the displayed date differs.
    static func outsideDay(_ time: Date, selectedDate: Date, timeZone: TimeZone, locale: Locale) -> String? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard !calendar.isDate(time, inSameDayAs: selectedDate) else { return nil }

        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone)
            .month(.abbreviated)
            .day()
        let crossesYear = calendar.component(.year, from: time) != calendar.component(.year, from: selectedDate)
        return time.formatted(crossesYear ? style.year() : style)
    }
}

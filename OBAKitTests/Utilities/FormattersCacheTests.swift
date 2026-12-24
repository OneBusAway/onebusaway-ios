//
//  FormattersCacheTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Synchronization
import Testing
@testable import OBAKitCore

@Suite(.serialized)
struct FormattersCacheTests {

    @Test func `Formatters updates timeZone on cached formatters and posts notification`() {
        let formatters = Formatters(
            locale: Locale(identifier: "en_US"),
            calendar: Calendar(identifier: .gregorian),
            themeColors: ThemeColors.shared
        )

        let notificationCount = Mutex(0)
        let observer = NotificationCenter.default.addObserver(
            forName: .formattersTimeZoneDidChange,
            object: formatters,
            queue: nil
        ) { _ in
            notificationCount.withLock { $0 += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        let chicago = TimeZone(identifier: "America/Chicago")!
        formatters.timeZone = chicago
        formatters.timeZone = chicago

        #expect(formatters.timeFormatter.timeZone == chicago)
        #expect(formatters.shortDateTimeFormatter.timeZone == chicago)
        #expect(formatters.dateIntervalFormatter.timeZone == chicago)
        #expect(notificationCount.withLock { $0 } == 1)

        // Reuse check across repeated formatting calls.
        let date = Date(timeIntervalSinceReferenceDate: 700_000_000)
        #expect(formatters.formattedClockTime(date, deviceTimeZone: chicago) == formatters.timeFormatter.string(from: date))
    }
}

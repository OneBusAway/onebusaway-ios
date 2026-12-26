//
//  AgencyAlertTimingFilterTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKit
import OBAKitCore

struct AgencyAlertTimingFilterTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func `Upcoming becomes current at the start and stops being current at the end`() throws {
        let start = now.addingTimeInterval(60)
        let end = now.addingTimeInterval(120)
        let alert = try makeAlert(periods: [period(start: start, end: end)])

        #expect(AgencyAlertTimingFilter.upcoming.includes(alert, at: now))
        #expect(!AgencyAlertTimingFilter.current.includes(alert, at: now))
        #expect(AgencyAlertTimingFilter.current.includes(alert, at: start))
        #expect(!AgencyAlertTimingFilter.upcoming.includes(alert, at: start))
        #expect(!AgencyAlertTimingFilter.current.includes(alert, at: end))
        #expect(AgencyAlertTimingFilter.all.includes(alert, at: end))
        #expect(AgencyAlertTimingFilter.transitionDates(for: [alert], now: now) == [now, start, end])
    }

    @Test func `Multiple valid windows can match both filters and alerts without dates are current`() throws {
        let later = now.addingTimeInterval(120)
        let ongoing = period(start: now.addingTimeInterval(-60), end: now.addingTimeInterval(30))
        let upcoming = period(start: later, end: nil)
        let alert = try makeAlert(periods: [ongoing, upcoming])
        let undated = try makeAlert(periods: [])
        let emptyWindow = try makeAlert(periods: [period(start: later, end: later)])
        #expect(AgencyAlertTimingFilter.current.includes(alert, at: now))
        #expect(AgencyAlertTimingFilter.upcoming.includes(alert, at: now))
        #expect(AgencyAlertTimingFilter.current.includes(undated, at: now))
        #expect(!AgencyAlertTimingFilter.upcoming.includes(undated, at: now))
        #expect(!AgencyAlertTimingFilter.upcoming.includes(emptyWindow, at: now))
        #expect(AgencyAlertTimingFilter.transitionDates(for: [alert, alert], now: now) == [now, now.addingTimeInterval(30), later])
    }

    private func makeAlert(periods: [TransitRealtime_TimeRange]) throws -> AgencyAlert {
        var selector = TransitRealtime_EntitySelector()
        selector.agencyID = ""
        var alert = TransitRealtime_Alert()
        alert.activePeriod = periods
        alert.informedEntity = [selector]
        var title = TransitRealtime_TranslatedString.Translation()
        title.text = "Service change"
        title.language = "en"
        alert.headerText.translation = [title]
        var entity = TransitRealtime_FeedEntity()
        entity.id = UUID().uuidString
        entity.alert = alert
        return try AgencyAlert(feedEntity: entity, agency: nil)
    }

    private func period(start: Date, end: Date?) -> TransitRealtime_TimeRange {
        var result = TransitRealtime_TimeRange()
        result.start = UInt64(start.timeIntervalSince1970)
        if let end { result.end = UInt64(end.timeIntervalSince1970) }
        return result
    }
}

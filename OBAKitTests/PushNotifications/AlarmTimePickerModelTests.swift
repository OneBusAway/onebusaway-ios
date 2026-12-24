//
//  AlarmTimePickerModelTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKit

/// The Add Alarm card's choices: which lead times it offers, which one it starts on, and the
/// Track on Lock Screen switch. What Add Alarm then posts is in `AlarmBuilderTests`.
@MainActor
@Suite(.serialized)
final class AlarmTimePickerModelTests: OBATestCase {

    private func makeModel(minutesAway: Int, initialMinutes: Int = 5) -> AlarmTimePickerModel {
        AlarmTimePickerModel(minutesUntilDeparture: minutesAway, initialMinutes: initialMinutes, userDefaults: userDefaults)
    }

    private func labels(_ model: AlarmTimePickerModel) -> [String] {
        model.leadTimes.map(AlarmTimePickerModel.label(forMinutes:))
    }

    // MARK: - Lead times

    @Test func `Lead times count down by fives, then by ones under ten minutes`() {
        let times = labels(makeModel(minutesAway: 30))

        #expect(times == [
            "25 minutes", "20 minutes", "15 minutes", "10 minutes", "9 minutes", "8 minutes", "7 minutes",
            "6 minutes", "5 minutes", "4 minutes", "3 minutes", "2 minutes", "1 minute"
        ])
    }

    @Test func `Lead times for a far-off departure step by half hours past two hours, then by quarter hours`() {
        let times = labels(makeModel(minutesAway: 200))

        #expect(Array(times.prefix(6)) == ["180 minutes", "150 minutes", "120 minutes", "105 minutes", "90 minutes", "75 minutes"])
    }

    /// `AlarmBuilder` posts nothing when there's no lead time to choose.
    @Test func `A departure under two minutes away offers no lead time`() {
        let model = makeModel(minutesAway: 1)

        let times = model.leadTimes
        let selected = model.selectedMinutes

        #expect(times.isEmpty)
        #expect(selected == nil)
    }

    // MARK: - Starting lead time

    @Test func `The wheel starts on the requested lead time`() {
        let selected = makeModel(minutesAway: 30, initialMinutes: 10).selectedMinutes

        #expect(selected == 10)
    }

    /// The change-alarm flow passes the current alarm's lead time, which an older
    /// departure time may have put between two steps.
    @Test func `A lead time between steps starts the wheel on the closest step`() {
        let selected = makeModel(minutesAway: 30, initialMinutes: 12).selectedMinutes

        #expect(selected == 10)
    }

    /// A departure closer than the rider's usual lead time still opens on one it allows.
    @Test func `A lead time longer than the departure allows starts the wheel on the longest one`() {
        let selected = makeModel(minutesAway: 8, initialMinutes: 10).selectedMinutes

        #expect(selected == 7)
    }

    // MARK: - Track on Lock Screen

    @Test func `Track on Lock Screen starts on`() {
        let tracks = makeModel(minutesAway: 30).trackOnLockScreen

        #expect(tracks)
    }

    @Test func `Turning Track on Lock Screen off is remembered by the next picker`() {
        let model = makeModel(minutesAway: 30)

        model.trackOnLockScreen = false

        let next = makeModel(minutesAway: 30).trackOnLockScreen
        #expect(!next)
    }

    /// Riders who turned it off on the old picker keep their choice.
    @Test func `The choice is read from the key the earlier picker saved it under`() {
        userDefaults.set(false, forKey: "AlarmTimePickerItem.trackOnLockScreen")

        let tracks = makeModel(minutesAway: 30).trackOnLockScreen

        #expect(!tracks)
    }

    // MARK: - Labels

    @Test func `One minute reads in the singular`() {
        #expect(AlarmTimePickerModel.label(forMinutes: 1) == "1 minute")
        #expect(AlarmTimePickerModel.label(forMinutes: 2) == "2 minutes")
    }
}

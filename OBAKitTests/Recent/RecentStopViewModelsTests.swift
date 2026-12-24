//
//  RecentStopViewModelsTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
struct RecentStopViewModelsTests {

    // MARK: - AlarmViewModel Tests

    @Test func testAlarmViewModelInitializationWithValidDeepLink() throws {
        let alarm = try Fixtures.loadAlarm()
        let deepLink = ArrivalDepartureDeepLink(
            title: "Route 44 - UW Station",
            regionID: 1,
            stopID: "1_75403",
            tripID: "trip_123",
            serviceDate: Date(timeIntervalSinceReferenceDate: 0),
            stopSequence: 3,
            vehicleID: "4321"
        )
        alarm.deepLink = deepLink

        let viewModel = RecentStopsViewController.AlarmViewModel(withAlarm: alarm)

        let vm = try #require(viewModel)
        #expect(vm.title == "Route 44 - UW Station")
        #expect(vm.id == alarm.url)
        #expect(vm.alarm == alarm)
        #expect(vm.deepLink == deepLink)
    }

    @Test func testAlarmViewModelInitializationFailsWhenDeepLinkNil() throws {
        let alarm = try Fixtures.loadAlarm()
        alarm.deepLink = nil

        let viewModel = RecentStopsViewController.AlarmViewModel(withAlarm: alarm)
        #expect(viewModel == nil)
    }

    @Test func testAlarmViewModelEqualityAndHashing() throws {
        let alarm1 = try Fixtures.loadAlarm(id: "alarm_1")
        let deepLink1 = ArrivalDepartureDeepLink(
            title: "Alarm 1",
            regionID: 1,
            stopID: "1_100",
            tripID: "trip_1",
            serviceDate: Date(timeIntervalSinceReferenceDate: 0),
            stopSequence: 1,
            vehicleID: nil
        )
        alarm1.deepLink = deepLink1

        let alarm2 = try Fixtures.loadAlarm(id: "alarm_2")
        let deepLink2 = ArrivalDepartureDeepLink(
            title: "Alarm 2",
            regionID: 1,
            stopID: "1_200",
            tripID: "trip_2",
            serviceDate: Date(timeIntervalSinceReferenceDate: 0),
            stopSequence: 2,
            vehicleID: nil
        )
        alarm2.deepLink = deepLink2

        let vm1 = try #require(RecentStopsViewController.AlarmViewModel(withAlarm: alarm1))
        let vm1Copy = try #require(RecentStopsViewController.AlarmViewModel(withAlarm: alarm1))
        let vm2 = try #require(RecentStopsViewController.AlarmViewModel(withAlarm: alarm2))

        #expect(vm1 == vm1Copy)
        #expect(vm1.hashValue == vm1Copy.hashValue)
        #expect(vm1 != vm2)
    }
}

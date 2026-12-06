//
//  DataLoadFeedbackGeneratorTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore
import Foundation
import Testing
import UIKit
@testable import OBAKit

@Suite(.serialized)
final class DataLoadFeedbackGeneratorTests: OBATestCase {

    var feedbackGenerator: DataLoadFeedbackGenerator!

    override init() async throws {
        try await super.init()

        feedbackGenerator = DataLoadFeedbackGenerator(userDefaults: userDefaults)
    }

    @Test func `Init registers defaults`() {
        _ = DataLoadFeedbackGenerator(userDefaults: userDefaults)

        #expect(self.userDefaults.bool(forKey: DataLoadFeedbackGenerator.EnabledUserDefaultsKey) == true)
    }

    @Test func `Init with application`() {
        // Inject a MockDataLoader instead of the `AppConfig(appBundle:userDefaults:analytics:)`
        // convenience init, which defaults to `URLSession.shared`. `Application.init` calls
        // `regionsService.updateRegionsList()`, so that init would hit the live regions server.
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)

        let locationService = LocationService(userDefaults: userDefaults, locationManager: LocationManagerMock())
        let config = AppConfig(
            regionsBaseURL: regionsURL,
            apiKey: apiKey,
            appVersion: appVersion,
            userDefaults: userDefaults,
            analytics: nil,
            queue: OperationQueue(),
            locationService: locationService,
            bundledRegionsFilePath: bundledRegionsPath,
            regionsAPIPath: regionsAPIPath,
            dataLoader: dataLoader
        )
        let application = Application(config: config)
        _ = DataLoadFeedbackGenerator(application: application)
    }

    @Test func `Data load success`() {
        userDefaults.set(true, forKey: DataLoadFeedbackGenerator.EnabledUserDefaultsKey)

        feedbackGenerator.dataLoad(.success)

        #expect(feedbackGenerator.selectionFeedback is UISelectionFeedbackGenerator)
        #expect(feedbackGenerator.notificationFeedback == nil)
    }

    @Test func `Data load failed`() {
        userDefaults.set(true, forKey: DataLoadFeedbackGenerator.EnabledUserDefaultsKey)

        feedbackGenerator.dataLoad(.failed)

        #expect(feedbackGenerator.notificationFeedback is UINotificationFeedbackGenerator)
        #expect(feedbackGenerator.selectionFeedback == nil)
    }

    @Test func `Data load disabled`() {
        userDefaults.set(false, forKey: DataLoadFeedbackGenerator.EnabledUserDefaultsKey)

        feedbackGenerator.dataLoad(.success)
        feedbackGenerator.dataLoad(.failed)

        #expect(feedbackGenerator.selectionFeedback == nil)
        #expect(feedbackGenerator.notificationFeedback == nil)
    }

    @Test func `Feedback type cases`() {
        let successType = DataLoadFeedbackGenerator.FeedbackType.success
        let failedType = DataLoadFeedbackGenerator.FeedbackType.failed

        #expect(successType == .success)
        #expect(failedType == .failed)
    }

    @Test func `Success prepares before playing and retains generator`() {
        var selectionCreations = 0
        var notificationCreations = 0
        let selectionSpy = SpySelectionFeedbackGenerator()
        let sut = DataLoadFeedbackGenerator(
            userDefaults: userDefaults,
            makeSelectionFeedback: {
                selectionCreations += 1
                return selectionSpy
            },
            makeNotificationFeedback: {
                notificationCreations += 1
                return SpyNotificationFeedbackGenerator()
            }
        )

        sut.dataLoad(.success)
        sut.dataLoad(.success)

        #expect(selectionCreations == 1)
        #expect(notificationCreations == 0)
        #expect(sut.selectionFeedback === selectionSpy)
        #expect(sut.notificationFeedback == nil)
        #expect(selectionSpy.events == [.prepare, .selectionChanged, .prepare, .selectionChanged])
    }

    @Test func `Failed prepares before playing and retains generator`() {
        var selectionCreations = 0
        var notificationCreations = 0
        let notificationSpy = SpyNotificationFeedbackGenerator()
        let sut = DataLoadFeedbackGenerator(
            userDefaults: userDefaults,
            makeSelectionFeedback: {
                selectionCreations += 1
                return SpySelectionFeedbackGenerator()
            },
            makeNotificationFeedback: {
                notificationCreations += 1
                return notificationSpy
            }
        )

        sut.dataLoad(.failed)
        sut.dataLoad(.failed)

        #expect(selectionCreations == 0)
        #expect(notificationCreations == 1)
        #expect(sut.notificationFeedback === notificationSpy)
        #expect(sut.selectionFeedback == nil)
        #expect(notificationSpy.events == [.prepare, .notificationOccurred(.error), .prepare, .notificationOccurred(.error)])
    }

    @Test func `Prepare pre-warms generator without playing and reuses it`() {
        var selectionCreations = 0
        var notificationCreations = 0
        let selectionSpy = SpySelectionFeedbackGenerator()
        let notificationSpy = SpyNotificationFeedbackGenerator()
        let sut = DataLoadFeedbackGenerator(
            userDefaults: userDefaults,
            makeSelectionFeedback: {
                selectionCreations += 1
                return selectionSpy
            },
            makeNotificationFeedback: {
                notificationCreations += 1
                return notificationSpy
            }
        )

        sut.prepare(.success)
        #expect(selectionSpy.events == [.prepare])
        #expect(sut.selectionFeedback === selectionSpy)

        sut.dataLoad(.success)
        #expect(selectionCreations == 1)
        #expect(selectionSpy.events == [.prepare, .prepare, .selectionChanged])

        sut.prepare(.failed)
        #expect(notificationSpy.events == [.prepare])
        #expect(sut.notificationFeedback === notificationSpy)

        sut.dataLoad(.failed)
        #expect(notificationCreations == 1)
        #expect(notificationSpy.events == [.prepare, .prepare, .notificationOccurred(.error)])
    }

    @Test func `Disabling UserDefaults key prevents feedback and releases retained generators`() {
        var selectionCreations = 0
        var notificationCreations = 0
        var selectionSpy: SpySelectionFeedbackGenerator? = SpySelectionFeedbackGenerator()
        var notificationSpy: SpyNotificationFeedbackGenerator? = SpyNotificationFeedbackGenerator()
        weak var weakSelection = selectionSpy
        weak var weakNotification = notificationSpy

        let sut = DataLoadFeedbackGenerator(
            userDefaults: userDefaults,
            makeSelectionFeedback: {
                selectionCreations += 1
                return selectionSpy ?? SpySelectionFeedbackGenerator()
            },
            makeNotificationFeedback: {
                notificationCreations += 1
                return notificationSpy ?? SpyNotificationFeedbackGenerator()
            }
        )

        sut.dataLoad(.success)
        sut.dataLoad(.failed)
        #expect(selectionCreations == 1)
        #expect(notificationCreations == 1)

        // Drop test's strong references so only `sut` retains the spies.
        let recordedSelectionEventsAfterEnable = selectionSpy?.events
        let recordedNotificationEventsAfterEnable = notificationSpy?.events
        selectionSpy = nil
        notificationSpy = nil
        #expect(weakSelection != nil)
        #expect(weakNotification != nil)

        // Disable via UserDefaults and verify existing retained generators are released and unused.
        userDefaults.set(false, forKey: DataLoadFeedbackGenerator.EnabledUserDefaultsKey)
        sut.prepare(.success)
        sut.dataLoad(.success)
        sut.dataLoad(.failed)

        #expect(sut.selectionFeedback == nil)
        #expect(sut.notificationFeedback == nil)
        #expect(weakSelection == nil)
        #expect(weakNotification == nil)
        #expect(recordedSelectionEventsAfterEnable == [.prepare, .selectionChanged])
        #expect(recordedNotificationEventsAfterEnable == [.prepare, .notificationOccurred(.error)])

        // Re-enabling creates, prepares, and retains a fresh generator.
        userDefaults.set(true, forKey: DataLoadFeedbackGenerator.EnabledUserDefaultsKey)
        sut.dataLoad(.success)
        #expect(selectionCreations == 2)
        #expect(sut.selectionFeedback != nil)
    }

    @Test func `Retained generators are released when DataLoadFeedbackGenerator deallocates`() {
        weak var weakSelection: SpySelectionFeedbackGenerator?
        weak var weakNotification: SpyNotificationFeedbackGenerator?

        do {
            let selectionSpy = SpySelectionFeedbackGenerator()
            let notificationSpy = SpyNotificationFeedbackGenerator()
            weakSelection = selectionSpy
            weakNotification = notificationSpy

            let sut = DataLoadFeedbackGenerator(
                userDefaults: userDefaults,
                makeSelectionFeedback: { selectionSpy },
                makeNotificationFeedback: { notificationSpy }
            )
            sut.dataLoad(.success)
            sut.dataLoad(.failed)
            #expect(weakSelection != nil)
            #expect(weakNotification != nil)
        }

        #expect(weakSelection == nil)
        #expect(weakNotification == nil)
    }
}

private final class SpySelectionFeedbackGenerator: SelectionFeedbackGenerating {
    enum Event: Equatable {
        case prepare
        case selectionChanged
    }

    private(set) var events: [Event] = []

    func prepare() {
        events.append(.prepare)
    }

    func selectionChanged() {
        events.append(.selectionChanged)
    }
}

private final class SpyNotificationFeedbackGenerator: NotificationFeedbackGenerating {
    enum Event: Equatable {
        case prepare
        case notificationOccurred(UINotificationFeedbackGenerator.FeedbackType)
    }

    private(set) var events: [Event] = []

    func prepare() {
        events.append(.prepare)
    }

    func notificationOccurred(_ notificationType: UINotificationFeedbackGenerator.FeedbackType) {
        events.append(.notificationOccurred(notificationType))
    }
}

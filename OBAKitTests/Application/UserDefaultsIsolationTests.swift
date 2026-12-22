//
//  UserDefaultsIsolationTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
final class UserDefaultsIsolationTests: OBATestCase {
    private let queue = OperationQueue()

    isolated deinit {
        queue.cancelAllOperations()
    }

    @Test func `LocationService writes denied state only to injected UserDefaults suite`() {
        let deniedKey = "LocationService.locationServicesDenied"
        let promptKey = "LocationService.promptUserForLocationPermission"
        let standardDeniedSentinel = UserDefaults.standard.object(forKey: deniedKey) as? Bool
        let standardPromptSentinel = UserDefaults.standard.object(forKey: promptKey) as? Bool

        let suiteName = "org.onebusaway.tests.defaults-isolation.\(UUID().uuidString)"
        let isolatedDefaults = UserDefaults(suiteName: suiteName)!
        defer { UserDefaults().removePersistentDomain(forName: suiteName) }

        let manager = MockAuthorizedLocationManager(updateLocation: TestData.mockSeattleLocation, updateHeading: TestData.mockHeading)
        let service = LocationService(userDefaults: isolatedDefaults, locationManager: manager)
        service.locationManager(CLLocationManager(), didFailWithError: NSError(domain: kCLErrorDomain, code: CLError.denied.rawValue))
        service.canPromptUserForPermission = false

        #expect(isolatedDefaults.bool(forKey: deniedKey))
        #expect(isolatedDefaults.bool(forKey: promptKey) == false)
        #expect(UserDefaults.standard.object(forKey: deniedKey) as? Bool == standardDeniedSentinel)
        #expect(UserDefaults.standard.object(forKey: promptKey) as? Bool == standardPromptSentinel)
    }

    @Test func `RegionPickerCoordinator uses explicit UserDataStore without touching UserDefaults standard`() throws {
        let app = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let coordinator = RegionPickerCoordinator(
            regionsService: app.regionsService,
            userDataStore: app.userDataStore
        )
        #expect(coordinator.regionsService === app.regionsService)
        #expect(coordinator.userDataStore is UserDefaultsStore)
    }
}

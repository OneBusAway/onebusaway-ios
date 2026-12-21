//
//  CoordinatorLeakTests.swift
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
final class CoordinatorLeakTests: OBATestCase {
    private var queue: OperationQueue!

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    @Test func `Leak tracker detects an intentional retain cycle`() async {
        final class CycleNode {
            var partner: CycleNode?
        }

        do {
            let a = CycleNode()
            let b = CycleNode()
            a.partner = b
            b.partner = a
            trackForMemoryLeak(a, description: "IntentionalCycleNode")
        }

        let leaked = await assertNoMemoryLeaks(recordIssues: false)
        #expect(leaked == ["IntentionalCycleNode"])
    }

    @Test func `Leak tracker reports zero leaks when instance deallocates`() async {
        final class CleanObject {}

        do {
            let obj = CleanObject()
            trackForMemoryLeak(obj, description: "CleanObject")
        }

        let leaked = await assertNoMemoryLeaks()
        #expect(leaked.isEmpty)
    }

    @Test func `SheetCoordinator and StopViewModel deallocate cleanly without retain cycles`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let stop = try #require(Fixtures.loadSomeStops().first)

        do {
            let coordinator = SheetCoordinator<AppSheetRoute>(root: .home)
            coordinator.push(.stopDetails(stopID: stop.id))
            _ = coordinator.pop()
            trackForMemoryLeak(coordinator)

            let stopViewModel = StopViewModel(application: application, stopID: stop.id)
            trackForMemoryLeak(stopViewModel)
        }

        let leaked = await assertNoMemoryLeaks()
        #expect(leaked.isEmpty)
    }

    @Test func `StopSpotlightIndexer and MapRegionManager deallocate cleanly`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)

        do {
            let manager = MapRegionManager(application: application)
            trackForMemoryLeak(manager)

            let indexer = StopSpotlightIndexer(
                index: FakeStopIndex(),
                userDataStore: application.userDataStore,
                stopCache: nil,
                userDefaults: userDefaults,
                currentRegion: { application.currentRegion },
                isIndexingAvailable: { false }
            )
            trackForMemoryLeak(indexer)
        }

        let leaked = await assertNoMemoryLeaks()
        #expect(leaked.isEmpty)
    }
}

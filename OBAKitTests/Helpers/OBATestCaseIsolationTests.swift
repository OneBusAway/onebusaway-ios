//
//  OBATestCaseIsolationTests.swift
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

/// Verifies per-instance store isolation, parallel execution safety, and
/// automatic `deinit` cleanup for `OBATestCase`.
@MainActor
final class OBATestCaseIsolationTests {

    private final class HarnessCase: OBATestCase {
        let queue = OperationQueue()

        override init() async throws {
            try await super.init()
            queue.maxConcurrentOperationCount = 1
        }

        isolated deinit {
            queue.cancelAllOperations()
        }
    }

    nonisolated private static func makeStop(
        id: String,
        code: String = "1000",
        name: String = "Isolated Stop"
    ) throws -> Stop {
        let dict: [String: Any] = [
            "id": id,
            "code": code,
            "name": name,
            "lat": 47.6062,
            "lon": -122.3321,
            "locationType": 0,
            "routeIds": ["1_100"],
            "wheelchairBoarding": "unknown"
        ]
        let data = try JSONSerialization.data(withJSONObject: dict)
        return try JSONDecoder().decode(Stop.self, from: data)
    }

    @Test func `Separate OBATestCase instances get distinct directories, databases, and defaults`() async throws {
        let caseA = try await HarnessCase()
        let caseB = try await HarnessCase()

        #expect(caseA.temporaryDirectory != caseB.temporaryDirectory)
        #expect(caseA.stopCacheDirectory != caseB.stopCacheDirectory)
        #expect(caseA.regionsStorageDirectory != caseB.regionsStorageDirectory)
        #expect(caseA.savedArrivalsDirectory != caseB.savedArrivalsDirectory)
        #expect(caseA.userDefaultsSuiteName != caseB.userDefaultsSuiteName)

        let dbA = caseA.makeStopCacheDatabase()
        let dbB = caseB.makeStopCacheDatabase()
        let repoA = StopCacheRepository(database: dbA)
        let repoB = StopCacheRepository(database: dbB)

        let stop = try Self.makeStop(id: "1_99901")
        repoA.saveStops([stop], regionId: 1)

        #expect(repoA.stop(stopID: "1_99901", regionId: 1) != nil)
        #expect(repoB.stop(stopID: "1_99901", regionId: 1) == nil)

        // Verify file-backed SQLite database files live inside each instance's temporaryDirectory.
        let contentsA = try FileManager.default.contentsOfDirectory(atPath: caseA.stopCacheDirectory.path)
        let contentsB = try FileManager.default.contentsOfDirectory(atPath: caseB.stopCacheDirectory.path)
        #expect(contentsA.contains { $0.hasSuffix(".sqlite") })
        #expect(contentsB.contains { $0.hasSuffix(".sqlite") })

        // Verify regions file storage isolation.
        let regionStorageA = caseA.makeRegionsFileStorage()
        let regionStorageB = caseB.makeRegionsFileStorage()
        try regionStorageA.saveCustomRegion(Fixtures.customMinneapolisRegion)

        #expect(try regionStorageA.loadCustomRegions().count == 1)
        #expect(try regionStorageB.loadCustomRegions().isEmpty)

        // Verify SavedArrivalsStore isolation.
        let arrivalsA = caseA.makeSavedArrivalsStore()
        let arrivalsB = caseB.makeSavedArrivalsStore()
        arrivalsA.save(Data("{}".utf8), stopID: "1_99901", regionID: 1)

        #expect(arrivalsA.load(stopID: "1_99901", regionID: 1) != nil)
        #expect(arrivalsB.load(stopID: "1_99901", regionID: 1) == nil)

        // Verify UserDefaults isolation.
        caseA.userDefaults.set("alpha", forKey: "isolation_probe")
        #expect(caseB.userDefaults.string(forKey: "isolation_probe") == nil)
    }

    @Test func `Parallel OBATestCase instances execute without SQLite lock errors or shared file contention`() async throws {
        struct ParallelWorker {
            let testCase: HarnessCase
            let app: Application
            let storage: RegionsFileStorage
        }

        var workers: [ParallelWorker] = []
        for idx in 0..<12 {
            let testCase = try await HarnessCase()
            let dataLoader = MockDataLoader(testName: "parallel-\(idx)")
            let app = testCase.buildApplication(queue: testCase.queue, dataLoader: dataLoader)
            // Not `makeRegionsFileStorage()`: `app` saves its fetched regions there,
            // which can land between the save and the load below.
            let storage = RegionsFileStorage(baseDirectory: testCase.regionsStorageDirectory.appendingPathComponent("probe", isDirectory: true))
            workers.append(ParallelWorker(testCase: testCase, app: app, storage: storage))
        }

        // Exercise each instance's StopCacheRepository and RegionsFileStorage concurrently
        // on background threads to prove isolated SQLite and region files do not contend.
        let repositories = try workers.map { try #require($0.app.stopCacheRepository) }
        let storages = workers.map(\.storage)
        let region = Fixtures.customMinneapolisRegion

        try await withThrowingTaskGroup(of: Void.self) { group in
            for idx in 0..<repositories.count {
                let repository = repositories[idx]
                let storage = storages[idx]
                group.addTask {
                    let stop = try Self.makeStop(id: "1_75403_\(idx)", code: "75403", name: "Parallel Stop \(idx)")
                    repository.saveStops([stop], regionId: 1)
                    let fetched = repository.stopsInRegion(
                        minLat: 47.0,
                        maxLat: 48.0,
                        minLon: -123.0,
                        maxLon: -122.0,
                        regionId: 1
                    )
                    #expect(fetched.count == 1)
                    #expect(fetched.first?.id == stop.id)

                    try storage.saveDefaultRegions([region])
                    try storage.saveCustomRegion(region)
                    #expect(try storage.loadDefaultRegions()?.count == 1)
                    #expect(try storage.loadCustomRegions().count == 1)
                }
            }

            try await group.waitForAll()
        }

        for (idx, worker) in workers.enumerated() {
            worker.testCase.clearStopCache(for: worker.app)
            #expect(worker.app.stopCacheRepository?.stop(stopID: "1_75403_\(idx)", regionId: 1) == nil)
            worker.testCase.userDefaults.set(idx, forKey: "worker_index")
            #expect(worker.testCase.userDefaults.integer(forKey: "worker_index") == idx)
        }
    }

    @Test func `Deallocating OBATestCase removes temporary directory and UserDefaults domains`() async throws {
        var capturedTempDir: URL?
        var capturedDefaultSuite: String?
        var capturedCustomSuite: String?

        do {
            let instance = try await HarnessCase()
            capturedTempDir = instance.temporaryDirectory
            capturedDefaultSuite = instance.userDefaultsSuiteName

            let customSuite = "\(instance.userDefaultsSuiteName).custom"
            capturedCustomSuite = customSuite
            let customDefaults = instance.buildUserDefaults(suiteName: customSuite)
            customDefaults.set(true, forKey: "flag")
            instance.userDefaults.set(true, forKey: "mainFlag")

            _ = instance.makeStopCacheDatabase()
            try instance.makeRegionsFileStorage().saveDefaultRegions([Fixtures.customMinneapolisRegion])
            instance.makeSavedArrivalsStore().save(Data("{}".utf8), stopID: "1_1", regionID: 1)

            #expect(FileManager.default.fileExists(atPath: instance.temporaryDirectory.path))
        }

        let tempDir = try #require(capturedTempDir)
        let defaultSuite = try #require(capturedDefaultSuite)
        let customSuite = try #require(capturedCustomSuite)

        #expect(!FileManager.default.fileExists(atPath: tempDir.path))
        #expect(UserDefaults(suiteName: defaultSuite)?.object(forKey: "mainFlag") == nil)
        #expect(UserDefaults(suiteName: customSuite)?.object(forKey: "flag") == nil)
        #expect(UserDefaults.standard.persistentDomain(forName: defaultSuite)?.isEmpty ?? true)
        #expect(UserDefaults.standard.persistentDomain(forName: customSuite)?.isEmpty ?? true)
    }
}

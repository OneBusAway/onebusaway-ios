//
//  RegionsFileStorageTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
final class RegionsFileStorageTests {

    private var temporaryDirectory: URL!
    private var fileManager: FileManager!
    private var storage: RegionsFileStorage!

    init() {
        fileManager = .default
        temporaryDirectory = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        // swiftlint:disable:next force_try
        try! fileManager.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)

        // Use a custom subclass to redirect standard system directories to the temp directory.
        storage = RegionsFileStorage(fileManager: TemporaryDirectoryFileManager(temporaryDirectory: temporaryDirectory))
    }

    isolated deinit {
        try? fileManager.removeItem(at: temporaryDirectory)
    }

    // MARK: - Default Regions

    @Test func `Load default regions returns nil when no file exists`() throws {
        let result = try storage.loadDefaultRegions()
        #expect(result == nil, "Expected nil when no default regions file has been written")
    }

    @Test func `Save and load default regions round trip`() throws {
        let regions = [Fixtures.customMinneapolisRegion]
        try storage.saveDefaultRegions(regions)

        let loaded = try #require(try storage.loadDefaultRegions())
        #expect(loaded.count == 1)
        #expect(loaded.first?.name == regions.first?.name)
        #expect(loaded.first?.regionIdentifier == regions.first?.regionIdentifier)
    }

    @Test func `Save default regions overwrites previous file`() throws {
        let first = [Fixtures.customMinneapolisRegion]
        try storage.saveDefaultRegions(first)

        let second = try Fixtures.loadSomeRegions().prefix(1).map { $0 }
        try storage.saveDefaultRegions(second)

        let loaded = try #require(try storage.loadDefaultRegions())
        #expect(loaded.count == 1)
        #expect(loaded.first?.name == second.first?.name)
    }

    @Test func `Save default regions creates intermediate directories`() throws {
        // The storage should auto-create any missing parent directories.
        let regions = [Fixtures.customMinneapolisRegion]
        #expect(throws: Never.self) { try storage.saveDefaultRegions(regions) }
        let loaded = try storage.loadDefaultRegions()
        #expect(loaded != nil)
    }

    @Test func `Load default regions returns nil when file is empty`() throws {
        let regions = [Fixtures.customMinneapolisRegion]
        try storage.saveDefaultRegions(regions)

        let fileURL = try defaultRegionsFileURL()
        try Data().write(to: fileURL, options: .atomic)

        let loaded = try storage.loadDefaultRegions()
        #expect(loaded == nil)
    }

    @Test func `Load default regions decodes wrapped RESTAPIResponse format`() throws {
        let regions = [Fixtures.customMinneapolisRegion]
        try storage.saveDefaultRegions(regions)

        let regionsPath = Fixtures.path(to: "regions-v3.json")
        let rawResponse = try Data(contentsOf: URL(fileURLWithPath: regionsPath))

        let fileURL = try defaultRegionsFileURL()
        try rawResponse.write(to: fileURL, options: .atomic)

        let loaded = try storage.loadDefaultRegions()
        #expect(loaded?.count ?? 0 > 0)
        #expect(loaded?.first?.name == "Tampa Bay")
    }

    // MARK: - Custom Regions

    @Test func `Load custom regions returns empty when no files exist`() throws {
        let result = try storage.loadCustomRegions()
        #expect(result.isEmpty, "Expected empty array when no custom region files exist")
    }

    @Test func `Save and load custom region round trip`() throws {
        let region = Fixtures.customMinneapolisRegion
        try storage.saveCustomRegion(region)

        let loaded = try storage.loadCustomRegions()
        #expect(loaded.count == 1)
        #expect(loaded.first?.name == region.name)
        #expect(loaded.first?.regionIdentifier == region.regionIdentifier)
    }

    @Test func `Save custom region replaces existing region with same identifier`() throws {
        let region = Fixtures.customMinneapolisRegion
        try storage.saveCustomRegion(region)
        #expect(try storage.loadCustomRegions().count == 1)

        // Saving the same region again should overwrite the existing file, not create a second one.
        try storage.saveCustomRegion(region)

        #expect(try storage.loadCustomRegions().count == 1, "Expected saving the same region twice to result in a single file")
    }

    @Test func `Delete custom region removes file`() throws {
        let region = Fixtures.customMinneapolisRegion
        try storage.saveCustomRegion(region)
        #expect(try storage.loadCustomRegions().count == 1)

        try storage.deleteCustomRegion(identifier: region.regionIdentifier)
        #expect(try storage.loadCustomRegions().isEmpty, "Expected custom regions to be empty after deletion")
    }

    @Test func `Delete custom region does not throw when file does not exist`() {
        #expect(throws: Never.self) { try storage.deleteCustomRegion(identifier: 9999) }
    }

    @Test func `Load custom regions skips corrupted files`() throws {
        // Write a valid region and a corrupted JSON file side by side.
        let validRegion = Fixtures.customMinneapolisRegion
        try storage.saveCustomRegion(validRegion)

        // Manually write a corrupted JSON file into the custom-regions directory.
        let corruptedFileURL = try customRegionsDirectoryURL().appendingPathComponent("corrupted.json")
        try "{ this is not valid JSON }".write(to: corruptedFileURL, atomically: true, encoding: .utf8)

        // loadCustomRegions must not throw when individual files are corrupted — it skips them and returns the rest.
        let loaded = try storage.loadCustomRegions()
        #expect(loaded.count == 1, "Expected corrupted file to be skipped; only valid region should be returned")
        #expect(loaded.first?.name == validRegion.name)
    }

    @Test func `Load custom regions reports incomplete when a file is corrupted`() throws {
        let validRegion = Fixtures.customMinneapolisRegion
        try storage.saveCustomRegion(validRegion)

        let corruptedFileURL = try customRegionsDirectoryURL().appendingPathComponent("corrupted.json")
        try "{ this is not valid JSON }".write(to: corruptedFileURL, atomically: true, encoding: .utf8)

        // loadCustomRegions still skips the corrupted file and returns the rest.
        let loaded = try storage.loadCustomRegions()
        #expect(loaded.count == 1)

        // ...but the completeness signal reports the partial load.
        let result = try storage.loadCustomRegionsWithCompleteness()
        #expect(result.regions.count == 1)
        #expect(result.complete == false, "Expected an incomplete load when a custom-region file is corrupted")
    }

    @Test func `Load custom regions reports complete when every file loads`() throws {
        try storage.saveCustomRegion(Fixtures.customMinneapolisRegion)

        let result = try storage.loadCustomRegionsWithCompleteness()
        #expect(result.regions.count == 1)
        #expect(result.complete == true)
    }

    @Test func `Load custom regions reports complete for an empty directory`() throws {
        let result = try storage.loadCustomRegionsWithCompleteness()
        #expect(result.regions.isEmpty)
        #expect(result.complete == true, "Expected an empty custom-regions directory to be a complete load")
    }

    @Test func `Conformer without completeness reporting gets a complete load by default`() throws {
        let legacy = LegacyRegionsFileStorage(customRegions: [Fixtures.customMinneapolisRegion])

        let result = try legacy.loadCustomRegionsWithCompleteness()
        #expect(result.regions.count == 1)
        #expect(result.complete == true)
    }

    // MARK: - Concurrency

    @Test func `RegionsFileStorage can be transferred to detached task`() async throws {
        let validRegion = Fixtures.customMinneapolisRegion
        try storage.saveDefaultRegions([validRegion])

        let sendableStorage: any RegionsFileStorageProtocol = storage
        let loaded = try await Task.detached {
            try sendableStorage.loadDefaultRegions()
        }.value

        #expect(loaded?.first?.name == validRegion.name)
    }

    @Test func `RegionsFileStorage with baseDirectory isolates default and custom regions`() throws {
        let dirA = temporaryDirectory.appendingPathComponent("dirA", isDirectory: true)
        let dirB = temporaryDirectory.appendingPathComponent("dirB", isDirectory: true)
        let storageA = RegionsFileStorage(baseDirectory: dirA)
        let storageB = RegionsFileStorage(baseDirectory: dirB)

        let customRegion = Fixtures.customMinneapolisRegion
        try storageA.saveDefaultRegions([customRegion])
        try storageA.saveCustomRegion(customRegion)

        #expect(try storageA.loadDefaultRegions()?.count == 1)
        #expect(try storageA.loadCustomRegions().count == 1)
        #expect(try storageB.loadDefaultRegions() == nil)
        #expect(try storageB.loadCustomRegions().isEmpty)
        #expect(fileManager.fileExists(atPath: dirA.appendingPathComponent("Regions/default-regions.json").path))
        #expect(fileManager.fileExists(atPath: dirA.appendingPathComponent("custom-regions/\(customRegion.regionIdentifier).json").path))
    }

    @Test func `RegionsFileStorage supports concurrent reads and writes across tasks`() async throws {
        let customStorage: RegionsFileStorage = storage
        let defaultStorage = RegionsFileStorage(baseDirectory: temporaryDirectory.appendingPathComponent("concurrent-default", isDirectory: true))
        let baseRegion = Fixtures.customMinneapolisRegion

        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<12 {
                group.addTask {
                    try customStorage.saveDefaultRegions([baseRegion])
                    _ = try customStorage.loadDefaultRegions()
                    try customStorage.saveCustomRegion(baseRegion)
                    _ = try customStorage.loadCustomRegionsWithCompleteness()
                    if index.isMultiple(of: 3) {
                        try customStorage.deleteCustomRegion(identifier: baseRegion.regionIdentifier)
                    }

                    try defaultStorage.saveDefaultRegions([baseRegion])
                    _ = try defaultStorage.loadDefaultRegions()
                    try defaultStorage.saveCustomRegion(baseRegion)
                    _ = try defaultStorage.loadCustomRegionsWithCompleteness()
                }
            }
            try await group.waitForAll()
        }

        try customStorage.saveCustomRegion(baseRegion)
        #expect(try customStorage.loadDefaultRegions()?.first?.regionIdentifier == baseRegion.regionIdentifier)
        #expect(try customStorage.loadCustomRegions().first?.regionIdentifier == baseRegion.regionIdentifier)
        #expect(try defaultStorage.loadDefaultRegions()?.first?.regionIdentifier == baseRegion.regionIdentifier)
        #expect(try defaultStorage.loadCustomRegions().first?.regionIdentifier == baseRegion.regionIdentifier)
    }

    // MARK: - Helpers

    private func defaultRegionsFileURL() throws -> URL {
        temporaryDirectory.appendingPathComponent("ApplicationSupport/Regions/default-regions.json")
    }

    private func customRegionsDirectoryURL() throws -> URL {
        temporaryDirectory.appendingPathComponent("Documents/custom-regions")
    }
}

// MARK: - TemporaryDirectoryFileManager

// `nonisolated`: overrides nonisolated FileManager members, which the target's
// main-actor default isolation would conflict with.
/// A `FileManager` subclass that redirects Application Support and Documents
/// directory lookups to a temporary directory so tests never touch the real file system.
private nonisolated class TemporaryDirectoryFileManager: FileManager {

    private let baseURL: URL

    init(temporaryDirectory: URL) {
        self.baseURL = temporaryDirectory
        super.init()
    }

    override func url(
        for directory: FileManager.SearchPathDirectory,
        in domain: FileManager.SearchPathDomainMask,
        appropriateFor url: URL?,
        create shouldCreate: Bool
    ) throws -> URL {
        let subdirectory: String
        switch directory {
        case .applicationSupportDirectory:
            subdirectory = "ApplicationSupport"
        case .documentDirectory:
            subdirectory = "Documents"
        default:
            return try super.url(for: directory, in: domain, appropriateFor: url, create: shouldCreate)
        }

        let result = baseURL.appendingPathComponent(subdirectory)
        if shouldCreate && !fileExists(atPath: result.path) {
            try createDirectory(at: result, withIntermediateDirectories: true)
        }
        return result
    }
}

/// Implements only the requirements that predate `loadCustomRegionsWithCompleteness()`.
private struct LegacyRegionsFileStorage: RegionsFileStorageProtocol {
    let customRegions: [Region]

    func loadDefaultRegions() throws -> [Region]? { nil }
    func saveDefaultRegions(_ regions: [Region]) throws {}
    func loadCustomRegions() throws -> [Region] { customRegions }
    func saveCustomRegion(_ region: Region) throws {}
    func deleteCustomRegion(identifier: RegionIdentifier) throws {}
}

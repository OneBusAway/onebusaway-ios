//
//  RegionsFileStorage.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Synchronization

// MARK: - Protocol

/// Provides file-based persistence for region data.
public protocol RegionsFileStorageProtocol: Sendable {
    /// Loads downloaded/server-refreshed regions from disk.
    /// Returns `nil` if no file exists yet.
    func loadDefaultRegions() throws -> [Region]?

    /// Persists downloaded/server-refreshed regions to disk.
    func saveDefaultRegions(_ regions: [Region]) throws

    /// Loads all custom (user-created) regions from disk.
    /// Throws for total-failure conditions (inaccessible directory, directory listing failure).
    /// Corrupted individual region files are logged and skipped; the rest are returned.
    func loadCustomRegions() throws -> [Region]

    /// Loads all custom (user-created) regions from disk, reporting whether the load was complete.
    /// `complete` is false when any custom-region file could not be read or decoded; a legitimately
    /// empty (or absent) custom-regions directory is a complete load.
    /// Throws for total-failure conditions (inaccessible directory, directory listing failure).
    func loadCustomRegionsWithCompleteness() throws -> (regions: [Region], complete: Bool)

    /// Persists a single custom region to disk.
    /// If a file for this region already exists, it is replaced.
    func saveCustomRegion(_ region: Region) throws

    /// Removes the file for the custom region with the given identifier.
    /// If no file exists for that identifier, exits without error.
    func deleteCustomRegion(identifier: RegionIdentifier) throws
}

public extension RegionsFileStorageProtocol {
    /// Default for conformers that predate completeness reporting: reports
    /// `loadCustomRegions()` as a complete load.
    func loadCustomRegionsWithCompleteness() throws -> (regions: [Region], complete: Bool) {
        (try loadCustomRegions(), true)
    }
}

// MARK: - Implementation

/// File-based storage for region data.
public final class RegionsFileStorage: RegionsFileStorageProtocol, Sendable {

    private let fileManager: Mutex<FileManager?>
    private let baseDirectory: URL?

    /// Creates a file-backed region store using `FileManager.default`.
    /// - Parameter baseDirectory: Optional root directory for all stored region files.
    ///   When `nil` (the default), default regions are stored in Application Support
    ///   and custom regions in Documents. Pass a temporary directory in tests for isolation.
    public init(baseDirectory: URL? = nil) {
        self.fileManager = Mutex(nil)
        self.baseDirectory = baseDirectory
    }

    /// Creates a file-backed region store using an isolated custom `FileManager`.
    /// - Parameters:
    ///   - fileManager: An isolated `FileManager` instance serialized via `Mutex`.
    ///   - baseDirectory: Optional root directory for all stored region files.
    public init(fileManager: sending FileManager, baseDirectory: URL? = nil) {
        self.fileManager = Mutex(fileManager)
        self.baseDirectory = baseDirectory
    }

    // MARK: - URL Helpers

    private func defaultRegionsFileURL(using fileManager: borrowing FileManager) throws -> URL {
        if let baseDirectory {
            return baseDirectory.appendingPathComponent("Regions/default-regions.json")
        }
        let appSupport = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return appSupport.appendingPathComponent("Regions/default-regions.json")
    }

    private func customRegionsDirectoryURL(using fileManager: borrowing FileManager) throws -> URL {
        if let baseDirectory {
            return baseDirectory.appendingPathComponent("custom-regions")
        }
        let documents = try fileManager.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return documents.appendingPathComponent("custom-regions")
    }

    private func customRegionFileURL(identifier: RegionIdentifier, using fileManager: borrowing FileManager) throws -> URL {
        try customRegionsDirectoryURL(using: fileManager).appendingPathComponent("\(identifier).json")
    }

    // MARK: - Default Regions

    public func loadDefaultRegions() throws -> [Region]? {
        let url = try fileManager.withLock { custom -> URL? in
            let activeManager = custom ?? FileManager.default
            let url = try defaultRegionsFileURL(using: activeManager)
            return activeManager.fileExists(atPath: url.path) ? url : nil
        }
        guard let url else {
            return nil
        }

        let data = try Data(contentsOf: url)
        guard !data.isEmpty else {
            Logger.error("RegionsFileStorage: default-regions.json is empty")
            return nil
        }

        do {
            return try JSONDecoder.RESTDecoder().decode([Region].self, from: data)
        } catch {
            if let response = try? JSONDecoder.RESTDecoder().decode(RESTAPIResponse<[Region]>.self, from: data) {
                return response.list
            }
            Logger.error("RegionsFileStorage: Failed to decode default-regions.json: \(error)")
            throw error
        }
    }

    public func saveDefaultRegions(_ regions: [Region]) throws {
        let url = try fileManager.withLock { custom -> URL in
            let activeManager = custom ?? FileManager.default
            let url = try defaultRegionsFileURL(using: activeManager)
            try createDirectoryIfNeeded(for: url, using: activeManager)
            return url
        }
        let data = try JSONEncoder.RESTEncoder().encode(regions)
        try data.write(to: url, options: .atomic)
    }

    // MARK: - Custom Regions

    public func loadCustomRegions() throws -> [Region] {
        try loadCustomRegionsWithCompleteness().regions
    }

    public func loadCustomRegionsWithCompleteness() throws -> (regions: [Region], complete: Bool) {
        let contents = try fileManager.withLock { custom -> [URL]? in
            let activeManager = custom ?? FileManager.default
            let directoryURL = try customRegionsDirectoryURL(using: activeManager)
            guard activeManager.fileExists(atPath: directoryURL.path) else {
                return nil
            }
            return try activeManager.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: nil,
                options: .skipsHiddenFiles
            )
        }
        guard let contents else {
            return ([], true)
        }

        var complete = true
        let regions = contents.compactMap { fileURL -> Region? in
            guard fileURL.pathExtension == "json" else { return nil }
            do {
                let data = try Data(contentsOf: fileURL)
                guard !data.isEmpty else {
                    Logger.error("RegionsFileStorage: Custom region file '\(fileURL.lastPathComponent)' is empty")
                    complete = false
                    return nil
                }
                return try JSONDecoder.RESTDecoder().decode(Region.self, from: data)
            } catch {
                Logger.error("RegionsFileStorage: Skipping corrupted custom region file '\(fileURL.lastPathComponent)': \(error)")
                complete = false
                return nil
            }
        }
        return (regions, complete)
    }

    public func saveCustomRegion(_ region: Region) throws {
        let url = try fileManager.withLock { custom -> URL in
            let activeManager = custom ?? FileManager.default
            let url = try customRegionFileURL(identifier: region.regionIdentifier, using: activeManager)
            try createDirectoryIfNeeded(for: url, using: activeManager)
            return url
        }
        let data = try JSONEncoder.RESTEncoder().encode(region)
        try data.write(to: url, options: .atomic)
    }

    public func deleteCustomRegion(identifier: RegionIdentifier) throws {
        try fileManager.withLock { custom in
            let activeManager = custom ?? FileManager.default
            let url = try customRegionFileURL(identifier: identifier, using: activeManager)
            guard activeManager.fileExists(atPath: url.path) else {
                return
            }

            do {
                try activeManager.removeItem(at: url)
            } catch let error as CocoaError where error.code == .fileNoSuchFile {
                return
            }
        }
    }

    // MARK: - Private Helpers

    private func createDirectoryIfNeeded(for fileURL: URL, using fileManager: borrowing FileManager) throws {
        let directoryURL = fileURL.deletingLastPathComponent()
        guard !fileManager.fileExists(atPath: directoryURL.path) else { return }
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    }
}

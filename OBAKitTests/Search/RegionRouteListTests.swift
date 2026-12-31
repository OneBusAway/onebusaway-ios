//
//  RegionRouteListTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Synchronization
import Testing
@testable import OBAKit
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
final class RegionRouteListTests: OBATestCase {

    /// The regions whose routes were read, in order.
    private nonisolated final class ReadLog: Sendable {
        let regionIDs = Mutex<[Int]>([])
    }

    private var cache: StopCacheRepository!
    private let list = RegionRouteList()
    private let reads = ReadLog()
    private var loads = 0

    override init() async throws {
        try await super.init()
        cache = StopCacheRepository(database: try StopCacheDatabase(inMemory: true))
    }

    // MARK: - Helpers

    private func item(_ id: RouteID, _ shortName: String, longName: String? = nil) throws -> RegionRouteList.Item {
        let route = try RouteEntityMappingTests.makeRoute(id: id, shortName: shortName, longName: longName)
        return RegionRouteList.Item(route: route, entity: RouteEntityMapping.entity(for: route, regionID: 1))
    }

    /// Every region's read returns one route, named after the region.
    private func readOneRoutePerRegion() throws {
        let items = [0: try item("0_1", "10"), 1: try item("1_1", "11")]
        list.readItems = { [reads] _, regionID in
            reads.regionIDs.withLock { $0.append(regionID) }
            return items[regionID].map { [$0] } ?? []
        }
    }

    private func load(_ regionID: Int) {
        list.load(regionID: regionID, from: cache) { [weak self] in self?.loads += 1 }
    }

    private var found: [RouteID] {
        list.routes(matching: "1", excluding: [], limit: 10).map(\.id)
    }

    // MARK: - Loading

    @Test func `Each search reads the routes once, and a new search reads them again`() async throws {
        try readOneRoutePerRegion()

        load(1)
        load(1)
        await poll(until: { self.loads == 1 }, "The routes never loaded")
        load(1)
        #expect(found == ["1_1"])
        #expect(reads.regionIDs.withLock { $0 } == [1])

        list.reset()
        #expect(found.isEmpty)
        load(1)
        await poll(until: { self.loads == 2 }, "The routes weren't read again")
        #expect(reads.regionIDs.withLock { $0 } == [1, 1])
    }

    @Test func `Changing regions replaces the routes`() async throws {
        try readOneRoutePerRegion()
        load(1)
        await poll(until: { self.loads == 1 }, "The routes never loaded")

        load(0)
        #expect(found.isEmpty)
        await poll(until: { self.loads == 2 }, "The new region's routes never loaded")
        #expect(found == ["0_1"])
    }

    /// The first read is held until the second has landed.
    @Test(.timeLimit(.minutes(1)))
    func `A read that ends after the search moved on is dropped`() async throws {
        let late = try item("1_1", "11")
        let current = try item("0_1", "10")
        let gate = DispatchSemaphore(value: 0)
        let lateReadEnded = Mutex(false)
        list.readItems = { _, regionID in
            guard regionID == 1 else { return [current] }
            gate.wait()
            lateReadEnded.withLock { $0 = true }
            return [late]
        }

        load(1)
        load(0)
        await poll(until: { self.loads == 1 }, "The second read never landed")
        gate.signal()
        await poll(until: { lateReadEnded.withLock { $0 } }, "The first read never ended")
        try await Task.sleep(for: .milliseconds(50))

        #expect(loads == 1)
        #expect(found == ["0_1"])
    }

    // MARK: - Matching

    /// 1_8 goes to 45th St, so "4" finds it, but after the routes numbered 4-something.
    @Test func `Routes found by name come before those found by where they go`() async throws {
        let items = [try item("1_4", "4"), try item("1_8", "8", longName: "45th St"), try item("1_14", "14"), try item("1_44", "44")]
        list.readItems = { _, _ in items }
        load(1)
        await poll(until: { self.loads == 1 }, "The routes never loaded")

        #expect(list.routes(matching: "4", excluding: [], limit: 10).map(\.id) == ["1_4", "1_44", "1_8"])
        #expect(list.routes(matching: "4", excluding: ["1_4"], limit: 10).map(\.id) == ["1_44", "1_8"])
        #expect(list.routes(matching: "4", excluding: [], limit: 2).map(\.id) == ["1_4", "1_44"])
        #expect(list.routes(matching: "4", excluding: ["1_4"], limit: 1).map(\.id) == ["1_44"])
    }
}

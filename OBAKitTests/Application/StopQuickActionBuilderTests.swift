//
//  StopQuickActionBuilderTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

/// Which stops the Home Screen quick action menu offers, and what a tapped one opens.
@Suite(.serialized)
struct StopQuickActionBuilderTests {
    private let region = 1
    private let otherRegion = 0
    private let start = Date(timeIntervalSince1970: 1_766_000_000)

    private func stop(_ id: StopID, _ name: String, direction: String? = nil, region: Int? = 1) -> Stop {
        Stop(id: id, name: name, direction: direction, regionIdentifier: region)
    }

    /// `age` is how many minutes before `start` the bookmark was made.
    private func bookmark(_ name: String, stop: Stop, age: Double = 0, region: Int = 1, pinned: Bool = false) -> Bookmark {
        let bookmark = Bookmark(name: name, regionIdentifier: region, stop: stop, dateCreated: start.addingTimeInterval(-age * 60))
        bookmark.isPinned = pinned
        return bookmark
    }

    private func actions(_ bookmarks: [Bookmark], recent: [Stop] = [], region: Int? = 1) -> [StopQuickAction] {
        StopQuickActionBuilder.actions(bookmarks: bookmarks, recentStops: recent, regionID: region)
    }

    // MARK: - Which stops

    /// The home sheet's order, so the menu leads with the bookmarks the app shows first.
    @Test func `Bookmarks come pinned first, then newest first`() {
        let menu = actions([
            bookmark("Old", stop: stop("1_1", "A"), age: 30),
            bookmark("Newest", stop: stop("1_2", "B"), age: 1),
            bookmark("Pinned", stop: stop("1_3", "C"), age: 60, pinned: true),
            bookmark("Middle", stop: stop("1_4", "D"), age: 10)
        ])

        #expect(menu.map(\.title) == ["Pinned", "Newest", "Middle", "Old"])
        #expect(menu.allSatisfy { $0.source == .bookmark })
    }

    @Test func `The menu holds four stops at most, each once`() {
        let shared = stop("1_1", "Shared")
        let bookmarks = [bookmark("Route 40 here", stop: shared, age: 1), bookmark("Shared stop", stop: shared, age: 2)]
            + (3...7).map { bookmark("Stop \($0)", stop: stop("1_\($0)", "S\($0)"), age: Double($0)) }

        let menu = actions(bookmarks)

        #expect(menu.map(\.stopID) == ["1_1", "1_3", "1_4", "1_5"])
        #expect(menu.first?.title == "Route 40 here")
    }

    /// Recent stops stand in for bookmarks only when the region has none, so a
    /// bookmark in another region doesn't keep them out.
    @Test func `Recent stops fill the menu only when the region has no bookmarks`() {
        let recent = [stop("1_8", "Recent A"), stop("1_9", "Recent B")]
        let elsewhere = bookmark("Tampa", stop: stop("0_1", "T", region: 0), region: otherRegion)

        let fallback = actions([elsewhere], recent: recent)
        #expect(fallback.map(\.stopID) == ["1_8", "1_9"])
        #expect(fallback.allSatisfy { $0.source == .recentStop })

        let withBookmark = actions([elsewhere, bookmark("Home", stop: stop("1_1", "A"))], recent: recent)
        #expect(withBookmark.map(\.stopID) == ["1_1"])
    }

    @Test func `Only the current region's stops are offered, and none without a region`() {
        let bookmarks = [
            bookmark("Here", stop: stop("1_1", "A")),
            bookmark("Tampa", stop: stop("0_1", "T", region: 0), region: otherRegion)
        ]
        #expect(actions(bookmarks).map(\.stopID) == ["1_1"])
        #expect(actions(bookmarks, region: otherRegion).map(\.stopID) == ["0_1"])

        let recent = [stop("1_8", "Here"), stop("0_8", "Tampa", region: 0)]
        #expect(actions([], recent: recent).map(\.stopID) == ["1_8"])

        #expect(actions(bookmarks, recent: recent, region: nil).isEmpty)
    }

    @Test func `A region with no bookmarks or recent stops has an empty menu`() {
        #expect(actions([]).isEmpty)
        #expect(actions([bookmark("Tampa", stop: stop("0_1", "T", region: 0), region: otherRegion)]).isEmpty)
    }

    // MARK: - What each item says

    @Test func `A bookmark is titled with the rider's name for it, and the stop's when that's all it has`() throws {
        let pike = stop("1_1", "3rd Ave & Pike St", direction: "S")

        let named = try #require(actions([bookmark("Work", stop: pike)]).first)
        #expect(named.title == "Work")
        #expect(named.subtitle == "3rd Ave & Pike St")

        // The stop's own name, so the direction tells the two sides of the street apart.
        let plain = try #require(actions([bookmark("3rd Ave & Pike St", stop: pike)]).first)
        #expect(plain.title == "3rd Ave & Pike St")
        #expect(plain.subtitle == Formatters.adjectiveFormOfCardinalDirection(.s))

        let blank = try #require(actions([bookmark("  ", stop: stop("1_2", "Pine St"))]).first)
        #expect(blank.title == "Pine St")
        #expect(blank.subtitle == nil)
    }

    @Test func `A recent stop is titled with its name, and its direction when it has one`() {
        let menu = actions([], recent: [stop("1_1", "Pike St", direction: "N"), stop("1_2", "Pine St")])

        #expect(menu.map(\.title) == ["Pike St", "Pine St"])
        #expect(menu.map(\.subtitle) == [Formatters.adjectiveFormOfCardinalDirection(.n), nil])
    }

    // MARK: - Opening an item

    @Test func `An item carries its stop and region, and opens them`() throws {
        let action = try #require(actions([bookmark("Work", stop: stop("1_1", "Pike St"))]).first)
        let item = action.shortcutItem

        #expect(item.type == StopQuickAction.type)
        #expect(item.localizedTitle == "Work")
        #expect(item.localizedSubtitle == "Pike St")
        #expect(StopQuickAction.destination(type: item.type, userInfo: item.userInfo as [String: Any]?) ==
                AppLinksRouter.StopDestination(stopID: "1_1", regionID: region))
    }

    /// The menu can hold items an older version published (#182).
    @Test func `An item of another type, or missing its stop or region, opens nothing`() {
        let complete: [String: Any] = ["stopID": "1_1", "regionID": 1]
        #expect(StopQuickAction.destination(type: StopQuickAction.type, userInfo: complete) != nil)

        #expect(StopQuickAction.destination(type: "org.onebusaway.iphone.stop", userInfo: complete) == nil)
        #expect(StopQuickAction.destination(type: StopQuickAction.type, userInfo: ["regionID": 1]) == nil)
        #expect(StopQuickAction.destination(type: StopQuickAction.type, userInfo: ["stopID": "", "regionID": 1]) == nil)
        #expect(StopQuickAction.destination(type: StopQuickAction.type, userInfo: ["stopID": "1_1"]) == nil)
        #expect(StopQuickAction.destination(type: StopQuickAction.type, userInfo: nil) == nil)
    }
}

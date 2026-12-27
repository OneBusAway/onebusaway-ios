//
//  WidgetBookmarkGroupCatalogTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

/// The bookmarks widget's group setting: what it offers, and what a widget
/// set to each choice shows.
@Suite(.serialized)
@MainActor
struct WidgetBookmarkGroupCatalogTests {
    private let region = Fixtures.pugetSoundRegion.regionIdentifier
    private let stop: Stop

    /// Out of order on purpose: the Bookmarks tab sorts by `sortOrder`.
    private let work = BookmarkGroup(name: "Work", sortOrder: 1)
    private let home = BookmarkGroup(name: "Home", sortOrder: 0)

    init() throws {
        stop = try #require(try Fixtures.loadSomeStops().first)
    }

    private func bookmark(
        _ name: String,
        in group: BookmarkGroup?,
        sortOrder: Int,
        isFavorite: Bool = true,
        regionIdentifier: Int? = nil
    ) -> Bookmark {
        let bookmark = Bookmark(name: name, regionIdentifier: regionIdentifier ?? region, stop: stop)
        bookmark.groupID = group?.id
        bookmark.sortOrder = sortOrder
        bookmark.isFavorite = isFavorite
        return bookmark
    }

    /// Stored in no particular order, with one bookmark that isn't in the
    /// widget and one from another region in Home.
    private var storedBookmarks: [Bookmark] {
        [
            bookmark("Ungrouped 2", in: nil, sortOrder: 1),
            bookmark("Work 2", in: work, sortOrder: 1),
            bookmark("Not in widget", in: home, sortOrder: 2, isFavorite: false),
            bookmark("Home 1", in: home, sortOrder: 0),
            bookmark("Other region", in: home, sortOrder: 3, regionIdentifier: region + 1),
            bookmark("Ungrouped 1", in: nil, sortOrder: 0),
            bookmark("Work 1", in: work, sortOrder: 0),
        ]
    }

    /// The names shown, or nil when the widget asks for another group.
    private func shownNames(groupID: UUID?, bookmarks: [Bookmark]? = nil, groups: [BookmarkGroup]? = nil) -> [String]? {
        let selection = WidgetBookmarkGroupCatalog.favorites(
            inGroup: groupID,
            bookmarks: bookmarks ?? storedBookmarks,
            groups: groups ?? [work, home],
            regionIdentifier: region
        )
        guard case .bookmarks(let shown) = selection else { return nil }
        return shown.map(\.name)
    }

    // MARK: - What a widget shows

    /// The default, and what every widget showed before groups could be chosen.
    @Test func `All Bookmarks shows each group's favorites in the Bookmarks tab's order, then the ungrouped ones`() {
        let names = shownNames(groupID: nil)
        #expect(names == ["Home 1", "Work 1", "Work 2", "Ungrouped 1", "Ungrouped 2"])
    }

    @Test func `A widget set to a group shows only that group's favorites in this region`() {
        let workNames = shownNames(groupID: work.id)
        #expect(workNames == ["Work 1", "Work 2"])

        let homeNames = shownNames(groupID: home.id)
        #expect(homeNames == ["Home 1"])
    }

    /// A deleted group must not fall back to All Bookmarks: the rider chose
    /// that widget's bookmarks, and would read times for stops they didn't pick.
    @Test func `A deleted group asks for another group instead of showing other bookmarks`() {
        let deleted = BookmarkGroup(name: "Weekend", sortOrder: 2)
        let orphaned = bookmark("Weekend 1", in: deleted, sortOrder: 0)

        let names = shownNames(groupID: deleted.id, bookmarks: storedBookmarks + [orphaned])
        #expect(names == nil)
    }

    /// An empty group is still the rider's choice: the widget says how to add
    /// a bookmark to it, rather than asking for another group.
    @Test func `A group with nothing to show in this region is empty, not missing`() {
        let weekend = BookmarkGroup(name: "Weekend", sortOrder: 2)
        let bookmarks = storedBookmarks + [
            bookmark("Weekend off", in: weekend, sortOrder: 0, isFavorite: false),
            bookmark("Weekend away", in: weekend, sortOrder: 1, regionIdentifier: region + 1),
        ]

        let names = shownNames(groupID: weekend.id, bookmarks: bookmarks, groups: [work, home, weekend])
        #expect(names == [])
    }

    @Test func `An individual widget favorite has its own identity and selection`() throws {
        let bookmarks = storedBookmarks
        let chosen = try #require(bookmarks.first { $0.name == "Work 2" })
        let option = WidgetBookmarkGroupCatalog.Option.bookmark(id: chosen.id, name: chosen.name, stopName: chosen.stop.name)
        let options = WidgetBookmarkGroupCatalog.suggestedOptions(groups: [work, home], bookmarks: bookmarks, regionIdentifier: region)
        let offeredIDs = options.compactMap { WidgetBookmarkGroupCatalog.bookmarkID(forIdentifier: $0.identifier) }

        #expect(Set(offeredIDs) == Set(bookmarks.filter { $0.isFavorite && $0.regionIdentifier == region }.map(\.id)))
        #expect(WidgetBookmarkGroupCatalog.groupID(forIdentifier: option.identifier) == nil)
        #expect(WidgetBookmarkGroupCatalog.options(for: [option.identifier, work.id.uuidString], groups: [work, home], bookmarks: bookmarks, regionIdentifier: region) == [option, .group(id: work.id, name: "Work")])

        let selection = WidgetBookmarkGroupCatalog.favorites(inGroup: nil, bookmarks: bookmarks, groups: [work, home], regionIdentifier: region, bookmarkID: chosen.id)
        guard case .bookmarks(let shown) = selection else {
            Issue.record("Expected the selected favorite")
            return
        }
        #expect(shown.map(\.id) == [chosen.id])
    }

    @Test func `An unavailable individual favorite does not switch the widget to a different bookmark`() throws {
        let bookmarks = storedBookmarks
        let hidden = try #require(bookmarks.first { !$0.isFavorite })
        let outside = try #require(bookmarks.first { $0.regionIdentifier != region })
        let deleted = UUID()

        for id in [hidden.id, outside.id, deleted] {
            let option = WidgetBookmarkGroupCatalog.Option.missingBookmark(id: id)
            #expect(WidgetBookmarkGroupCatalog.options(for: [option.identifier], groups: [work, home], bookmarks: bookmarks, regionIdentifier: region) == [option])
            let selection = WidgetBookmarkGroupCatalog.favorites(inGroup: nil, bookmarks: bookmarks, groups: [work, home], regionIdentifier: region, bookmarkID: id)
            if case .missingBookmark = selection {
                continue
            }
            Issue.record("Expected the widget to ask for another favorite")
        }
    }

    // MARK: - What the settings offer

    @Test func `The settings offer All Bookmarks first, then each group in the Bookmarks tab's order`() {
        let options = WidgetBookmarkGroupCatalog.suggestedOptions(groups: [work, home])
        #expect(options == [
            .allBookmarks,
            .group(id: home.id, name: "Home"),
            .group(id: work.id, name: "Work"),
        ])

        #expect(WidgetBookmarkGroupCatalog.suggestedOptions(groups: []) == [.allBookmarks])
    }

    /// WidgetKit looks a widget's saved choice up again by identifier before
    /// each timeline. A renamed group comes back with its new name.
    @Test func `Saved choices resolve to their groups' current names, in the order asked`() {
        let renamedWork = BookmarkGroup(name: "Office", id: work.id, sortOrder: work.sortOrder)
        let identifiers = [work.id.uuidString, WidgetBookmarkGroupCatalog.allBookmarksIdentifier, home.id.uuidString, "not a group"]

        let options = WidgetBookmarkGroupCatalog.options(for: identifiers, groups: [renamedWork, home])
        #expect(options == [
            .group(id: work.id, name: "Office"),
            .allBookmarks,
            .group(id: home.id, name: "Home"),
        ])
    }

    /// A choice WidgetKit can't look up reaches the widget as no choice, which
    /// reads as All Bookmarks, so a deleted group must still resolve. Its ID
    /// then leads the widget to ask for another group.
    @Test func `A saved choice of a deleted group resolves, and the widget asks for another group`() {
        let deleted = UUID()

        let options = WidgetBookmarkGroupCatalog.options(for: [deleted.uuidString], groups: [work, home])
        #expect(options == [.missingGroup(id: deleted)])

        let groupID = WidgetBookmarkGroupCatalog.groupID(forIdentifier: options.first?.identifier)
        #expect(groupID == deleted)
        #expect(shownNames(groupID: groupID) == nil)
    }

    @Test func `A choice's identifier names its group, and All Bookmarks names none`() {
        let allBookmarksIdentifier = WidgetBookmarkGroupCatalog.Option.allBookmarks.identifier
        #expect(WidgetBookmarkGroupCatalog.groupID(forIdentifier: allBookmarksIdentifier) == nil)
        #expect(WidgetBookmarkGroupCatalog.groupID(forIdentifier: nil) == nil)

        let workIdentifier = WidgetBookmarkGroupCatalog.Option.group(id: work.id, name: "Work").identifier
        #expect(WidgetBookmarkGroupCatalog.groupID(forIdentifier: workIdentifier) == work.id)
    }
}

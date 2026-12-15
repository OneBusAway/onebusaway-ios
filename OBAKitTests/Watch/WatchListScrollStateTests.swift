//
//  WatchListScrollStateTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

@Suite
struct WatchListScrollStateTests {

    @Test func `loading to loaded binds focus immediately on first item`() {
        var state = WatchListScrollState<String>()

        let whileLoading = state.update(items: [], isLoaded: false)
        #expect(!whileLoading)
        #expect(!state.isFocusBound)
        #expect(state.focusedItemID == nil)

        let shouldBind = state.update(items: ["trip-1", "trip-2", "trip-3"], isLoaded: true)
        #expect(shouldBind)
        #expect(state.isFocusBound)
        #expect(state.focusedItemID == "trip-1")
        #expect(state.anchorIndex == 0)
    }

    @Test func `poller updates preserve visible anchor without re-stealing focus`() {
        var state = WatchListScrollState<String>()
        _ = state.update(items: ["a", "b", "c", "d", "e"], isLoaded: true)

        state.rowAppeared("c")
        state.rowAppeared("d")
        state.rowAppeared("e")
        #expect(state.focusedItemID == "d")
        #expect(state.anchorIndex == 3)

        // Poller update drops "a" and shifts "d" from index 3 to index 2.
        let shouldRebind = state.update(items: ["b", "c", "d", "e", "f"], isLoaded: true)
        #expect(!shouldRebind)
        #expect(state.isFocusBound)
        #expect(state.focusedItemID == "d")
        #expect(state.anchorIndex == 2)
    }

    @Test func `pull to refresh preserves anchor across loading transition and rebinds focus`() {
        var state = WatchListScrollState<String>()
        _ = state.update(items: ["a", "b", "c"], isLoaded: true)
        state.selectItem("c")
        #expect(state.focusedItemID == "c")

        state.beginRefresh()
        let duringRefresh = state.update(items: [], isLoaded: false)
        state.rowDisappeared("c")
        #expect(!duringRefresh)
        #expect(state.focusedItemID == "c")

        let shouldRebind = state.update(items: ["a", "b", "c", "d"], isLoaded: true)
        #expect(shouldRebind)
        #expect(state.isFocusBound)
        #expect(state.focusedItemID == "c")
        #expect(state.anchorIndex == 2)
    }

    @Test func `in-place refresh completion rebinds focus cleanly`() {
        var state = WatchListScrollState<String>()
        _ = state.update(items: ["a", "b"], isLoaded: true)
        state.selectItem("b")

        state.beginRefresh()
        let shouldRebind = state.endRefresh(isLoaded: true)
        #expect(shouldRebind)
        #expect(state.focusedItemID == "b")
        #expect(state.anchorIndex == 1)
    }

    @Test func `departed anchor clamps safely to nearest valid index`() {
        var state = WatchListScrollState<String>()
        _ = state.update(items: ["a", "b", "c"], isLoaded: true)

        state.selectItem("c")
        #expect(state.anchorIndex == 2)

        _ = state.update(items: ["a", "b"], isLoaded: true)
        #expect(state.focusedItemID == "b")
        #expect(state.anchorIndex == 1)
    }

    @Test func `first row visible keeps anchor at top across pre-rendered rows and refresh`() {
        var state = WatchListScrollState<String>()
        _ = state.update(items: ["a", "b", "c", "d", "e"], isLoaded: true)

        // Pre-rendered rows appearing alongside row 0 must keep anchor at index 0.
        state.rowAppeared("a")
        state.rowAppeared("b")
        state.rowAppeared("c")
        state.rowAppeared("d")
        #expect(state.anchorIndex == 0)
        #expect(state.focusedItemID == "a")

        // Pull-to-refresh at the top stays at index 0 even when new rows are prepended.
        state.beginRefresh()
        let shouldRebind = state.update(items: ["new-0", "a", "b", "c"], isLoaded: true)
        #expect(shouldRebind)
        #expect(state.anchorIndex == 0)
        #expect(state.focusedItemID == "new-0")
    }

    @Test func `refresh ending unloaded clears stale IDs and allows focus rebind on reload`() {
        var state = WatchListScrollState<String>()
        _ = state.update(items: ["a", "b"], isLoaded: true)
        #expect(state.isFocusBound)

        state.beginRefresh()
        _ = state.update(items: [], isLoaded: false)
        let shouldBindOnFailure = state.endRefresh(isLoaded: false)
        #expect(!shouldBindOnFailure)
        #expect(!state.isFocusBound)
        #expect(state.itemIDs.isEmpty)

        let shouldBindOnRecovery = state.update(items: ["c"], isLoaded: true)
        #expect(shouldBindOnRecovery)
        #expect(state.isFocusBound)
        #expect(state.focusedItemID == "c")
    }
}

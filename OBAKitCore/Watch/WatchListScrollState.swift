//
//  WatchListScrollState.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// Tracks focused row identity, visible scroll anchor, and focus stability
/// across `.loading` -> `.loaded`, poller updates, and pull-to-refresh
/// transitions in watchOS list views while letting SwiftUI `List` handle
/// native Digital Crown scrolling.
public struct WatchListScrollState<ItemID: Hashable & Sendable>: Equatable, Sendable {
    public private(set) var itemIDs: [ItemID] = []
    public private(set) var focusedItemID: ItemID?
    public private(set) var anchorIndex: Int = 0
    public private(set) var isFocusBound: Bool = false
    public private(set) var isRefreshing: Bool = false

    private var visibleItemIDs: Set<ItemID> = []

    public init() {}

    /// Updates the tracked item order and focus state when the view's phase updates.
    ///
    /// - Returns: `true` if the view should bind or re-assert SwiftUI focus
    ///   (e.g. entering `.loaded` from `.loading` or finishing pull-to-refresh),
    ///   `false` on routine in-place poller updates where VoiceOver and Crown
    ///   focus are already attached.
    @discardableResult
    public mutating func update(items newIDs: [ItemID], isLoaded: Bool) -> Bool {
        guard isLoaded else {
            if !isRefreshing {
                itemIDs = []
                focusedItemID = nil
                anchorIndex = 0
                visibleItemIDs.removeAll()
            }
            isFocusBound = false
            return false
        }

        let wasBound = isFocusBound
        let previousFocus = focusedItemID
        let previousIndex = anchorIndex

        itemIDs = newIDs
        visibleItemIDs = visibleItemIDs.intersection(newIDs)
        isFocusBound = !newIDs.isEmpty

        if newIDs.isEmpty {
            focusedItemID = nil
            anchorIndex = 0
        } else if previousIndex == 0 {
            focusedItemID = newIDs[0]
            anchorIndex = 0
        } else if let previousFocus, let preservedIndex = newIDs.firstIndex(of: previousFocus) {
            focusedItemID = previousFocus
            anchorIndex = preservedIndex
        } else {
            let clampedIndex = min(max(0, previousIndex), newIDs.count - 1)
            focusedItemID = newIDs[clampedIndex]
            anchorIndex = clampedIndex
        }

        let finishedRefresh = isRefreshing
        if finishedRefresh {
            isRefreshing = false
        }

        return (!wasBound && isFocusBound) || finishedRefresh
    }

    /// Marks the start of a pull-to-refresh gesture so the current scroll anchor
    /// survives transient loading states.
    public mutating func beginRefresh() {
        isRefreshing = true
    }

    /// Marks pull-to-refresh completion when the underlying data did not transition
    /// through a phase replacement (e.g., refreshed in place).
    ///
    /// - Returns: `true` when focus should be re-bound onto the list.
    @discardableResult
    public mutating func endRefresh(isLoaded: Bool) -> Bool {
        isRefreshing = false
        guard isLoaded, !itemIDs.isEmpty else {
            if !isLoaded {
                itemIDs = []
                focusedItemID = nil
                anchorIndex = 0
                visibleItemIDs.removeAll()
            }
            isFocusBound = false
            return false
        }
        isFocusBound = true
        return true
    }

    /// Records that a row became visible during native Crown, touch, or
    /// VoiceOver scrolling so its position survives refreshes.
    public mutating func rowAppeared(_ id: ItemID) {
        guard !isRefreshing, itemIDs.contains(id) else { return }
        visibleItemIDs.insert(id)
        updateAnchorFromVisibleRows()
    }

    /// Records that a row left the viewport during native scrolling.
    public mutating func rowDisappeared(_ id: ItemID) {
        guard !isRefreshing else { return }
        visibleItemIDs.remove(id)
        updateAnchorFromVisibleRows()
    }

    /// Records a tapped item so subsequent poller updates or refreshes
    /// preserve it.
    public mutating func selectItem(_ id: ItemID) {
        guard let index = itemIDs.firstIndex(of: id) else { return }
        focusedItemID = id
        anchorIndex = index
    }

    private mutating func updateAnchorFromVisibleRows() {
        let visibleIndices = itemIDs.indices.filter { visibleItemIDs.contains(itemIDs[$0]) }
        guard !visibleIndices.isEmpty else { return }
        // Keep the anchor at row 0 whenever the first row is visible so pre-rendered
        // rows ahead of the viewport do not pull the list away from the top on refresh.
        if visibleIndices.first == 0 {
            focusedItemID = itemIDs[0]
            anchorIndex = 0
            return
        }
        let middle = visibleIndices[visibleIndices.count / 2]
        focusedItemID = itemIDs[middle]
        anchorIndex = middle
    }
}

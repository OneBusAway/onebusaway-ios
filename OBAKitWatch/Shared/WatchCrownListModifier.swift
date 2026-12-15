//
//  WatchCrownListModifier.swift
//  OBAKitWatch
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// Binds SwiftUI focus and scroll-position persistence onto a watchOS `List`
/// across `.loading` -> `.loaded` transitions, poller updates, and
/// pull-to-refresh while leaving Digital Crown scrolling native to `List`.
struct WatchCrownScrollContainer<ItemID: Hashable & Sendable, Content: View>: View {
    let itemIDs: [ItemID]
    let isLoaded: Bool
    @ViewBuilder let content: (_ isListFocused: FocusState<Bool>.Binding, _ scrollState: Binding<WatchListScrollState<ItemID>>) -> Content

    @FocusState private var isListFocused: Bool
    @State private var scrollState = WatchListScrollState<ItemID>()

    init(
        itemIDs: [ItemID],
        isLoaded: Bool,
        @ViewBuilder content: @escaping (_ isListFocused: FocusState<Bool>.Binding, _ scrollState: Binding<WatchListScrollState<ItemID>>) -> Content
    ) {
        self.itemIDs = itemIDs
        self.isLoaded = isLoaded
        self.content = content
    }

    var body: some View {
        ScrollViewReader { proxy in
            content($isListFocused, $scrollState)
                .onAppear {
                    syncScrollState(proxy: proxy)
                }
                .onChange(of: isLoaded) { _, _ in
                    syncScrollState(proxy: proxy)
                }
                .onChange(of: itemIDs) { _, _ in
                    syncScrollState(proxy: proxy)
                }
        }
    }

    private func syncScrollState(proxy: ScrollViewProxy) {
        let shouldBindFocus = scrollState.update(items: itemIDs, isLoaded: isLoaded)
        guard shouldBindFocus else { return }

        let restoreAnchor = scrollState.anchorIndex > 0 ? scrollState.focusedItemID : nil
        Task { @MainActor in
            isListFocused = true
            if let restoreAnchor {
                proxy.scrollTo(restoreAnchor, anchor: .center)
            }
        }
    }
}

extension View {
    /// Attaches SwiftUI focus and optional pull-to-refresh focus/anchor
    /// restoration onto a watchOS `List`.
    func watchCrownList<ItemID: Hashable & Sendable>(
        isFocused: FocusState<Bool>.Binding,
        scrollState: Binding<WatchListScrollState<ItemID>>,
        isLoaded: @escaping () -> Bool = { true },
        onRefresh: (() async -> Void)? = nil
    ) -> some View {
        self
            .focused(isFocused)
            .defaultFocus(isFocused, true)
            .modifier(WatchOptionalRefreshableModifier(
                isFocused: isFocused,
                scrollState: scrollState,
                isLoaded: isLoaded,
                onRefresh: onRefresh
            ))
    }

    /// Tracks row identity, tap focus, and viewport visibility so native
    /// Crown or touch scroll positions survive refreshes.
    func watchCrownRow<ItemID: Hashable & Sendable>(
        id: ItemID,
        scrollState: Binding<WatchListScrollState<ItemID>>
    ) -> some View {
        self
            .id(id)
            .simultaneousGesture(TapGesture().onEnded {
                scrollState.wrappedValue.selectItem(id)
            })
            .onAppear {
                scrollState.wrappedValue.rowAppeared(id)
            }
            .onDisappear {
                scrollState.wrappedValue.rowDisappeared(id)
            }
    }
}

private struct WatchOptionalRefreshableModifier<ItemID: Hashable & Sendable>: ViewModifier {
    let isFocused: FocusState<Bool>.Binding
    @Binding var scrollState: WatchListScrollState<ItemID>
    let isLoaded: () -> Bool
    let onRefresh: (() async -> Void)?

    func body(content: Content) -> some View {
        if let onRefresh {
            content.refreshable {
                scrollState.beginRefresh()
                await onRefresh()
                if scrollState.endRefresh(isLoaded: isLoaded()) {
                    isFocused.wrappedValue = true
                }
            }
        } else {
            content
        }
    }
}

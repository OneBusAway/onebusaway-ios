//
//  BookmarkWidgetRefresher.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import WidgetKit
import OBAKitCore

/// Reloads the bookmarks widget's timeline whenever the bookmark set changes,
/// from wherever it changed.
///
/// The widget renders bookmarks, so it goes stale the moment one is added,
/// deleted, or pinned. Five places in the app perform those writes — the
/// Bookmarks tab, the Bookmarks index sheet, the home sheet's bookmarks
/// section, Manage Bookmarks, and the stop page's add-bookmark flow — and
/// asking each of them to remember a widget call is how they came to disagree
/// in the first place. Observing the store's own `.bookmarksDidChange` instead
/// means a new surface gets this for free and cannot forget it.
///
/// Deliberately app-scoped: the widget must be refreshed even when the screen
/// that made the change has already gone away, so this outlives every view
/// controller. `Application` creates it eagerly for exactly that reason.
///
/// This is not the whole story for widget freshness — `BookmarksViewController`
/// separately reloads on each completed arrival-data batch, which is what keeps
/// the *times* current. This type covers changes to the bookmark set itself.
///
/// It also reloads both the widget timeline and the Bookmark control when the
/// persisted region changes, since each only lists bookmarks in the current
/// region. Those reloads come from
/// `ResolvedRegionPersister.onRegionIdentifierChanged`, which `Application`
/// wires to `reloadForRegionChange()`.
@MainActor
final class BookmarkWidgetRefresher {

    /// The default action invoked to reload a widget kind. Overridden in tests to spy on
    /// reloads without invoking `WidgetCenter`.
    static var defaultReloadKind: (String) -> Void = { WidgetCenter.shared.reloadTimelines(ofKind: $0) }

    /// The default action invoked to reload all registered controls. Overridden in tests
    /// to spy on reloads without invoking `ControlCenter`.
    static var defaultReloadControls: () -> Void = {
        for kind in WidgetKinds.controlKinds {
            ControlCenter.shared.reloadControls(ofKind: kind)
        }
    }

    private let reloadControls: () -> Void

    /// Invoked instead of `WidgetCenter` when set. Tests inject a spy here;
    /// production leaves both nil and reloads for real.
    private let reload: (() -> Void)?
    private let reloadKind: ((String) -> Void)?

    /// Observes `NotificationCenter.default` because that is where
    /// `UserDefaultsStore` posts — see its `delete(bookmark:)`, `setPinned(_:for:)`,
    /// and `add(_:to:index:)`. Selector-based observation is auto-removed on
    /// dealloc, so no token/deinit is needed.
    init(reload: (() -> Void)? = nil, reloadControls: @escaping () -> Void = { BookmarkWidgetRefresher.defaultReloadControls() }) {
        self.reload = reload
        self.reloadKind = nil
        self.reloadControls = reloadControls

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(bookmarksDidChange),
            name: .bookmarksDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(bookmarkGroupsDidChange),
            name: .bookmarkGroupsDidChange,
            object: nil
        )
    }

    init(reloadKind: @escaping (String) -> Void, reloadControls: @escaping () -> Void = { BookmarkWidgetRefresher.defaultReloadControls() }) {
        self.reload = nil
        self.reloadKind = reloadKind
        self.reloadControls = reloadControls

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(bookmarksDidChange),
            name: .bookmarksDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(bookmarkGroupsDidChange),
            name: .bookmarkGroupsDidChange,
            object: nil
        )
    }

    /// `.bookmarksDidChange` may be posted off the main actor, so hop rather than
    /// assuming the poster's isolation — the same pattern `MapStopsObserver` and
    /// `HomeBookmarksSectionModel` use for this notification.
    @objc private nonisolated func bookmarksDidChange() {
        Task { @MainActor in
            self.reloadTimelines()
            self.reloadControls()
        }
    }

    /// Group edits or reordering can change which bookmark appears first in display order.
    @objc private nonisolated func bookmarkGroupsDidChange() {
        Task { @MainActor in
            self.reloadControls()
        }
    }

    func reloadTimelines() {
        if let reload {
            reload()
            return
        }
        if let reloadKind {
            Self.reloadAllTimelines(using: reloadKind)
            return
        }
        Self.reloadAllTimelines()
    }

    /// Reloads everything that reads the persisted region: the bookmarks widget
    /// and the Bookmark control, which list its bookmarks (#2372), and the nearby
    /// stops widget, which bookmark changes leave alone.
    func reloadForRegionChange() {
        reloadTimelines()
        (reloadKind ?? Self.defaultReloadKind)(WidgetKinds.nearbyStopsWidget)
        reloadBookmarkControls()
    }

    /// Reloads the Control Center / Lock Screen / Action button Bookmark control.
    /// Called on bookmark edits and when the persisted region changes (#2006).
    func reloadBookmarkControls() {
        reloadControls()
    }

    static func reloadAllTimelines(
        using reloadKind: (String) -> Void = defaultReloadKind
    ) {
        for kind in WidgetKinds.timelineKinds {
            reloadKind(kind)
        }
    }
}

//
//  RootInterfaceSwap.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import UIKit

/// Replaces a window's root view controller mid-session.
///
/// In the map panel experience the old root is presenting the floating sheet, with More or
/// Settings stacked on it. Whether assigning `window.rootViewController` takes that chain down
/// is up to UIKit (the iOS 27 simulator does), so the chain is dismissed here first, and the
/// new root is built and installed once nothing of the old one is on screen. For the map panel
/// the floating sheet is dismissed through SwiftUI state before UIKit takes down the rest, even
/// when nothing is presented yet.
public enum RootInterfaceSwap {

    private final class PendingSwap {
        weak var oldRoot: UIViewController?
        weak var presented: UIViewController?
        var makeRoot: () -> UIViewController
        var completions: [() -> Void]
        /// True while the map panel's `dismissFloatingSheet()` runs, before any UIKit dismissal.
        var awaitsPanelSheet = false

        /// Whether the old root is still the one this swap is taking down: the panel's sheet
        /// dismissal is running, or the presentation being dismissed is still on screen.
        var isStillPending: Bool {
            guard let oldRoot else { return false }
            if awaitsPanelSheet { return true }
            guard let presented else { return false }
            return oldRoot.presentedViewController === presented
        }

        init(
            oldRoot: UIViewController,
            presented: UIViewController?,
            makeRoot: @escaping () -> UIViewController,
            completions: [() -> Void]
        ) {
            self.oldRoot = oldRoot
            self.presented = presented
            self.makeRoot = makeRoot
            self.completions = completions
        }
    }

    private final class DeferredSwap {
        var makeRoot: (() -> UIViewController)?
        var completions: [() -> Void] = []
    }

    /// Windows that currently have a dismissal in flight. Back-to-back calls
    /// coalesce onto the existing dismissal instead of calling `dismiss` again
    /// while the first is still running, which UIKit can drop without firing
    /// the second completion (#1731).
    private static let inFlight = NSMapTable<UIWindow, PendingSwap>.weakToStrongObjects()

    /// Windows currently draining completion callbacks. Re-entrant reloads
    /// triggered by a completion are queued behind the remaining callbacks so
    /// completions stay in strict FIFO order and see the root they expected.
    private static let draining = NSMapTable<UIWindow, DeferredSwap>.weakToStrongObjects()

    /// Dismisses everything the window's current root presents, then installs the root that
    /// `makeRoot` builds.
    ///
    /// If another call arrives for the same window while a dismissal is already in flight,
    /// the reload is coalesced: only the latest `makeRoot` is called once the dismissal finishes,
    /// and every caller's `completion` runs in order after the new root is in place.
    ///
    /// - Parameters:
    ///   - window: The window whose root is replaced.
    ///   - makeRoot: Builds the new root. Called once the old chain is gone, so the new root
    ///     is never created while the old one is still on screen.
    ///   - completion: Called after the new root is in place: at once when the old root presents
    ///     nothing and is not the map panel, otherwise once the dismissal finishes.
    public static func replaceRoot(
        of window: UIWindow,
        with makeRoot: @escaping () -> UIViewController,
        completion: (() -> Void)? = nil
    ) {
        if let deferred = draining.object(forKey: window) {
            deferred.makeRoot = makeRoot
            if let completion {
                deferred.completions.append(completion)
            }
            return
        }

        performReplaceRoot(
            of: window,
            with: makeRoot,
            completions: completion.map { [$0] } ?? []
        )
    }

    private static func performReplaceRoot(
        of window: UIWindow,
        with makeRoot: @escaping () -> UIViewController,
        completions newCompletions: [() -> Void]
    ) {
        var completions: [() -> Void] = []

        if let existing = inFlight.object(forKey: window) {
            if existing.isStillPending, window.rootViewController === existing.oldRoot {
                existing.makeRoot = makeRoot
                existing.completions.append(contentsOf: newCompletions)
                return
            }

            // The prior dismissal's root or presentation is gone (for example,
            // if UIKit dropped a dismissal completion). Evict the stale entry so later
            // swaps are never wedged, and carry its pending completions forward.
            inFlight.removeObject(forKey: window)
            completions = existing.completions
        }

        completions.append(contentsOf: newCompletions)

        guard let oldRoot = window.rootViewController else {
            install(makeRoot, on: window, completions: completions)
            return
        }

        // The map panel's floating sheet goes first, through SwiftUI state (#2266): UIKit
        // yanking it lets SwiftUI re-present it from the departing host, which keeps the
        // panel, its host and its coordinator alive. It goes even when nothing is presented
        // yet, so a panel swapped away before its first presentation never presents the sheet.
        if let panel = oldRoot as? MapPanelRootController {
            let pending = PendingSwap(
                oldRoot: panel,
                presented: panel.presentedViewController,
                makeRoot: makeRoot,
                completions: completions
            )
            pending.awaitsPanelSheet = true
            inFlight.setObject(pending, forKey: window)
            Task {
                await panel.dismissFloatingSheet()
                pending.awaitsPanelSheet = false
                if let presented = panel.presentedViewController {
                    pending.presented = presented
                    panel.dismiss(animated: false) { finish(pending, on: window) }
                } else {
                    finish(pending, on: window)
                }
            }
            return
        }

        guard let presented = oldRoot.presentedViewController else {
            install(makeRoot, on: window, completions: completions)
            return
        }

        let pending = PendingSwap(
            oldRoot: oldRoot,
            presented: presented,
            makeRoot: makeRoot,
            completions: completions
        )
        inFlight.setObject(pending, forKey: window)
        oldRoot.dismiss(animated: false) { finish(pending, on: window) }
    }

    /// Installs `pending`'s root, unless a later swap has since replaced it.
    private static func finish(_ pending: PendingSwap, on window: UIWindow) {
        guard inFlight.object(forKey: window) === pending else { return }
        inFlight.removeObject(forKey: window)
        install(pending.makeRoot, on: window, completions: pending.completions)
    }

    private static func install(
        _ makeRoot: () -> UIViewController,
        on window: UIWindow,
        completions: [() -> Void]
    ) {
        window.rootViewController = makeRoot()
        guard !completions.isEmpty else { return }

        let deferred = DeferredSwap()
        draining.setObject(deferred, forKey: window)
        for callback in completions {
            callback()
        }
        draining.removeObject(forKey: window)

        if let nextMakeRoot = deferred.makeRoot {
            performReplaceRoot(of: window, with: nextMakeRoot, completions: deferred.completions)
        }
    }
}

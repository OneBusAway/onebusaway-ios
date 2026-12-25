//
//  Application+ExternalNavigation.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import UIKit
import OBAKitCore

extension Application {
    /// Calls `push` with a controller that a stop or trip page can be pushed from,
    /// for navigation that starts outside the visible UI: deep links, push
    /// notifications, and the cold-launch drain.
    ///
    /// `topViewController` is often a modal with no navigation controller (the
    /// weather popup, a TipKit popover, an alert). Pushing from one trips
    /// `ViewRouter.navigate(to:from:)`'s assert in debug and does nothing in
    /// release. The rider asked for this page from outside the app, so close
    /// the whole presentation stack and push onto the tab underneath.
    ///
    /// In map-panel mode, `pushStopFromOutside` routes directly to the floating sheet
    /// coordinator, while classic mode unwinds modals and pushes onto the tab navigation stack.
    ///
    /// UIKit ignores a `dismiss` issued while a presentation or dismissal is still
    /// animating, and never calls its completion, so a call that lands mid-transition
    /// (a cold-launch popup still sliding in, a second link right behind the first)
    /// waits for that transition and tries again.
    ///
    /// - Parameter afterDismissal: runs once a dismissal started here has finished,
    ///   whether or not `push` could then be called.
    /// - Returns: true when `push` waits on a dismissal, so `topViewController` is
    ///   still the outgoing modal and nothing else should be presented from it yet.
    @MainActor
    @discardableResult
    func withPushableTopViewController(
        _ push: @escaping @MainActor (UIViewController) -> Void,
        afterDismissal: (@MainActor () -> Void)? = nil
    ) -> Bool {
        withTopViewController(where: { $0.navigationController != nil }, push, afterDismissal: afterDismissal)
    }

    /// Calls `show` once nothing is presented over the root UI, for a page the
    /// classic tab root shows itself: the trip planner, or a route on the Map tab.
    ///
    /// Those open as panels on the Map tab, so anything presented over the tabs
    /// covers them, and the rider sees nothing happen. `withPushableTopViewController`
    /// would leave a modal with a navigation controller of its own, such as
    /// Settings, where it is, so here the whole presentation stack closes first,
    /// the same way. With nothing presented, `show` runs at once.
    ///
    /// - Returns: true when `show` waits on a dismissal.
    @MainActor
    @discardableResult
    func withUncoveredRoot(_ show: @escaping @MainActor () -> Void) -> Bool {
        guard let top = topViewController, Self.basePresenter(of: top) != nil else {
            show()
            return false
        }
        return withTopViewController(where: { Self.basePresenter(of: $0) == nil }, { _ in show() })
    }

    /// For `withUncoveredRoot`'s callers: whether the page `request` asked for
    /// is still wanted once the modal over the root UI has closed, which can be
    /// after `request` has ended. It is, unless a newer request cancelled
    /// `request` or the region is no longer `regionID`.
    ///
    /// - Parameter request: the task asking, read inside its own body, where it
    ///   is still the current request: each newer one cancels it first.
    @MainActor
    func isStillWanted(_ request: Task<Void, Never>?, regionID: Int) -> @MainActor () -> Bool {
        { [weak self] in
            guard let self, let request, !request.isCancelled else { return false }
            return self.currentRegion?.regionIdentifier == regionID
        }
    }

    /// Calls `body` with the top controller once `isReady` accepts it, closing
    /// the whole presentation stack first when it doesn't. The dismissal is
    /// `withPushableTopViewController`'s, described there.
    @MainActor
    private func withTopViewController(
        where isReady: @escaping @MainActor (UIViewController) -> Bool,
        _ body: @escaping @MainActor (UIViewController) -> Void,
        afterDismissal: (@MainActor () -> Void)? = nil
    ) -> Bool {
        guard let top = topViewController else { return false }
        if isReady(top) {
            body(top)
            return false
        }

        let hasActiveRoot = viewRouter.rootController != nil || viewRouter.mapPanelRootController != nil
        guard hasActiveRoot, let presenter = Self.basePresenter(of: top) else {
            Logger.error("Dropping navigation: \(type(of: top)) can't be navigated from, and nothing presented it.")
            return false
        }

        if let transition = top.transitionCoordinator ?? presenter.transitionCoordinator {
            // The transition's completion and the fallback below can both fire,
            // so the retry runs for whichever gets there first, and only once.
            let once = RetryOnce()
            let retry: @MainActor () -> Void = { [weak self] in
                guard !once.done else { return }
                once.done = true
                guard let self else { return }
                if !self.withTopViewController(where: isReady, body, afterDismissal: afterDismissal) {
                    afterDismissal?()
                }
            }
            let queued = transition.animate(alongsideTransition: nil) { _ in retry() }
            if !queued {
                // `false` only means UIKit couldn't queue the animation block; the
                // completion may or may not still run. In case it doesn't, try
                // again on the next turn rather than now, while the same
                // transition may still be attached.
                DispatchQueue.main.async { retry() }
            }
            return true
        }

        presenter.dismiss(animated: true) { [weak self] in
            defer { afterDismissal?() }
            guard let top = self?.topViewController, isReady(top) else {
                Logger.error("Dropping navigation: still nothing to navigate from after dismissing the presented controller.")
                return
            }
            body(top)
        }
        return true
    }

    /// Pushes the stop page for `stopID` by way of `withPushableTopViewController` or via MapPanel sheet navigation.
    ///
    /// - Parameter transferContext: the trip the rider is transferring from, if any,
    ///   handed to the stop page as `navigateTo(stopID:from:transferContext:)` does.
    @MainActor
    @discardableResult
    func pushStopFromOutside(
        _ stopID: StopID,
        bookmarkID: UUID? = nil,
        transferContext: TransferContext? = nil,
        afterDismissal: (@MainActor () -> Void)? = nil
    ) -> Bool {
        if let mapPanel = viewRouter.mapPanelRootController {
            return mapPanel.navigate(
                to: .stopDetails(stopID: stopID, transferContext: transferContext),
                popToRootFirst: false,
                onNavigation: { [weak self] in self?.recordBookmarkOpen(bookmarkID, at: stopID) },
                afterDismissal: afterDismissal
            )
        }
        return withPushableTopViewController({ [weak self] from in
            self?.viewRouter.navigateTo(stopID: stopID, from: from, transferContext: transferContext)
            self?.recordBookmarkOpen(bookmarkID, at: stopID)
        }, afterDismissal: afterDismissal)
    }

    /// The controller at the bottom of `controller`'s presentation chain, or nil
    /// if `controller` is not presented. Dismissing it closes the whole stack.
    ///
    /// Usually that is the tab root, which presents on behalf of its children.
    /// A child that sets `definesPresentationContext` (a search controller's
    /// host) presents for itself, though, and the root sees nothing presented.
    @MainActor
    static func basePresenter(of controller: UIViewController) -> UIViewController? {
        guard var base = controller.presentingViewController else { return nil }
        while let next = base.presentingViewController {
            base = next
        }
        return base
    }
}

/// Lets two paths share one retry and run it at most once.
private final class RetryOnce {
    var done = false
}

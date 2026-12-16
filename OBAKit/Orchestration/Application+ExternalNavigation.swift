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
        guard let top = topViewController else { return false }
        if top.navigationController != nil {
            push(top)
            return false
        }

        let hasActiveRoot = viewRouter.rootController != nil || viewRouter.mapPanelRootController != nil
        guard hasActiveRoot, let presenter = Self.basePresenter(of: top) else {
            Logger.error("Dropping navigation: \(type(of: top)) has no navigation controller to push from.")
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
                if !self.withPushableTopViewController(push, afterDismissal: afterDismissal) {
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
            guard let top = self?.topViewController, top.navigationController != nil else {
                Logger.error("Dropping navigation: nothing to push from after dismissing the presented controller.")
                return
            }
            push(top)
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
        transferContext: TransferContext? = nil,
        afterDismissal: (@MainActor () -> Void)? = nil
    ) -> Bool {
        if let mapPanel = viewRouter.mapPanelRootController {
            return mapPanel.navigate(
                to: .stopDetails(stopID: stopID, transferContext: transferContext),
                popToRootFirst: false,
                afterDismissal: afterDismissal
            )
        }
        return withPushableTopViewController({ [weak self] from in
            self?.viewRouter.navigateTo(stopID: stopID, from: from, transferContext: transferContext)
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

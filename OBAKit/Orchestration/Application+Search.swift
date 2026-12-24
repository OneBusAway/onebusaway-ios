//
//  Application+Search.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore
import UIKit

// MARK: - Search from Siri and Shortcuts

extension Application {
    /// The Search intent reaches `Application` only through this notification,
    /// so the observer is added from `init`, before any intent can run.
    func observeInAppSearchRequests() {
        notificationCenter.addObserver(
            forName: .inAppSearchRequested,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            guard let text = notification.userInfo?[InAppSearchRequest.textUserInfoKey] as? String else {
                Logger.warn("Search request has no text; nothing to search for.")
                return
            }
            MainActor.assumeIsolated {
                self.queueOrShowSearch(text)
            }
        }
    }

    /// Opens search with `text` typed in now, or holds it until the root UI
    /// and a region exist: a cold launch, or onboarding. It replaces any text
    /// still held, which the rider no longer wants.
    ///
    /// It also stops a trip Plan Trip or a route Open Route is still opening,
    /// and drops one still held: the newest request of any kind wins, rather
    /// than an older one opening over this search.
    ///
    /// - Parameters:
    ///   - isUIReady: Whether the root UI can show search now. Nil asks the
    ///     window; tests, which have none, pass it.
    ///   - context: Where to find the root UI. Nil is the top of the window;
    ///     tests pass their own root, not the test host's.
    func queueOrShowSearch(_ text: String, isUIReady: Bool? = nil, from context: UIViewController? = nil) {
        tripPlannerOpening?.cancel()
        routeOpening?.cancel()
        pendingTripPlannerDestination = nil
        pendingRouteDestination = nil
        launchRouteGate.suppress()
        pendingSearchText = InAppSearchRequest.searchText(from: text)
        drainPendingSearch(isUIReady: isUIReady, from: context)
    }

    /// Opens search with the held text once the root UI and a region exist,
    /// on whichever layout is showing; see `ViewRouter.showSearch(_:from:)`.
    func drainPendingSearch(isUIReady: Bool? = nil, from context: UIViewController? = nil) {
        guard let text = pendingSearchText, isUIReady ?? canShowSearch, currentRegion != nil else {
            return
        }
        pendingSearchText = nil
        viewRouter.showSearch(text, from: context ?? topViewController)
    }

    /// The root UI exists, and isn't onboarding, for the reason
    /// `queueOrOpenStop(_:)` gives.
    private var canShowSearch: Bool {
        topViewController != nil && !isOnboardingRoot
    }
}

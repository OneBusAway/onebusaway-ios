//
//  ThemedBulletinPage.swift
//  OBAKit
//
//  Created by Aaron Brethorst on 7/28/20.
//

import UIKit
import OBAKitCore

/// A `BLTNPageItem` subclass that applies the app's brand colors to the buttons and image view.
class ThemedBulletinPage: BLTNPageItem {

    override init(title: String) {
        super.init(title: title)
        customizeAppearance()
    }

    private func customizeAppearance() {
        // Not `brand`: the button's white title is 2.8:1 on it, short of the 4.5:1 text needs.
        appearance.actionButtonColor = ThemeColors.shared.brandAccent
        appearance.alternativeButtonTitleColor = ThemeColors.shared.brandTint
        appearance.imageViewTintColor = ThemeColors.shared.brand
    }
}

extension BLTNItemManager {
    /// Presents the bulletin in the appropriate host for the current experience.
    ///
    /// Map-panel experience (`OBAUseMapPanelExperience` on, the default): the SwiftUI home
    /// sheet's hosting controller is inside a `UISheetPresentationController`
    /// that clamps modal presentations to the current detent — presenting from
    /// there squeezes the bulletin into the collapsed sheet's ~80pt strip. To
    /// dodge the sheet hierarchy, we present into a dedicated `.alert`-level
    /// `UIWindow` via `BulletinOverlayWindow`.
    ///
    /// Classic experience (flag turned off in Settings): fall back to the
    /// pre-#1163 presentation — `keyWindowFromScene?.topViewController`. The
    /// clamping bug doesn't exist there, so the extra window path (and its
    /// singleton lifecycle) is unnecessary.
    ///
    /// `rootItem` is the item passed to `BLTNItemManager.init(rootItem:)`; it
    /// has to be supplied here because the manager keeps its reference private,
    /// and the overlay-window path hooks its `dismissalHandler` to retire the
    /// window. It is unused in the classic branch but stays in the signature so
    /// all call sites are identical across experiences.
    @MainActor
    func show(in application: UIApplication, rootItem: BLTNItem) {
        // Re-entrant call while a bulletin is already up: silent no-op is the
        // intended behavior — callers (e.g. reachability flapping) lean on this.
        guard !isShowingBulletin else { return }

        // Settings writes this flag to `application.userDefaults`, which the
        // OBA app initializes as an app-group suite (see `AppDelegate.swift` and
        // `CoreApplicationKey.defaultValue`). `UserDefaults.standard` reads a
        // different suite and would miss a rider's opt-out. Resolve the same
        // suite here; if it can't be resolved (unlikely outside tests), assume
        // the default, the map panel, as the root factory would.
        let appGroupDefaults = Bundle.main.appGroup.flatMap { UserDefaults(suiteName: $0) }
        let useMapPanelExperience = appGroupDefaults.map { MapPanelAvailability.isEnabled(userDefaults: $0) } ?? MapPanelAvailability.isDefault

        if useMapPanelExperience {
            // No usable scene means the bulletin disappears with no UI trace.
            // Log so there's at least a diagnostic breadcrumb instead of silent loss.
            guard let scene = application.bulletinTargetScene else {
                Logger.error("Bulletin dropped: no foreground-active window scene available to host it.")
                return
            }

            let host = BulletinOverlayWindow.shared.install(in: scene, rootItem: rootItem)
            showBulletin(above: host)
        } else {
            // Classic: present above whatever's at the top of the key window.
            // `topViewController` is defined on `UIWindow` in
            // `OBAKitCore/Extensions/UIKitExtensions.swift`.
            guard let topViewController = application.keyWindowFromScene?.topViewController else {
                Logger.error("Bulletin dropped: no key window / top view controller available to host it.")
                return
            }
            showBulletin(above: topViewController)
        }
    }
}

extension UIApplication {
    /// The `UIWindowScene` a bulletin should target.
    ///
    /// Prefers the scene whose key window is actually key — that's where the
    /// user is interacting on multi-window iPad. Filters out external displays
    /// (`.windowExternalDisplayNonInteractive`) so bulletins never land on a
    /// secondary screen no one is touching. Falls back to the first
    /// foreground-active application scene when no key window can be found.
    var bulletinTargetScene: UIWindowScene? {
        let activeAppScenes = connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive && $0.session.role == .windowApplication }

        if let interactiveScene = activeAppScenes.first(where: { scene in
            scene.windows.contains(where: \.isKeyWindow)
        }) {
            return interactiveScene
        }
        return activeAppScenes.first
    }
}

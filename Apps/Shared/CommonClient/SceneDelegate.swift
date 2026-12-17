//
//  SceneDelegate.swift
//  App
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import UIKit
import OBAKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    /// The real `AppDelegate` owns the `Application` stack. When running unit
    /// tests, the host uses a bare `TestAppDelegate`, so this is nil and the
    /// scene simply provides an empty window.
    private var appDelegate: AppDelegate? {
        UIApplication.shared.delegate as? AppDelegate
    }

    private var obaApplication: Application? {
        appDelegate?.app
    }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }

        let window = UIWindow(windowScene: windowScene)
        self.window = window
        window.makeKeyAndVisible()

        // Unit test host: no application stack to attach.
        guard let appDelegate else { return }

        let app = appDelegate.app

        if !appDelegate.hasFinishedLaunching {
            appDelegate.hasFinishedLaunching = true
            // Hand the initial scene's window to the app delegate so that single-window
            // fallbacks and legacy references continue to work.
            appDelegate.window = window

            // This builds the application's UI by calling back into applicationReloadRootInterface(_:),
            // which attaches the root view controller to the window created above.
            app.application(UIApplication.shared, didFinishLaunching: appDelegate.launchOptions)
        } else {
            // The application stack has already launched (e.g. secondary scene on iPad).
            // Directly initialize the root interface for this window.
            RootInterfaceLauncher.reloadRootInterface(application: app, window: window)
        }

        Self.handleLaunchConnection(
            app: app,
            urls: connectionOptions.urlContexts.map(\.url),
            userActivities: Array(connectionOptions.userActivities),
            stateRestorationActivity: session.stateRestorationActivity
        )
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        // If the disconnected scene's window was tracked by appDelegate.window,
        // point appDelegate.window to another connected window if available.
        guard let appDelegate, appDelegate.window === window else { return }

        appDelegate.window = UIApplication.shared.connectedScenes
            .lazy
            .filter { $0 !== scene }
            .compactMap { ($0 as? UIWindowScene)?.delegate as? SceneDelegate }
            .compactMap(\.window)
            .first
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        // Only trigger application-level activation when this is the first scene to
        // become active; skip if another scene is already in the foreground-active state.
        guard !anotherSceneIsForegroundActive(than: scene) else { return }
        obaApplication?.applicationDidBecomeActive(UIApplication.shared)
    }

    func sceneWillResignActive(_ scene: UIScene) {
        // Only resign active for the application if no other connected scenes remain active.
        guard !anotherSceneIsForegroundActive(than: scene) else { return }
        obaApplication?.applicationWillResignActive(UIApplication.shared)
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        guard !anotherSceneIsForegroundActive(than: scene) else { return }
        obaApplication?.scheduleBackgroundStopSyncIfPossible()
        obaApplication?.scheduleBackgroundMaintenanceIfPossible()
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        guard let app = obaApplication else { return }
        for context in URLContexts {
            _ = app.application(UIApplication.shared, open: context.url, options: [:])
        }
    }

    func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
        _ = obaApplication?.application(UIApplication.shared, continue: userActivity) { _ in }
    }

    func stateRestorationActivity(for scene: UIScene) -> NSUserActivity? {
        Self.userActivity(for: window?.rootViewController)
    }

    // MARK: - Private

    private func anotherSceneIsForegroundActive(than scene: UIScene) -> Bool {
        UIApplication.shared.connectedScenes.contains {
            $0 !== scene && $0.activationState == .foregroundActive
        }
    }

    // MARK: - State restoration

    /// Routes URLs or user activities passed at scene connection, restoring
    /// `stateRestorationActivity` only when neither launch URLs nor launch user
    /// activities were supplied.
    ///
    /// Static and internal for tests, since `UIScene.ConnectionOptions` cannot be
    /// initialized directly.
    static func handleLaunchConnection(
        app: Application,
        urls: [URL],
        userActivities: [NSUserActivity],
        stateRestorationActivity: NSUserActivity?,
        skipsStateRestoration: Bool? = nil
    ) {
        // Handle any URLs or user activities this scene was launched to handle.
        for url in urls {
            _ = app.application(UIApplication.shared, open: url, options: [:])
        }

        for activity in userActivities {
            _ = app.application(UIApplication.shared, continue: activity) { _ in }
        }

        // Restore state from a preserved session user activity only when no launch URLs or activities were passed.
        let shouldSkipRestoration = skipsStateRestoration ?? Self.skipsStateRestoration
        if urls.isEmpty, userActivities.isEmpty, !shouldSkipRestoration, let activity = stateRestorationActivity {
            _ = app.application(UIApplication.shared, continue: activity) { _ in }
        }
    }

    /// UI tests that need a known first screen set `TEST_SKIP_STATE_RESTORATION`:
    /// a test that backgrounds the app, as the App Store Lock Screen slide does,
    /// otherwise reopens its sheet in the next test's launch.
    private static var skipsStateRestoration: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["TEST_SKIP_STATE_RESTORATION"] == "1"
        #else
        false
        #endif
    }

    /// The activity to save for this scene: the frontmost one published under
    /// `viewController`.
    ///
    /// Static and internal for tests. It reads nothing from the scene.
    static func userActivity(for viewController: UIViewController?) -> NSUserActivity? {
        guard let viewController else { return nil }

        if let activity = userActivity(for: viewController.presentedViewController) {
            return activity
        }

        if let tabBar = viewController as? UITabBarController,
           let activity = userActivity(for: tabBar.selectedViewController) {
            return activity
        }

        if let nav = viewController as? UINavigationController {
            for child in nav.viewControllers.reversed() {
                if let activity = userActivity(for: child) {
                    return activity
                }
            }
        }

        // FloatingPanel content is a child, not presented or pushed. The last child
        // added is on top. Tab bars are skipped because `children` is every tab, which
        // would restore one the rider isn't on. Navigation controllers are skipped only
        // because the branch above walked them.
        if !(viewController is UITabBarController), !(viewController is UINavigationController) {
            for child in viewController.children.reversed() {
                if let activity = userActivity(for: child) {
                    return activity
                }
            }
        }

        return viewController.userActivity
    }
}

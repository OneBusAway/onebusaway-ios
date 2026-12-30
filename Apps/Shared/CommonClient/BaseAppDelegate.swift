//
//  BaseAppDelegate.swift
//  App
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import UIKit
import OBAKit
import OBAKitCore

/// What every app's `AppDelegate` shares: the `Application` stack, the launch
/// state `SceneDelegate` reads, and the `ApplicationDelegate` members that
/// forward to `UIApplication`. An app's `AppDelegate` subclasses it and adds its
/// own services, such as analytics and push.
///
/// A subclass declares its initializer `@objc init()`. `UIApplicationMain`
/// creates the delegate with Objective-C's `-init`, which would otherwise reach
/// this class's unimplemented-initializer trap.
class BaseAppDelegate: UIResponder, UIApplicationDelegate, ApplicationDelegate {

    /// Set by the `SceneDelegate` once its window is created. The root view
    /// controller is attached to this window in `applicationReloadRootInterface(_:)`.
    var window: UIWindow?

    /// The application stack. Created in `init` and consumed by the `SceneDelegate`.
    let app: Application

    /// Launch options captured in `application(_:didFinishLaunchingWithOptions:)`, so the
    /// `SceneDelegate` can forward them when it finishes launching the app.
    var launchOptions: [AnyHashable: Any] = [:]

    /// Tracks whether the app stack has been launched by a scene delegate.
    var hasFinishedLaunching = false

    /// Subscribes to Apple MetricKit payloads and persists privacy-redacted summaries locally.
    let metricKitSubscriber: MetricKitSubscriber

    /// Sizes the shared URL cache and returns the app group's defaults. A
    /// subclass calls this once, before `init`, so it can build what needs the
    /// defaults, such as its analytics, first.
    static func prepareForLaunch() -> UserDefaults {
        URLCache.shared = URLCache(memoryCapacity: 4 * 1024 * 1024, diskCapacity: 20 * 1024 * 1024, diskPath: nil)

        let appGroup = Bundle.main.appGroup
        assert(appGroup != nil, "OBAKitConfig.AppGroup is missing from Info.plist")

        let userDefaults = UserDefaults(suiteName: appGroup) ?? .standard
        userDefaults.register(defaults: [
            AnalyticsKeys.reportingEnabledUserDefaultsKey: true
        ])

        // If you need to debug a user's UserDefaults data, drop the XML file they provide into Xcode's Project Navigator
        // with the name "userdefaults.xml". Then, uncomment this section.
        // if let url = Bundle.main.url(forResource: "userdefaults", withExtension: "xml"),
        //    let data = try? Data(contentsOf: url),
        //    let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
        //     userDefaults.register(defaults: plist)
        // }

        return userDefaults
    }

    /// - Parameter analytics: The app's analytics, or nil for an app without any.
    /// - Parameter configure: Adds the app's own services to the config before
    ///   the `Application` is built from it.
    init(
        userDefaults: UserDefaults,
        analytics: Analytics?,
        metricKitSubscriber: MetricKitSubscriber = MetricKitSubscriber(),
        configure: (AppConfig) -> Void = { _ in }
    ) {
        let appConfig = AppConfig(appBundle: .main, userDefaults: userDefaults, analytics: analytics)
        appConfig.appShortcutsProvider = OBAAppShortcuts.self
        appConfig.speedSync = .appDefault
        configure(appConfig)

        app = Application(config: appConfig)
        self.metricKitSubscriber = metricKitSubscriber

        super.init()

        app.delegate = self
    }

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        // The window, root interface, and active/resign lifecycle now live in
        // SceneDelegate, which forwards these launch options to the app stack.
        self.launchOptions = launchOptions ?? [:]
        app.registerBackgroundTasks()
        metricKitSubscriber.start()

        return true
    }

    func applicationWillTerminate(_ application: UIApplication) {
        metricKitSubscriber.stop()
    }

    // MARK: - ApplicationDelegate

    var uiApplication: UIApplication? {
        UIApplication.shared
    }

    var isIdleTimerDisabled: Bool {
        get { UIApplication.shared.isIdleTimerDisabled }
        set { UIApplication.shared.isIdleTimerDisabled = newValue }
    }

    var isRegisteredForRemoteNotifications: Bool {
        UIApplication.shared.isRegisteredForRemoteNotifications
    }

    func applicationReloadRootInterface(_ application: Application) {
        RootInterfaceLauncher.reloadAllScenes(application: application, fallbackWindow: window)
    }

    func canOpenURL(_ url: URL) -> Bool {
        UIApplication.shared.canOpenURL(url)
    }

    func open(_ url: URL, options: [UIApplication.OpenExternalURLOptionsKey: Any], completionHandler completion: ((Bool) -> Void)?) {
        // `completion` comes through an Objective-C-era protocol that doesn't mark it
        // `@Sendable`, so it can't go to UIKit's completion handler directly. The
        // task stays on the main actor, where the callback has always run.
        Task {
            let opened = await UIApplication.shared.open(url, options: options)
            completion?(opened)
        }
    }
}

//
//  AppDelegate.swift
//  App
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import UIKit
import OBAKit
import OBAKitCore

final class AppDelegate: BaseAppDelegate {

    private let analyticsClient: AnalyticsOrchestrator
    private let pushService: OBACloudPushService

    @objc init() {
        let userDefaults = BaseAppDelegate.prepareForLaunch()
        let analyticsClient = AnalyticsOrchestrator(userDefaults: userDefaults)
        let pushService = OBACloudPushService()
        self.analyticsClient = analyticsClient
        self.pushService = pushService

        super.init(userDefaults: userDefaults, analytics: analyticsClient) { appConfig in
            appConfig.pushServiceProvider = pushService
        }
    }

    override func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let didFinish = super.application(application, didFinishLaunchingWithOptions: launchOptions)

        analyticsClient.configure(userID: app.userUUID)

        return didFinish
    }

    func application(_ application: UIApplication, open url: URL, options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {
        app.application(application, open: url, options: options)
    }

    func application(_ application: UIApplication, continue userActivity: NSUserActivity, restorationHandler: @escaping ([UIUserActivityRestoring]?) -> Void) -> Bool {
        app.application(application, continue: userActivity, restorationHandler: restorationHandler)
    }

    // MARK: - ApplicationDelegate

    func performTestCrash() {
        fatalError("Test crash requested from Settings")
    }

    var credits: [String: String] {
        ["Firebase": "https://raw.githubusercontent.com/firebase/firebase-ios-sdk/master/LICENSE"]
    }

    // MARK: - Push Notifications

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        pushService.didRegisterForRemoteNotifications(withDeviceToken: deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        pushService.didFailToRegisterForRemoteNotifications(withError: error)
    }
}

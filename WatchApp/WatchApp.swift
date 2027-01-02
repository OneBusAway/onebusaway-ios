//
//  WatchApp.swift
//  WatchApp
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore
import OBAKitWatch
import WidgetKit

/// The thin, white-label shell. Everything with a branch in it lives in
/// OBAKitWatch (views, host) or OBAKitCore (logic); an app opts in through its
/// `Apps/<App>/watch.yml`.
@main
struct WatchApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var host = WatchAppHost.fromMainBundle {
        WidgetCenter.shared.reloadAllTimelines()
        WidgetCenter.shared.invalidateConfigurationRecommendations()
    }

    var body: some Scene {
        let host = self.host
        WindowGroup {
            WatchRootView()
                .environment(host)
                .onOpenURL { url in
                    host.handleIncomingURL(url)
                }
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { userActivity in
                    if let url = userActivity.webpageURL {
                        host.handleIncomingURL(url)
                    }
                }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .background {
                host.scheduleBackgroundRefresh()
            }
        }
        .backgroundTask(.appRefresh(WatchBackgroundRefreshCoordinator.taskIdentifier(for: .main))) {
            _ = await host.handleBackgroundRefresh()
        }
    }
}

//
//  WatchRootView.swift
//  OBAKitWatch
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// The watch app's root: a TabView with Bookmarks and Nearby tabs.
/// Owns the models and the scene-phase driver so the shell stays a `@main`.
public struct WatchRootView: View {
    @Environment(WatchAppHost.self) private var host
    @Environment(\.scenePhase) private var scenePhase
    @State private var bookmarksModel: WatchBookmarksModel?
    @State private var nearby: NearbyRoutesModel?
    @State private var tab = Tab.bookmarks
    @State private var bookmarksPath = NavigationPath()
    @State private var nearbyPath = NavigationPath()
    @State private var isRegionPickerPresented = false

    enum Tab: Hashable {
        case bookmarks, nearby
    }

    public init() {}

    public var body: some View {
        TabView(selection: $tab) {
            NavigationStack(path: $bookmarksPath) {
                Group {
                    if let bookmarksModel {
                        WatchBookmarksView(model: bookmarksModel) {
                            isRegionPickerPresented = true
                        }
                    } else {
                        ProgressView()
                    }
                }
                .navigationDestination(for: Stop.self) { stop in
                    StopArrivalsScreen(stop: stop)
                }
            }
            .tabItem {
                Label(OBALoc("bookmarks.tab", value: "Bookmarks", comment: "Bookmarks tab title"), systemImage: "bookmark.fill")
            }
            .tag(Tab.bookmarks)

            NavigationStack(path: $nearbyPath) {
                Group {
                    if let nearby {
                        NearbyRoutesView(model: nearby) {
                            isRegionPickerPresented = true
                        }
                    } else {
                        ProgressView()
                    }
                }
                .navigationDestination(for: RouteDirectionKey.self) { key in
                    if let nearby {
                        RouteDirectionScreen(key: key, nearby: nearby)
                    }
                }
                .navigationDestination(for: Stop.self) { stop in
                    StopArrivalsScreen(stop: stop)
                }
            }
            .tabItem {
                Label(OBALoc("nearby.tab", value: "Nearby", comment: "Nearby tab title"), systemImage: "location.fill")
            }
            .tag(Tab.nearby)
        }
        #if DEBUG
        .modifier(ScreenshotHooks(tab: $tab, bookmarksPath: $bookmarksPath, nearbyPath: $nearbyPath, nearby: nearby))
        #endif
        .task {
            host.refreshRegionsList()

            if bookmarksModel == nil {
                let bmModel = WatchBookmarksModel(host: host)
                bookmarksModel = bmModel
                bmModel.refresh()
            }

            if nearby == nil {
                let nbModel = NearbyRoutesModel(host: host)
                nearby = nbModel
            }

            host.resolvePendingDeepLinkIfReady()
            applyPendingStopRoute()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                bookmarksModel?.refresh()
                host.resolvePendingDeepLinkIfReady()
                applyPendingStopRoute()
            }
        }
        .onChange(of: host.authorizationStatus) { _, _ in
            if tab == .nearby {
                nearby?.refresh()
            }
        }
        .onChange(of: host.bookmarkStore.payload?.revision) { _, _ in
            bookmarksModel?.refresh()
            host.resolvePendingDeepLinkIfReady()
        }
        .onChange(of: host.currentRegion) { _, _ in
            bookmarksModel?.refresh()
            nearby?.clearForRegionChange()
            if tab == .nearby {
                nearby?.refresh()
            }
            host.resolvePendingDeepLinkIfReady()
        }
        .onChange(of: host.pendingStopRoute) { _, _ in
            applyPendingStopRoute()
        }
        .sheet(isPresented: $isRegionPickerPresented) {
            WatchRegionPickerView()
                .environment(host)
        }
    }

    private func applyPendingStopRoute() {
        guard let target = host.consumePendingStopRoute() else { return }
        isRegionPickerPresented = false
        tab = .bookmarks
        var nextPath = NavigationPath()
        nextPath.append(target.stop)
        bookmarksPath = nextPath
    }
}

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

/// The watch app's root: a TabView with Bookmarks, Nearby, and Search tabs.
/// Owns the models and the scene-phase driver so the shell stays a `@main`.
public struct WatchRootView: View {
    @Environment(WatchAppHost.self) private var host
    @Environment(\.scenePhase) private var scenePhase
    @State private var bookmarksModel: WatchBookmarksModel?
    @State private var nearby: NearbyRoutesModel?
    @State private var searchService: WatchSearchService?
    @State private var tab = Tab.bookmarks
    @State private var bookmarksPath = NavigationPath()
    @State private var nearbyPath = NavigationPath()
    @State private var searchNavigation = WatchSearchNavigation()
    @State private var isRegionPickerPresented = false

    enum Tab: Hashable {
        case bookmarks, nearby, search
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
                        .id(stop.id)
                }
                .navigationDestination(for: WatchBookmark.self) { bookmark in
                    StopArrivalsScreen(stop: bookmark.stop, tripBookmark: bookmark)
                        .id(bookmark.id)
                }
                .navigationDestination(for: ArrivalDeparture.self) { departure in
                    WatchTripScreen(departure: departure)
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
                        .id(stop.id)
                }
                .navigationDestination(for: ArrivalDeparture.self) { departure in
                    WatchTripScreen(departure: departure)
                }
            }
            .tabItem {
                Label(OBALoc("nearby.tab", value: "Nearby", comment: "Nearby tab title"), systemImage: "location.fill")
            }
            .tag(Tab.nearby)

            NavigationStack(path: $searchNavigation.path) {
                Group {
                    if let searchService {
                        WatchSearchView(service: searchService) {
                            isRegionPickerPresented = true
                        }
                    } else {
                        ProgressView()
                    }
                }
                .navigationDestination(for: Route.self) { route in
                    if let searchService {
                        WatchRouteStopsView(route: route, service: searchService)
                    }
                }
                .navigationDestination(for: Stop.self) { stop in
                    StopArrivalsScreen(stop: stop)
                        .id(stop.id)
                }
                .navigationDestination(for: ArrivalDeparture.self) { departure in
                    WatchTripScreen(departure: departure)
                }
            }
            .tabItem {
                Label(OBALoc("search.tab", value: "Search", comment: "Search tab title"), systemImage: "magnifyingglass")
            }
            .tag(Tab.search)
        }
        #if DEBUG
        .modifier(ScreenshotHooks(tab: $tab, bookmarksPath: $bookmarksPath, nearbyPath: $nearbyPath, searchPath: $searchNavigation.path, nearby: nearby))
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

            if searchService == nil {
                searchService = makeSearchService()
            }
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
            searchNavigation.regionDidChange()
            searchService?.regionDidChange()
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
        .watchSensoryHaptics(trigger: host.alightingMonitor.lastHapticTrigger)
    }

    private func makeSearchService() -> WatchSearchService {
        let host = self.host
        return WatchSearchService(
            apiServiceProvider: { [weak host] in host?.apiService },
            regionProvider: { [weak host] in host?.currentRegion },
            userDefaults: host.userDefaults
        )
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

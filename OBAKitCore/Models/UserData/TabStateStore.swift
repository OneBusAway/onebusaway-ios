//
//  TabStateStore.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// Top-level tab selection persisted across app launches.
@objc(OBASelectedTab)
public enum SelectedTab: Int, Sendable {
    case map, recentStops, bookmarks, vehicles, settings
}

/// Repository protocol for persisting the rider's last-selected top-level tab.
@objc(OBATabStateStoreProtocol)
public protocol TabStateStoreProtocol: NSObjectProtocol {

    /// Stores the last selected tab that the user viewed.
    ///
    /// - Note: Only applies if the user is using a tab-style UI.
    var lastSelectedView: SelectedTab { get set }
}

// MARK: - UserDefaultsStore + View State

extension UserDefaultsStore {

    public var lastSelectedView: SelectedTab {
        get {
            guard userDefaults.contains(key: UserDefaultsKeys.lastSelectedView) else {
                return .map
            }
            let raw = userDefaults.integer(forKey: UserDefaultsKeys.lastSelectedView)
            guard let tab = SelectedTab(rawValue: raw) else {
                Logger.warn("Invalid SelectedTab raw value \(raw) in UserDefaults. Falling back to .map.")
                return .map
            }
            return tab
        }
        set {
            userDefaults.set(newValue.rawValue, forKey: UserDefaultsKeys.lastSelectedView)
        }
    }
}

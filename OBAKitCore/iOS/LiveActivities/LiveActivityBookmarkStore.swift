//
//  LiveActivityBookmarkStore.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

#if os(iOS)

import Foundation

/// Records which bookmark a rider chose to track, including when Track promotes
/// an activity whose immutable attributes were created from a stop page.
public enum LiveActivityBookmarkStore {
    private static let defaultsKey = "liveActivityBookmarkIDs"

    public static func associate(_ bookmarkID: UUID, with activityID: String, userDefaults: UserDefaults) {
        var associations = stored(in: userDefaults)
        associations[activityID] = bookmarkID.uuidString
        userDefaults.set(associations, forKey: defaultsKey)
    }

    public static func bookmarkID(for activityID: String, userDefaults: UserDefaults) -> UUID? {
        stored(in: userDefaults)[activityID].flatMap(UUID.init(uuidString:))
    }

    public static func remove(bookmarkIDs: Set<UUID>, userDefaults: UserDefaults) {
        let ids = Set(bookmarkIDs.map(\.uuidString))
        userDefaults.set(stored(in: userDefaults).filter { !ids.contains($0.value) }, forKey: defaultsKey)
    }

    public static func retain(activityIDs: Set<String>, userDefaults: UserDefaults) {
        userDefaults.set(stored(in: userDefaults).filter { activityIDs.contains($0.key) }, forKey: defaultsKey)
    }

    private static func stored(in userDefaults: UserDefaults) -> [String: String] {
        userDefaults.dictionary(forKey: defaultsKey) as? [String: String] ?? [:]
    }
}

#endif // os(iOS)

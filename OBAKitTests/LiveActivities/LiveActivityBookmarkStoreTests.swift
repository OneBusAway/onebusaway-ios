//
//  LiveActivityBookmarkStoreTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

struct LiveActivityBookmarkStoreTests {
    @Test func `Promotion replaces the bookmark association and cleanup preserves other live activities`() throws {
        let suiteName = "LiveActivityBookmarkStoreTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let first = UUID()
        let second = UUID()

        LiveActivityBookmarkStore.associate(first, with: "promoted", userDefaults: defaults)
        LiveActivityBookmarkStore.associate(second, with: "promoted", userDefaults: defaults)
        LiveActivityBookmarkStore.associate(first, with: "other", userDefaults: defaults)
        LiveActivityBookmarkStore.associate(second, with: "expired", userDefaults: defaults)
        #expect(LiveActivityBookmarkStore.bookmarkID(for: "promoted", userDefaults: defaults) == second)

        LiveActivityBookmarkStore.retain(activityIDs: ["promoted", "other"], userDefaults: defaults)
        #expect(LiveActivityBookmarkStore.bookmarkID(for: "expired", userDefaults: defaults) == nil)
        LiveActivityBookmarkStore.remove(bookmarkIDs: [second], userDefaults: defaults)
        #expect(LiveActivityBookmarkStore.bookmarkID(for: "promoted", userDefaults: defaults) == nil)
        #expect(LiveActivityBookmarkStore.bookmarkID(for: "other", userDefaults: defaults) == first)
    }
}

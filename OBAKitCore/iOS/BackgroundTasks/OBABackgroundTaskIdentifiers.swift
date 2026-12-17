//
//  OBABackgroundTaskIdentifiers.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

#if os(iOS)

import Foundation

/// Canonical task identifier suffixes and bundle-scoped formatting helpers for
/// `BGTaskScheduler` background tasks.
///
/// Keeping identifier construction in a single extension-safe type prevents each
/// white-label app's `Info.plist` (`BGTaskSchedulerPermittedIdentifiers`),
/// `AppDelegate` registration, and any extension-shared references from drifting
/// apart.
public enum OBABackgroundTaskIdentifiers: Sendable {
    /// Canonical task identifier suffixes appended to an app's bundle identifier.
    public enum Suffix: String, CaseIterable, Sendable {
        /// Deferred background stop-cache synchronization.
        case stopSync = "background.stopSync"

        /// Periodic background SQLite cache pruning and incremental vacuum.
        case maintenance = "background.maintenance"
    }

    /// Formats a background task identifier for a predefined ``Suffix`` scoped to
    /// `bundleIdentifier`.
    ///
    /// Returns `nil` when `bundleIdentifier` is `nil` or empty after trimming
    /// whitespace and dots.
    public static func identifier(
        for suffix: Suffix,
        bundleIdentifier: String?
    ) -> String? {
        identifier(suffix: suffix.rawValue, bundleIdentifier: bundleIdentifier)
    }

    /// Formats a background task identifier for a predefined ``Suffix`` scoped to
    /// `bundle`'s `CFBundleIdentifier`.
    ///
    /// Returns `nil` when `bundle` has no `CFBundleIdentifier` or it is empty
    /// after trimming.
    public static func identifier(
        for suffix: Suffix,
        bundle: Bundle = .main
    ) -> String? {
        let bundleID = bundle.object(forInfoDictionaryKey: "CFBundleIdentifier") as? String
        return identifier(for: suffix, bundleIdentifier: bundleID)
    }

    /// Formats a background task identifier from a raw `suffix` and `bundleIdentifier`.
    ///
    /// Whitespace and leading/trailing dots are trimmed from both components so
    /// `"org.example.app."` and `".refresh"` format as `"org.example.app.refresh"`.
    /// Returns `nil` when either `bundleIdentifier` or `suffix` is empty after trimming.
    public static func identifier(
        suffix: String,
        bundleIdentifier: String?
    ) -> String? {
        let trimmedBundle = (bundleIdentifier ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !trimmedBundle.isEmpty else {
            return nil
        }

        let trimmedSuffix = suffix
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !trimmedSuffix.isEmpty else {
            return nil
        }

        return "\(trimmedBundle).\(trimmedSuffix)"
    }

    /// All background task identifiers formatted for `bundleIdentifier`, in ``Suffix/allCases`` order.
    public static func allIdentifiers(bundleIdentifier: String?) -> [String] {
        Suffix.allCases.compactMap { identifier(for: $0, bundleIdentifier: bundleIdentifier) }
    }

    /// All background task identifiers formatted for `bundle`, in ``Suffix/allCases`` order.
    public static func allIdentifiers(bundle: Bundle = .main) -> [String] {
        Suffix.allCases.compactMap { identifier(for: $0, bundle: bundle) }
    }

    /// Returns the `BGTaskSchedulerPermittedIdentifiers` array declared in `bundle`'s `Info.plist`.
    public static func permittedIdentifiers(in bundle: Bundle = .main) -> [String] {
        (bundle.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String]) ?? []
    }

    /// Returns `true` when `identifier` is listed in `bundle`'s `BGTaskSchedulerPermittedIdentifiers`.
    public static func isPermitted(_ identifier: String, in bundle: Bundle = .main) -> Bool {
        permittedIdentifiers(in: bundle).contains(identifier)
    }
}

#endif // os(iOS)

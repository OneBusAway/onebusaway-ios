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

/// Canonical task identifier suffixes, default identifiers, and bundle-scoped
/// formatting helpers for `BGTaskScheduler` background tasks.
///
/// Keeping identifier construction in a single extension-safe type prevents the
/// host application's `Info.plist` (`BGTaskSchedulerPermittedIdentifiers`),
/// `OBAKit` task registration, and extension-shared references from drifting
/// apart, while supporting white-label apps whose bundle identifiers differ
/// from ``defaultBundleIdentifier``.
public enum OBABackgroundTaskIdentifiers: Sendable {
    /// Fallback bundle identifier used when a bundle has no `CFBundleIdentifier`.
    public static let defaultBundleIdentifier = "org.onebusaway.iphone"

    /// Canonical task identifier suffixes appended to an app's bundle identifier.
    public enum Suffix: String, CaseIterable, Sendable {
        /// Periodic background app refresh (e.g., bookmarks, saved arrivals, regions).
        case appRefresh = "background.refresh"

        /// Deferred background processing (e.g., stop cache sync, database maintenance).
        case processing = "background.processing"
    }

    /// Default app-refresh task identifier (`org.onebusaway.iphone.background.refresh`).
    public static let appRefresh = identifier(for: .appRefresh, bundleIdentifier: defaultBundleIdentifier)

    /// Default background-processing task identifier (`org.onebusaway.iphone.background.processing`).
    public static let processing = identifier(for: .processing, bundleIdentifier: defaultBundleIdentifier)

    /// All default background task identifiers corresponding to ``Suffix/allCases``.
    public static let allDefaultIdentifiers: [String] = Suffix.allCases.map {
        identifier(for: $0, bundleIdentifier: defaultBundleIdentifier)
    }

    /// Formats a background task identifier for a predefined ``Suffix`` scoped to
    /// `bundleIdentifier` (falling back to ``defaultBundleIdentifier`` when
    /// `bundleIdentifier` is `nil` or empty after trimming).
    public static func identifier(
        for suffix: Suffix,
        bundleIdentifier: String?
    ) -> String {
        identifier(suffix: suffix.rawValue, bundleIdentifier: bundleIdentifier)
    }

    /// Formats a background task identifier for a predefined ``Suffix`` scoped to
    /// `bundle`'s `CFBundleIdentifier` (falling back to ``defaultBundleIdentifier``
    /// when unavailable).
    public static func identifier(
        for suffix: Suffix,
        bundle: Bundle = .main
    ) -> String {
        let bundleID = bundle.object(forInfoDictionaryKey: "CFBundleIdentifier") as? String
        return identifier(for: suffix, bundleIdentifier: bundleID)
    }

    /// Formats a background task identifier from a raw `suffix` and `bundleIdentifier`.
    ///
    /// Whitespace and leading/trailing dots are trimmed from both components so
    /// `"org.example.app."` and `".refresh"` format as `"org.example.app.refresh"`.
    public static func identifier(
        suffix: String,
        bundleIdentifier: String?
    ) -> String {
        let trimmedBundle = (bundleIdentifier ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let base = trimmedBundle.isEmpty ? defaultBundleIdentifier : trimmedBundle

        let trimmedSuffix = suffix
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))

        guard !trimmedSuffix.isEmpty else {
            return base
        }

        return "\(base).\(trimmedSuffix)"
    }

    /// All background task identifiers formatted for `bundleIdentifier`, in ``Suffix/allCases`` order.
    public static func allIdentifiers(bundleIdentifier: String?) -> [String] {
        Suffix.allCases.map { identifier(for: $0, bundleIdentifier: bundleIdentifier) }
    }

    /// All background task identifiers formatted for `bundle`, in ``Suffix/allCases`` order.
    public static func allIdentifiers(bundle: Bundle = .main) -> [String] {
        Suffix.allCases.map { identifier(for: $0, bundle: bundle) }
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

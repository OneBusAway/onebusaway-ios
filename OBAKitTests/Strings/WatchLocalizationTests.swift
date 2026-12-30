//
//  WatchLocalizationTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing

private struct IntentionalFallbacks: Decodable {
    let all: [String]?
    let byLocale: [String: [String]]?

    enum CodingKeys: String, CodingKey {
        case all
        case byLocale = "by_locale"
    }
}

private struct AllowedMissing: Decodable {
    let byLocale: [String: [String]]?

    enum CodingKeys: String, CodingKey {
        case byLocale = "by_locale"
    }
}

private struct FallbackAllowlist: Decodable {
    let intentionalFallbacks: IntentionalFallbacks?
    let allowedMissing: AllowedMissing?

    enum CodingKeys: String, CodingKey {
        case intentionalFallbacks = "intentional_fallbacks"
        case allowedMissing = "allowed_missing"
    }
}

/// Parity checks for string tables that no test can load from a bundle, read from
/// the **source tree**.
///
/// `LocalizationTests` loads each framework's bundle, which an iOS-hosted test
/// cannot do for a watchOS framework, nor for the HealthKit table, which default
/// builds leave out. The tables are plain plists on disk, so this suite parses
/// them relative to `#filePath` instead.
@Suite(.serialized)
struct WatchLocalizationTests {

    /// Each table's directory and file name.
    nonisolated private static let watchTable = "OBAKitWatch/Strings|Localizable"
    nonisolated private static let tables = [watchTable, "Apps/Shared/HealthKit/Sources|HealthKit"]

    private static let locales = ["ar", "en", "es", "fil", "fr", "it", "ko", "pl", "pt-BR", "ru", "vi", "zh-Hans", "zh-Hant"]

    nonisolated private static let pluralKeys: Set<String> = [
        "alerts.banner_count_fmt",
        "trip.run_approaching_fmt",
        "trip.run_passed_fmt"
    ]

    nonisolated private static let requiredPluralCategories: [String: Set<String>] = [
        "ar": ["zero", "one", "two", "few", "many", "other"],
        "pl": ["one", "few", "many", "other"],
        "ru": ["one", "few", "many", "other"],
        "en": ["one", "other"],
        "es": ["one", "other"],
        "fil": ["one", "other"],
        "fr": ["one", "other"],
        "it": ["one", "other"],
        "pt-BR": ["one", "other"],
        "ko": ["other"],
        "vi": ["other"],
        "zh-Hans": ["other"],
        "zh-Hant": ["other"]
    ]

    nonisolated private static let pluralMetadataKeys: Set<String> = [
        "NSStringFormatSpecTypeKey",
        "NSStringFormatValueTypeKey"
    ]

    /// `%@`, `%d`, `%1$@`, `%2$d`, … and the escaped `%%`.
    private static let specifier = try! NSRegularExpression(pattern: #"%(?:\d+\$)?[@dfs]|%%"#) // swiftlint:disable:this force_try

    private static func loadAllowlist() throws -> FallbackAllowlist {
        let url = repoRoot.appending(path: "OBAKitWatch/Strings/fallback_allowlist.json")
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(FallbackAllowlist.self, from: data)
    }

    private static var allowlist: FallbackAllowlist {
        get throws {
            try loadAllowlist()
        }
    }

    private static func isIntentionalFallback(key: String, locale: String, allowlist: FallbackAllowlist) -> Bool {
        let fallbacks = allowlist.intentionalFallbacks
        if let all = fallbacks?.all, all.contains(key) { return true }
        if let byLocale = fallbacks?.byLocale?[locale], byLocale.contains(key) { return true }
        return false
    }

    private static func isAllowedMissing(key: String, locale: String, allowlist: FallbackAllowlist) -> Bool {
        guard let byLocale = allowlist.allowedMissing?.byLocale?[locale] else { return false }
        return byLocale.contains(key)
    }

    private static func isIntentionalFallback(key: String, locale: String) -> Bool {
        guard let allowlist = try? loadAllowlist() else { return false }
        return isIntentionalFallback(key: key, locale: locale, allowlist: allowlist)
    }

    private static func isAllowedMissing(key: String, locale: String) -> Bool {
        guard let allowlist = try? loadAllowlist() else { return false }
        return isAllowedMissing(key: key, locale: locale, allowlist: allowlist)
    }

    private static var repoRoot: URL {
        // OBAKitTests/Strings/WatchLocalizationTests.swift → repo root
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static func strings(locale: String, table: String = watchTable) -> [String: String]? {
        let parts = table.split(separator: "|")
        let url = repoRoot.appending(path: "\(parts[0])/\(locale).lproj/\(parts[1]).strings")
        return NSDictionary(contentsOf: url) as? [String: String]
    }

    private static func stringsdict(locale: String) -> [String: Any]? {
        let url = repoRoot.appending(path: "OBAKitWatch/Strings/\(locale).lproj/Localizable.stringsdict")
        return NSDictionary(contentsOf: url) as? [String: Any]
    }

    private static func localizedWatchFormat(forKey key: String, locale: String) -> String? {
        let url = repoRoot.appending(path: "OBAKitWatch/Strings/\(locale).lproj")
        guard let bundle = Bundle(url: url) else { return nil }
        let value = bundle.localizedString(forKey: key, value: "MISSING", table: nil)
        return value == "MISSING" ? nil : value
    }

    private static var allEnglishKeys: Set<String> {
        var keys = Set<String>()
        for table in tables {
            if let dict = strings(locale: "en", table: table) {
                keys.formUnion(dict.keys)
            }
        }
        return keys
    }

    private static func specifiers(in value: String) -> [String] {
        let range = NSRange(value.startIndex..., in: value)
        var implicitIndex = 1
        var result: [String] = []
        for match in specifier.matches(in: value, range: range) {
            guard let r = Range(match.range, in: value) else { continue }
            let token = String(value[r])
            if token == "%%" {
                result.append("%%")
            } else if token.contains("$") {
                result.append(token)
            } else {
                let type = token.dropFirst()
                result.append("%\(implicitIndex)$\(type)")
                implicitIndex += 1
            }
        }
        return result.sorted()
    }

    @Test func `English table exists and is not empty`() throws {
        let english = try #require(Self.strings(locale: "en"))
        #expect(english.count >= 10)
    }

    @Test(arguments: tables)
    func `Every locale has the same keys as English`(table: String) throws {
        let parts = table.split(separator: "|")
        let enRelativePath = "\(parts[0])/en.lproj/\(parts[1]).strings"
        let english = try #require(Self.strings(locale: "en", table: table), "File: \(enRelativePath): Missing English strings table")
        try #require(!english.isEmpty, "File: \(enRelativePath): Base English table is empty")
        let allowlist = try Self.loadAllowlist()

        for locale in Self.locales where locale != "en" {
            let relativePath = "\(parts[0])/\(locale).lproj/\(parts[1]).strings"
            guard let translated = Self.strings(locale: locale, table: table) else {
                Issue.record("File: \(relativePath), Locale: \(locale): Missing strings table")
                continue
            }
            let missing = Set(english.keys)
                .subtracting(translated.keys)
                .filter { !Self.isAllowedMissing(key: $0, locale: locale, allowlist: allowlist) }
            for key in missing.sorted() {
                Issue.record("File: \(relativePath), Locale: \(locale), Key: '\(key)': Missing key from English base table")
            }
            let extra = Set(translated.keys).subtracting(english.keys)
            for key in extra.sorted() {
                Issue.record("File: \(relativePath), Locale: \(locale), Key: '\(key)': Extra key not in English base table")
            }
        }
    }

    @Test(arguments: tables)
    func `Every locale keeps the same format specifiers`(table: String) throws {
        let parts = table.split(separator: "|")
        let enRelativePath = "\(parts[0])/en.lproj/\(parts[1]).strings"
        let english = try #require(Self.strings(locale: "en", table: table), "File: \(enRelativePath): Missing English strings table")
        try #require(!english.isEmpty, "File: \(enRelativePath): Base English table is empty")

        for locale in Self.locales where locale != "en" {
            let relativePath = "\(parts[0])/\(locale).lproj/\(parts[1]).strings"
            guard let translated = Self.strings(locale: locale, table: table) else { continue }
            for (key, value) in english {
                guard let other = translated[key] else { continue }
                let expected = Self.specifiers(in: value)
                let actual = Self.specifiers(in: other)
                if expected != actual {
                    Issue.record("File: \(relativePath), Locale: \(locale), Key: '\(key)': Format arguments differ (expected: \(expected), got: \(actual))")
                }
            }
        }
    }

    @Test(arguments: tables)
    func `No locale still carries an untranslated English value`(table: String) throws {
        let parts = table.split(separator: "|")
        let enRelativePath = "\(parts[0])/en.lproj/\(parts[1]).strings"
        let english = try #require(Self.strings(locale: "en", table: table), "File: \(enRelativePath): Missing English strings table")
        try #require(!english.isEmpty, "File: \(enRelativePath): Base English table is empty")
        let allowlist = try Self.loadAllowlist()

        for locale in Self.locales where locale != "en" {
            let relativePath = "\(parts[0])/\(locale).lproj/\(parts[1]).strings"
            guard let translated = Self.strings(locale: locale, table: table) else { continue }
            for (key, value) in english {
                guard let other = translated[key] else { continue }
                if other.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !Self.isIntentionalFallback(key: key, locale: locale, allowlist: allowlist) {
                    Issue.record("File: \(relativePath), Locale: \(locale), Key: '\(key)': Empty or whitespace-only translation value without intentional fallback allowlist entry")
                } else if value.count > 3 && other == value && !Self.isIntentionalFallback(key: key, locale: locale, allowlist: allowlist) {
                    Issue.record("File: \(relativePath), Locale: \(locale), Key: '\(key)': Untranslated English value without intentional fallback allowlist entry")
                }
            }
        }
    }

    @Test func `Fallback allowlist keys are valid in English tables`() throws {
        let allowlist = try Self.loadAllowlist()
        let allKeys = Self.allEnglishKeys
        #expect(!allKeys.isEmpty, "English base tables must not be empty")

        if let all = allowlist.intentionalFallbacks?.all {
            for key in all {
                #expect(allKeys.contains(key), "File: OBAKitWatch/Strings/fallback_allowlist.json: Key '\(key)' does not exist in English base tables")
            }
        }
        if let byLocale = allowlist.intentionalFallbacks?.byLocale {
            for (locale, keys) in byLocale {
                #expect(Self.locales.contains(locale), "File: OBAKitWatch/Strings/fallback_allowlist.json: Unknown locale '\(locale)' in intentional_fallbacks")
                for key in keys {
                    #expect(allKeys.contains(key), "File: OBAKitWatch/Strings/fallback_allowlist.json, Locale: \(locale): Key '\(key)' does not exist in English base tables")
                }
            }
        }
        if let allowedMissing = allowlist.allowedMissing?.byLocale {
            for (locale, keys) in allowedMissing {
                #expect(Self.locales.contains(locale), "File: OBAKitWatch/Strings/fallback_allowlist.json: Unknown locale '\(locale)' in allowed_missing")
                for key in keys {
                    #expect(allKeys.contains(key), "File: OBAKitWatch/Strings/fallback_allowlist.json, Locale: \(locale): Key '\(key)' does not exist in English base tables")
                }
            }
        }
    }

    /// Search's Recent Stops header is Core's `Strings.recentStops`, the
    /// phone's own string, so the watch table carries no copy of it.
    @Test func `The Recent Stops header comes from Core in every watch locale`() throws {
        for locale in Self.locales {
            let watch = try #require(Self.strings(locale: locale), "OBAKitWatch/Strings/\(locale): missing table")
            #expect(watch["search.recent_stops"] == nil, "OBAKitWatch/Strings/\(locale): search.recent_stops copies Core's common.recent_stops")
            let core = Self.strings(locale: locale, table: "OBAKitCore/Strings|Localizable")
            #expect(core?["common.recent_stops"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false, "OBAKitCore/Strings/\(locale): missing common.recent_stops")
        }
    }

    @Test func `The watch app's location purpose string is translated in every locale`() {
        for locale in Self.locales where locale != "en" {
            let relativePath = "WatchApp/\(locale).lproj/InfoPlist.strings"
            let url = Self.repoRoot.appending(path: relativePath)
            let table = NSDictionary(contentsOf: url) as? [String: String]
            let purpose = table?["NSLocationWhenInUseUsageDescription"]
            #expect(purpose?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false, "WatchApp/\(locale): missing NSLocationWhenInUseUsageDescription")
        }
    }

    @Test func `Every watch locale stringsdict defines all plural keys and CLDR categories`() throws {
        for locale in Self.locales {
            let dict = try #require(
                Self.stringsdict(locale: locale),
                "OBAKitWatch/Strings/\(locale).lproj/Localizable.stringsdict is missing or unparseable"
            )
            let missing = Self.pluralKeys.subtracting(dict.keys)
            #expect(missing.isEmpty, "\(locale)/Localizable.stringsdict is missing \(missing.sorted())")
            let extra = Set(dict.keys).subtracting(Self.pluralKeys)
            #expect(extra.isEmpty, "\(locale)/Localizable.stringsdict has unexpected keys \(extra.sorted())")

            let requiredCategories = Self.requiredPluralCategories[locale] ?? ["other"]

            for key in Self.pluralKeys.sorted() {
                let entry = try #require(dict[key] as? [String: Any], "\(locale)/\(key): expected dictionary")
                let formatKey = try #require(entry["NSStringLocalizedFormatKey"] as? String, "\(locale)/\(key): missing NSStringLocalizedFormatKey")
                #expect(formatKey == "%#@count@", "\(locale)/\(key): unexpected format key \(formatKey)")

                let countRule = try #require(entry["count"] as? [String: Any], "\(locale)/\(key): missing count rule")
                #expect((countRule["NSStringFormatSpecTypeKey"] as? String) == "NSStringPluralRuleType", "\(locale)/\(key): wrong spec type")
                #expect((countRule["NSStringFormatValueTypeKey"] as? String) == "d", "\(locale)/\(key): wrong value type")

                let presentCategories = Set(countRule.keys).subtracting(Self.pluralMetadataKeys)
                let missingCategories = requiredCategories.subtracting(presentCategories)
                #expect(missingCategories.isEmpty, "\(locale)/\(key): missing CLDR categories \(missingCategories.sorted())")

                for category in presentCategories.sorted() {
                    let template = try #require(countRule[category] as? String, "\(locale)/\(key).\(category): expected string")
                    #expect(!template.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(locale)/\(key).\(category): empty template")
                    if ["other", "few", "many"].contains(category) || (category == "one" && locale == "ru") {
                        #expect(Self.specifiers(in: template) == ["%1$d"], "\(locale)/\(key).\(category): expected %d specifier, got \(template)")
                    }
                }
            }
        }
    }

    @Test func `Watch plural stringsdict resolves zero, one, two, few, many and other across all 13 locales`() throws {
        for localeID in Self.locales {
            let locale = Locale(identifier: localeID)
            for key in Self.pluralKeys.sorted() {
                let dict = try #require(Self.stringsdict(locale: localeID))
                let entry = try #require(dict[key] as? [String: Any])
                let countRule = try #require(entry["count"] as? [String: Any])
                let format = try #require(
                    Self.localizedWatchFormat(forKey: key, locale: localeID),
                    "Failed to load localized format for \(localeID)/\(key)"
                )

                func render(_ count: Int) -> String {
                    String(format: format, locale: locale, count)
                }

                let otherTemplate = try #require(countRule["other"] as? String)

                switch localeID {
                case "ar":
                    let zeroTemplate = try #require(countRule["zero"] as? String)
                    let oneTemplate = try #require(countRule["one"] as? String)
                    let twoTemplate = try #require(countRule["two"] as? String)
                    let fewTemplate = try #require(countRule["few"] as? String)
                    let manyTemplate = try #require(countRule["many"] as? String)
                    #expect(render(0) == String(format: zeroTemplate, locale: locale, 0), "ar/\(key) zero(0)")
                    #expect(render(1) == String(format: oneTemplate, locale: locale, 1), "ar/\(key) one(1)")
                    #expect(render(2) == String(format: twoTemplate, locale: locale, 2), "ar/\(key) two(2)")
                    #expect(render(3) == String(format: fewTemplate, locale: locale, 3), "ar/\(key) few(3)")
                    #expect(render(11) == String(format: manyTemplate, locale: locale, 11), "ar/\(key) many(11)")
                    #expect(render(100) == String(format: otherTemplate, locale: locale, 100), "ar/\(key) other(100)")
                    #expect(render(3) != render(11) && render(11) != render(100), "ar/\(key) few/many/other must be distinct")
                case "pl":
                    let oneTemplate = try #require(countRule["one"] as? String)
                    let fewTemplate = try #require(countRule["few"] as? String)
                    let manyTemplate = try #require(countRule["many"] as? String)
                    #expect(render(1) == String(format: oneTemplate, locale: locale, 1), "pl/\(key) one(1)")
                    #expect(render(3) == String(format: fewTemplate, locale: locale, 3), "pl/\(key) few(3)")
                    #expect(render(5) == String(format: manyTemplate, locale: locale, 5), "pl/\(key) many(5)")
                    #expect(render(1) != render(3) && render(3) != render(5), "pl/\(key) one/few/many must be distinct")
                case "ru":
                    let oneTemplate = try #require(countRule["one"] as? String)
                    let fewTemplate = try #require(countRule["few"] as? String)
                    let manyTemplate = try #require(countRule["many"] as? String)
                    #expect(render(1) == String(format: oneTemplate, locale: locale, 1), "ru/\(key) one(1)")
                    #expect(render(21) == String(format: oneTemplate, locale: locale, 21), "ru/\(key) one(21)")
                    #expect(render(3) == String(format: fewTemplate, locale: locale, 3), "ru/\(key) few(3)")
                    #expect(render(5) == String(format: manyTemplate, locale: locale, 5), "ru/\(key) many(5)")
                    #expect(render(1) != render(3) && render(3) != render(5), "ru/\(key) one/few/many must be distinct")
                case "fil":
                    // In CLDR Filipino, integers ending in 4/6/9 (like 4) take `other`.
                    let oneTemplate = try #require(countRule["one"] as? String)
                    #expect(render(1) == String(format: oneTemplate, locale: locale, 1), "fil/\(key) one(1)")
                    #expect(render(4) == String(format: otherTemplate, locale: locale, 4), "fil/\(key) other(4)")
                    #expect(render(1) != render(4), "fil/\(key) one/other must differ")
                case "en", "es", "fr", "it", "pt-BR":
                    let oneTemplate = try #require(countRule["one"] as? String)
                    #expect(render(1) == String(format: oneTemplate, locale: locale, 1), "\(localeID)/\(key) one(1)")
                    #expect(render(2) == String(format: otherTemplate, locale: locale, 2), "\(localeID)/\(key) other(2)")
                    #expect(render(1) != render(2), "\(localeID)/\(key) one/other must differ")
                case "ko", "vi", "zh-Hans", "zh-Hant":
                    #expect(render(1) == String(format: otherTemplate, locale: locale, 1), "\(localeID)/\(key) other(1)")
                    #expect(render(5) == String(format: otherTemplate, locale: locale, 5), "\(localeID)/\(key) other(5)")
                default:
                    Issue.record("Unhandled locale \(localeID)")
                }
            }
        }
    }
}

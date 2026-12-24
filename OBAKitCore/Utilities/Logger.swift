//
//  Logger.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OSLog

// Immutable (a single os.Logger, which is Sendable); @unchecked only because NSObject is not Sendable.
@objc(OBALogger) public final class Logger: NSObject, @unchecked Sendable {

    static let shared = Logger()

    private let logger: os.Logger
    private static let subsystem = Bundle.main.bundleIdentifier
    private static let category = "app"

    override init() {
        logger = os.Logger(subsystem: Self.subsystem, category: Self.category)
        super.init()
    }

    // MARK: - Log Access

    /// Returns log entries from OSLogStore for the app's subsystem
    /// - Parameter since: Optional date to filter logs from. If nil, returns logs since boot.
    /// - Returns: Array of log entries
    public static func getLogEntries(since date: Date? = nil) throws -> [OSLogEntryLog] {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let position: OSLogPosition
        if let date = date {
            position = store.position(date: date)
        } else {
            position = store.position(timeIntervalSinceLatestBoot: 0)
        }

        let predicate = NSPredicate(format: "subsystem == %@", subsystem)
        let entries = try store.getEntries(at: position, matching: predicate)

        return entries.compactMap { $0 as? OSLogEntryLog }
    }

    /// Reads and returns the combined content of all log entries
    public static func combinedLogContent() -> String {
        do {
            let entries = try getLogEntries()
            if entries.isEmpty {
                return ""
            }
            return entries.map { entry in
                let level = levelString(for: entry.level)
                let date = entry.date.formatted(.iso8601)
                return "[\(date)] [\(level)] \(entry.composedMessage)"
            }.joined(separator: "\n")
        } catch {
            return "Error reading logs: \(error.localizedDescription)"
        }
    }

    private static func levelString(for level: OSLogEntryLog.Level) -> String {
        switch level {
        case .undefined: return "UNDEFINED"
        case .debug: return "DEBUG"
        case .info: return "INFO"
        case .notice: return "NOTICE"
        case .error: return "ERROR"
        case .fault: return "FAULT"
        @unknown default: return "UNKNOWN"
        }
    }

    // MARK: - Redaction

    /// Matches authority `userinfo@` (`user@` or `user:password@`) in an http(s) URL,
    /// stopping at authority delimiters (`/`, `?`, `#`) so paths like `/@route`,
    /// queries, fragments, and plain email addresses are unaffected.
    private static let urlUserinfoPattern = try! NSRegularExpression( // swiftlint:disable:this force_try
        pattern: #"(https?://)[^\s/?#"<>{}\[\]]+@"#,
        options: [.caseInsensitive]
    )

    /// Matches the query of an http(s) URL, up to whitespace, trailing
    /// punctuation, or a character `.urlQueryAllowed` always percent-encodes
    /// (`"`, `<`, `>`, `{`, `}`, `[`, `]`). `'`, `(` and `)` stay raw in a query,
    /// as in a search for "Lincoln's", so they don't end it.
    private static let urlQueryPattern = try! NSRegularExpression( // swiftlint:disable:this force_try
        pattern: #"(https?://[^\s?#"<>{}\[\]]+)\?[^\s"<>{}\[\]]*?(?=[,.;]?(?:[\s"<>{}\[\]]|$))"#,
        options: [.caseInsensitive]
    )

    /// `message` with the query (#1732) and any authority userinfo, `user@` as
    /// well as `user:password@`, removed from every http(s) URL in it.
    ///
    /// Every message is logged `.public`, and callers often interpolate a raw
    /// error, whose description includes the failing URL. The query holds the
    /// region's API key, the install's `app_uid` and, for calls like
    /// stops-for-location, the rider's coordinates; custom region base URLs can
    /// also carry a user name or credentials in userinfo.
    static func redactingSensitiveURLParts(in message: String) -> String {
        guard message.contains("?") || message.contains("@") else { return message }

        var redacted = message
        if redacted.contains("@") {
            let range = NSRange(redacted.startIndex..., in: redacted)
            redacted = urlUserinfoPattern.stringByReplacingMatches(in: redacted, range: range, withTemplate: "$1")
        }
        if redacted.contains("?") {
            let range = NSRange(redacted.startIndex..., in: redacted)
            redacted = urlQueryPattern.stringByReplacingMatches(in: redacted, range: range, withTemplate: "$1")
        }
        return redacted
    }

    // MARK: - Info

    @objc public static func info(_ message: String) {
        shared.info(message)
    }

    func info(_ message: String) {
        logger.info("\(Self.redactingSensitiveURLParts(in: message), privacy: .public)")
    }

    // MARK: - Warn

    @objc public static func warn(_ message: String) {
        shared.warn(message)
    }

    func warn(_ message: String) {
        logger.warning("\(Self.redactingSensitiveURLParts(in: message), privacy: .public)")
    }

    // MARK: - Error

    @objc public static func error(_ message: String) {
        shared.error(message)
    }

    func error(_ message: String) {
        logger.error("\(Self.redactingSensitiveURLParts(in: message), privacy: .public)")
    }

    // MARK: - Performance Signposts

    /// Lightweight `OSSignposter` helpers for Instruments Points of Interest spans.
    public enum Signpost {
        private static let signposter = OSSignposter(subsystem: Logger.subsystem, category: "PointsOfInterest")

        public static func beginInterval(_ name: StaticString) -> OSSignpostIntervalState {
            let id = signposter.makeSignpostID()
            return signposter.beginInterval(name, id: id)
        }

        public static func endInterval(_ name: StaticString, _ state: OSSignpostIntervalState) {
            signposter.endInterval(name, state)
        }

        public static func emitEvent(_ name: StaticString) {
            signposter.emitEvent(name)
        }

        public static func measure<T>(_ name: StaticString, _ work: () throws -> T) rethrows -> T {
            let state = beginInterval(name)
            defer { endInterval(name, state) }
            return try work()
        }

        public static func measureAsync<T>(_ name: StaticString, _ work: () async throws -> T) async rethrows -> T {
            let state = beginInterval(name)
            defer { endInterval(name, state) }
            return try await work()
        }
    }
}

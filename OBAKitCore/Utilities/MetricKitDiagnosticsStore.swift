//
//  MetricKitDiagnosticsStore.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Synchronization

/// Privacy-preserving summary of an Apple MetricKit `MXMetricPayload`.
public struct MetricKitMetricSummary: Codable, Sendable, Equatable {
    public let recordedAt: Date
    public let timeStampBegin: Date
    public let timeStampEnd: Date
    public let appVersion: String?
    public let launchTimeToFirstDrawMs: Double?
    public let launchOptimizedTimeToFirstDrawMs: Double?
    public let hangDurationMs: Double?
    public let foregroundNormalExitCount: Int
    public let foregroundAbnormalExitCount: Int
    public let foregroundMemoryExitCount: Int
    public let foregroundWatchdogExitCount: Int
    public let backgroundNormalExitCount: Int
    public let backgroundAbnormalExitCount: Int
    public let backgroundMemoryExitCount: Int
    public let backgroundWatchdogExitCount: Int

    public init(
        recordedAt: Date = Date(),
        timeStampBegin: Date,
        timeStampEnd: Date,
        appVersion: String? = nil,
        launchTimeToFirstDrawMs: Double? = nil,
        launchOptimizedTimeToFirstDrawMs: Double? = nil,
        hangDurationMs: Double? = nil,
        foregroundNormalExitCount: Int = 0,
        foregroundAbnormalExitCount: Int = 0,
        foregroundMemoryExitCount: Int = 0,
        foregroundWatchdogExitCount: Int = 0,
        backgroundNormalExitCount: Int = 0,
        backgroundAbnormalExitCount: Int = 0,
        backgroundMemoryExitCount: Int = 0,
        backgroundWatchdogExitCount: Int = 0
    ) {
        self.recordedAt = recordedAt
        self.timeStampBegin = timeStampBegin
        self.timeStampEnd = timeStampEnd
        self.appVersion = appVersion.map { MetricKitPrivacyRedactor.sanitize($0) }
        self.launchTimeToFirstDrawMs = launchTimeToFirstDrawMs
        self.launchOptimizedTimeToFirstDrawMs = launchOptimizedTimeToFirstDrawMs
        self.hangDurationMs = hangDurationMs
        self.foregroundNormalExitCount = max(0, foregroundNormalExitCount)
        self.foregroundAbnormalExitCount = max(0, foregroundAbnormalExitCount)
        self.foregroundMemoryExitCount = max(0, foregroundMemoryExitCount)
        self.foregroundWatchdogExitCount = max(0, foregroundWatchdogExitCount)
        self.backgroundNormalExitCount = max(0, backgroundNormalExitCount)
        self.backgroundAbnormalExitCount = max(0, backgroundAbnormalExitCount)
        self.backgroundMemoryExitCount = max(0, backgroundMemoryExitCount)
        self.backgroundWatchdogExitCount = max(0, backgroundWatchdogExitCount)
    }
}

/// Redacted summary of a single crash entry in a MetricKit diagnostic payload.
public struct MetricKitCrashSummary: Codable, Sendable, Equatable {
    public let exceptionType: Int?
    public let exceptionCode: Int?
    public let signal: Int?
    public let terminationReason: String?

    public init(
        exceptionType: Int? = nil,
        exceptionCode: Int? = nil,
        signal: Int? = nil,
        terminationReason: String? = nil
    ) {
        self.exceptionType = exceptionType
        self.exceptionCode = exceptionCode
        self.signal = signal
        self.terminationReason = terminationReason.map { MetricKitPrivacyRedactor.sanitize($0) }
    }
}

/// Redacted summary of a single hang entry in a MetricKit diagnostic payload.
public struct MetricKitHangSummary: Codable, Sendable, Equatable {
    public let durationMs: Double

    public init(durationMs: Double) {
        self.durationMs = max(0, durationMs)
    }
}

/// Privacy-preserving summary of an Apple MetricKit `MXDiagnosticPayload`.
public struct MetricKitDiagnosticSummary: Codable, Sendable, Equatable {
    public let recordedAt: Date
    public let timeStampBegin: Date
    public let timeStampEnd: Date
    public let appVersion: String?
    public let crashCount: Int
    public let hangCount: Int
    public let diskWriteExceptionCount: Int
    public let cpuExceptionCount: Int
    public let crashes: [MetricKitCrashSummary]
    public let hangs: [MetricKitHangSummary]

    public init(
        recordedAt: Date = Date(),
        timeStampBegin: Date,
        timeStampEnd: Date,
        appVersion: String? = nil,
        crashCount: Int? = nil,
        hangCount: Int? = nil,
        diskWriteExceptionCount: Int = 0,
        cpuExceptionCount: Int = 0,
        crashes: [MetricKitCrashSummary] = [],
        hangs: [MetricKitHangSummary] = []
    ) {
        self.recordedAt = recordedAt
        self.timeStampBegin = timeStampBegin
        self.timeStampEnd = timeStampEnd
        self.appVersion = appVersion.map { MetricKitPrivacyRedactor.sanitize($0) }
        self.crashCount = max(0, crashCount ?? crashes.count)
        self.hangCount = max(0, hangCount ?? hangs.count)
        self.diskWriteExceptionCount = max(0, diskWriteExceptionCount)
        self.cpuExceptionCount = max(0, cpuExceptionCount)
        self.crashes = crashes
        self.hangs = hangs
    }
}

/// On-disk JSON envelope holding redacted MetricKit metric and diagnostic summaries.
public struct MetricKitDiagnosticsReport: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public var updatedAt: Date
    public var metricSummaries: [MetricKitMetricSummary]
    public var diagnosticSummaries: [MetricKitDiagnosticSummary]

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        updatedAt: Date = Date(),
        metricSummaries: [MetricKitMetricSummary] = [],
        diagnosticSummaries: [MetricKitDiagnosticSummary] = []
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.metricSummaries = metricSummaries
        self.diagnosticSummaries = diagnosticSummaries
    }

    public var isEmpty: Bool {
        metricSummaries.isEmpty && diagnosticSummaries.isEmpty
    }
}

/// Strips URLs, query secrets, coordinates, UUIDs, transit stop/trip IDs, and local paths
/// before any diagnostic string is persisted or exported.
public enum MetricKitPrivacyRedactor {
    private static let maxStringLength = 256

    // swiftlint:disable force_try
    private static let urlPattern = try! NSRegularExpression(
        pattern: #"https?://[^\s"<>]+"#,
        options: [.caseInsensitive]
    )
    private static let uuidPattern = try! NSRegularExpression(
        pattern: #"\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b"#,
        options: [.caseInsensitive]
    )
    private static let stopOrAgencyIDPattern = try! NSRegularExpression(
        pattern: #"\b\d+_[A-Za-z0-9_-]+\b"#
    )
    private static let labeledIDPattern = try! NSRegularExpression(
        pattern: #"\b(?:stop[_-]?id|trip[_-]?id|route[_-]?id|vehicle[_-]?id|user[_-]?id|device[_-]?id)\s*[:=]\s*[^\s,;]+"#,
        options: [.caseInsensitive]
    )
    private static let coordinatePairPattern = try! NSRegularExpression(
        pattern: #"[-+]?(?:[1-8]?\d\.\d{3,}|90\.0{3,})\s*,\s*[-+]?(?:180\.0{3,}|(?:1[0-7]\d|[1-9]?\d)\.\d{3,})"#
    )
    private static let labeledCoordinatePattern = try! NSRegularExpression(
        pattern: #"\b(?:lat(?:itude)?|lon(?:gitude)?)\s*[:=]\s*[-+]?\d+(?:\.\d+)?"#,
        options: [.caseInsensitive]
    )
    private static let containerPathPattern = try! NSRegularExpression(
        pattern: #"(?:/Users|/var/mobile/Containers|/private/var/mobile/Containers)/[^\s,;]+"#
    )
    // swiftlint:enable force_try

    public static func sanitize(_ raw: String) -> String {
        var result = Logger.redactingSensitiveURLParts(in: raw)
        let replacements: [(NSRegularExpression, String)] = [
            (urlPattern, "[REDACTED_URL]"),
            (uuidPattern, "[REDACTED_UUID]"),
            (labeledIDPattern, "[REDACTED_ID]"),
            (stopOrAgencyIDPattern, "[REDACTED_ID]"),
            (labeledCoordinatePattern, "[REDACTED_COORD]"),
            (coordinatePairPattern, "[REDACTED_COORD]"),
            (containerPathPattern, "[REDACTED_PATH]"),
        ]
        for (regex, template) in replacements {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: template)
        }
        if result.count > maxStringLength {
            result = String(result.prefix(maxStringLength))
        }
        return result
    }
}

/// Thread-safe local store for redacted MetricKit JSON diagnostics with size-capped file rotation.
public final class MetricKitDiagnosticsStore: Sendable {
    public static let defaultMaxFileSizeBytes = 64 * 1024
    public static let defaultMaxRotatedFiles = 1
    public static let activeFileName = "metrickit-diagnostics.json"

    public static let shared = MetricKitDiagnosticsStore()

    public let directoryURL: URL
    public let maxFileSizeBytes: Int
    public let maxRotatedFiles: Int

    private let lock = Mutex<Void>(())

    public init(
        directoryURL: URL? = nil,
        maxFileSizeBytes: Int = MetricKitDiagnosticsStore.defaultMaxFileSizeBytes,
        maxRotatedFiles: Int = MetricKitDiagnosticsStore.defaultMaxRotatedFiles
    ) {
        self.directoryURL = directoryURL ?? Self.defaultDirectoryURL()
        self.maxFileSizeBytes = max(512, maxFileSizeBytes)
        self.maxRotatedFiles = max(0, maxRotatedFiles)
    }

    public var activeFileURL: URL {
        directoryURL.appendingPathComponent(Self.activeFileName)
    }

    public func rotatedFileURL(index: Int) -> URL {
        directoryURL.appendingPathComponent("metrickit-diagnostics.\(index).json")
    }

    /// Persists a metric summary, rotating the active file if appending would exceed `maxFileSizeBytes`.
    public func recordMetricSummary(_ summary: MetricKitMetricSummary) {
        appendSummary(metric: summary, diagnostic: nil)
    }

    /// Persists a diagnostic summary, rotating the active file if appending would exceed `maxFileSizeBytes`.
    public func recordDiagnosticSummary(_ summary: MetricKitDiagnosticSummary) {
        appendSummary(metric: nil, diagnostic: summary)
    }

    /// Loads the active diagnostics report from disk, or `nil` if absent or unreadable.
    public func loadReport() -> MetricKitDiagnosticsReport? {
        lock.withLock { _ in
            readActiveReportLocked()
        }
    }

    /// Encodes every persisted summary, rotated files included, as pretty-printed sorted JSON, or `nil` if empty.
    public func exportedJSONData() -> Data? {
        lock.withLock { _ in
            guard let report = readFullReportLocked(), !report.isEmpty else {
                return nil
            }
            return try? makeEncoder().encode(report)
        }
    }

    /// Returns the pretty-printed redacted JSON diagnostics string, or `nil` if none are stored.
    public func exportedJSONString() -> String? {
        guard let data = exportedJSONData() else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Returns a formatted diagnostics section suitable for appending in the log viewer.
    public func formattedDiagnosticsSection() -> String? {
        guard let json = exportedJSONString(), !json.isEmpty else { return nil }
        return "=== MetricKit Diagnostics (Redacted JSON) ===\n\(json)"
    }

    /// Combines OSLog lines and persisted redacted MetricKit diagnostics for display.
    public func combinedLogAndDiagnosticsText(logs: String) -> String {
        let trimmedLogs = logs.trimmingCharacters(in: .whitespacesAndNewlines)
        let diagnosticsSection = formattedDiagnosticsSection()
        switch (trimmedLogs.isEmpty, diagnosticsSection) {
        case (false, let section?):
            return "\(trimmedLogs)\n\n\(section)"
        case (false, nil):
            return trimmedLogs
        case (true, let section?):
            return section
        case (true, nil):
            return ""
        }
    }

    /// Writes `metrickit-diagnostics.json` in `directory` for share-sheet export, returning `nil` if empty.
    public func writeExportFile(in directory: URL = FileManager.default.temporaryDirectory) throws -> URL? {
        guard let data = exportedJSONData() else { return nil }
        let fileURL = directory.appendingPathComponent(Self.activeFileName)
        try data.write(to: fileURL, options: .atomic)
        return fileURL
    }

    /// Deletes the active diagnostics file and all rotated backups.
    public func clear() {
        lock.withLock { _ in
            let fm = FileManager.default
            try? fm.removeItem(at: activeFileURL)
            if maxRotatedFiles > 0 {
                for index in 1...maxRotatedFiles {
                    try? fm.removeItem(at: rotatedFileURL(index: index))
                }
            }
        }
    }

    /// Lists existing diagnostic files (`active` first, then rotated backups) for verification.
    public func existingFileURLs() -> [URL] {
        lock.withLock { _ in
            let fm = FileManager.default
            var urls: [URL] = []
            if fm.fileExists(atPath: activeFileURL.path) {
                urls.append(activeFileURL)
            }
            if maxRotatedFiles > 0 {
                for index in 1...maxRotatedFiles {
                    let url = rotatedFileURL(index: index)
                    if fm.fileExists(atPath: url.path) {
                        urls.append(url)
                    }
                }
            }
            return urls
        }
    }

    static func defaultDirectoryURL(bundle: Bundle = .main) -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let rawBundleID = (bundle.object(forInfoDictionaryKey: "CFBundleIdentifier") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let bundleID = rawBundleID.flatMap { $0.isEmpty ? nil : $0 } ?? "org.opentransit.diagnostics"
        return appSupport
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("Diagnostics", isDirectory: true)
    }

    // MARK: - Private

    private func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private func readActiveReportLocked() -> MetricKitDiagnosticsReport? {
        readReportLocked(at: activeFileURL)
    }

    /// The rotated reports and the active one as a single report, oldest summaries first.
    /// Skips a file that is missing or unreadable, so it doesn't hide the others.
    private func readFullReportLocked() -> MetricKitDiagnosticsReport? {
        let rotatedURLs = (0..<maxRotatedFiles).reversed().map { rotatedFileURL(index: $0 + 1) }
        let reports = (rotatedURLs + [activeFileURL]).compactMap(readReportLocked(at:))
        guard let newest = reports.last else { return nil }
        return MetricKitDiagnosticsReport(
            updatedAt: newest.updatedAt,
            metricSummaries: reports.flatMap(\.metricSummaries),
            diagnosticSummaries: reports.flatMap(\.diagnosticSummaries)
        )
    }

    private func readReportLocked(at url: URL) -> MetricKitDiagnosticsReport? {
        guard let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? makeDecoder().decode(MetricKitDiagnosticsReport.self, from: data)
    }

    private func appendSummary(metric: MetricKitMetricSummary?, diagnostic: MetricKitDiagnosticSummary?) {
        lock.withLock { _ in
            let fm = FileManager.default
            try? fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)

            let encoder = makeEncoder()
            let now = metric?.recordedAt ?? diagnostic?.recordedAt ?? Date()
            var report = readActiveReportLocked() ?? MetricKitDiagnosticsReport(updatedAt: now)
            report.updatedAt = now
            if let metric {
                report.metricSummaries.append(metric)
            }
            if let diagnostic {
                report.diagnosticSummaries.append(diagnostic)
            }

            if let data = try? encoder.encode(report), data.count <= maxFileSizeBytes {
                try? data.write(to: activeFileURL, options: .atomic)
                return
            }

            // Exceeded cap: rotate the current active file and start a fresh report with the incoming entry.
            rotateFilesLocked(fileManager: fm)

            var freshReport = MetricKitDiagnosticsReport(updatedAt: now)
            if let metric {
                freshReport.metricSummaries = [metric]
            }
            if let diagnostic {
                freshReport.diagnosticSummaries = [fittedDiagnosticSummary(diagnostic, updatedAt: now, encoder: encoder)]
            }

            if let freshData = try? encoder.encode(freshReport) {
                try? freshData.write(to: activeFileURL, options: .atomic)
            }
        }
    }

    private func fittedDiagnosticSummary(
        _ summary: MetricKitDiagnosticSummary,
        updatedAt: Date,
        encoder: JSONEncoder
    ) -> MetricKitDiagnosticSummary {
        var candidate = summary
        while true {
            let probe = MetricKitDiagnosticsReport(updatedAt: updatedAt, diagnosticSummaries: [candidate])
            if let data = try? encoder.encode(probe), data.count <= maxFileSizeBytes {
                return candidate
            }
            if !candidate.crashes.isEmpty {
                let nextCrashes = Array(candidate.crashes.dropLast())
                candidate = MetricKitDiagnosticSummary(
                    recordedAt: candidate.recordedAt,
                    timeStampBegin: candidate.timeStampBegin,
                    timeStampEnd: candidate.timeStampEnd,
                    appVersion: candidate.appVersion,
                    crashCount: candidate.crashCount,
                    hangCount: candidate.hangCount,
                    diskWriteExceptionCount: candidate.diskWriteExceptionCount,
                    cpuExceptionCount: candidate.cpuExceptionCount,
                    crashes: nextCrashes,
                    hangs: candidate.hangs
                )
            } else if !candidate.hangs.isEmpty {
                let nextHangs = Array(candidate.hangs.dropLast())
                candidate = MetricKitDiagnosticSummary(
                    recordedAt: candidate.recordedAt,
                    timeStampBegin: candidate.timeStampBegin,
                    timeStampEnd: candidate.timeStampEnd,
                    appVersion: candidate.appVersion,
                    crashCount: candidate.crashCount,
                    hangCount: candidate.hangCount,
                    diskWriteExceptionCount: candidate.diskWriteExceptionCount,
                    cpuExceptionCount: candidate.cpuExceptionCount,
                    crashes: candidate.crashes,
                    hangs: nextHangs
                )
            } else {
                return candidate
            }
        }
    }

    private func rotateFilesLocked(fileManager: FileManager) {
        guard fileManager.fileExists(atPath: activeFileURL.path) else { return }

        if maxRotatedFiles == 0 {
            try? fileManager.removeItem(at: activeFileURL)
            return
        }

        let oldest = rotatedFileURL(index: maxRotatedFiles)
        try? fileManager.removeItem(at: oldest)

        if maxRotatedFiles > 1 {
            for index in stride(from: maxRotatedFiles - 1, through: 1, by: -1) {
                let source = rotatedFileURL(index: index)
                let destination = rotatedFileURL(index: index + 1)
                if fileManager.fileExists(atPath: source.path) {
                    try? fileManager.moveItem(at: source, to: destination)
                }
            }
        }

        try? fileManager.moveItem(at: activeFileURL, to: rotatedFileURL(index: 1))
    }
}

//
//  MetricKitSubscriberTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import SwiftUI
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import App
@testable import OBAKit
@testable import OBAKitCore

private nonisolated final class MockMetricKitManager: MetricKitManaging {
    private struct State {
        var addCount = 0
        var removeCount = 0
        var activeIDs: [ObjectIdentifier] = []
    }

    private let state = Mutex(State())

    var addCount: Int { state.withLock { $0.addCount } }
    var removeCount: Int { state.withLock { $0.removeCount } }
    var activeSubscriberCount: Int { state.withLock { $0.activeIDs.count } }

    func addSubscriber(_ subscriber: AnyObject) {
        let id = ObjectIdentifier(subscriber)
        state.withLock {
            $0.addCount += 1
            if !$0.activeIDs.contains(id) {
                $0.activeIDs.append(id)
            }
        }
    }

    func removeSubscriber(_ subscriber: AnyObject) {
        let id = ObjectIdentifier(subscriber)
        state.withLock {
            $0.removeCount += 1
            $0.activeIDs.removeAll { $0 == id }
        }
    }
}

private nonisolated struct StubMetricPayload: MetricKitMetricPayloadInput {
    var timeStampBegin: Date
    var timeStampEnd: Date
    var appVersion: String?
    var launchTimeToFirstDrawMs: Double?
    var launchOptimizedTimeToFirstDrawMs: Double?
    var hangDurationMs: Double?
    var foregroundNormalExitCount: Int = 0
    var foregroundAbnormalExitCount: Int = 0
    var foregroundMemoryExitCount: Int = 0
    var foregroundWatchdogExitCount: Int = 0
    var backgroundNormalExitCount: Int = 0
    var backgroundAbnormalExitCount: Int = 0
    var backgroundMemoryExitCount: Int = 0
    var backgroundWatchdogExitCount: Int = 0
}

private nonisolated struct StubDiagnosticPayload: MetricKitDiagnosticPayloadInput {
    var timeStampBegin: Date
    var timeStampEnd: Date
    var appVersion: String?
    var crashes: [MetricKitCrashSummary] = []
    var hangs: [MetricKitHangSummary] = []
    var diskWriteExceptionCount: Int = 0
    var cpuExceptionCount: Int = 0
}

private nonisolated final class StubDiagnosticsBundle: Bundle, @unchecked Sendable {
    var stubBundleIdentifier: Any?

    override func object(forInfoDictionaryKey key: String) -> Any? {
        if key == "CFBundleIdentifier" {
            return stubBundleIdentifier
        }
        return super.object(forInfoDictionaryKey: key)
    }
}

@MainActor
@Suite(.serialized)
final class MetricKitSubscriberTests: OBATestCase {

    private func makeDiagnosticsStore(maxFileSizeBytes: Int = 64 * 1024, maxRotatedFiles: Int = 2) -> MetricKitDiagnosticsStore {
        let dir = temporaryDirectory.appendingPathComponent("diagnostics-\(UUID().uuidString)", isDirectory: true)
        return MetricKitDiagnosticsStore(
            directoryURL: dir,
            maxFileSizeBytes: maxFileSizeBytes,
            maxRotatedFiles: maxRotatedFiles
        )
    }

    @Test func `Metric and diagnostic payloads digest into persisted redacted JSON`() throws {
        let store = makeDiagnosticsStore()
        let manager = MockMetricKitManager()
        let subscriber = MetricKitSubscriber(manager: manager, store: store)

        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let end = Date(timeIntervalSince1970: 1_700_086_400)

        subscriber.ingestMetricPayloads([
            StubMetricPayload(
                timeStampBegin: start,
                timeStampEnd: end,
                appVersion: "26.5.0",
                launchTimeToFirstDrawMs: 412.5,
                launchOptimizedTimeToFirstDrawMs: 280.0,
                hangDurationMs: 140.0,
                foregroundNormalExitCount: 12,
                foregroundAbnormalExitCount: 1,
                foregroundMemoryExitCount: 2,
                foregroundWatchdogExitCount: 0,
                backgroundNormalExitCount: 4,
                backgroundAbnormalExitCount: 0,
                backgroundMemoryExitCount: 1,
                backgroundWatchdogExitCount: 1
            )
        ], recordedAt: end)

        subscriber.ingestDiagnosticPayloads([
            StubDiagnosticPayload(
                timeStampBegin: start,
                timeStampEnd: end,
                appVersion: "26.5.0",
                crashes: [
                    MetricKitCrashSummary(
                        exceptionType: 1,
                        exceptionCode: 1,
                        signal: 11,
                        terminationReason: "Namespace SIGNAL, Code 11 Segmentation fault"
                    )
                ],
                hangs: [
                    MetricKitHangSummary(durationMs: 525.0)
                ],
                diskWriteExceptionCount: 2,
                cpuExceptionCount: 1
            )
        ], recordedAt: end)

        let report = try #require(store.loadReport())
        #expect(report.schemaVersion == MetricKitDiagnosticsReport.currentSchemaVersion)
        #expect(report.metricSummaries.count == 1)
        #expect(report.diagnosticSummaries.count == 1)

        let metric = try #require(report.metricSummaries.first)
        #expect(metric.launchTimeToFirstDrawMs == 412.5)
        #expect(metric.launchOptimizedTimeToFirstDrawMs == 280.0)
        #expect(metric.hangDurationMs == 140.0)
        #expect(metric.foregroundAbnormalExitCount == 1)
        #expect(metric.backgroundWatchdogExitCount == 1)

        let diagnostic = try #require(report.diagnosticSummaries.first)
        #expect(diagnostic.crashCount == 1)
        #expect(diagnostic.hangCount == 1)
        #expect(diagnostic.diskWriteExceptionCount == 2)
        #expect(diagnostic.cpuExceptionCount == 1)
        #expect(diagnostic.crashes.first?.signal == 11)
        #expect(diagnostic.hangs.first?.durationMs == 525.0)

        let jsonString = try #require(store.exportedJSONString())
        #expect(jsonString.contains("\"launchTimeToFirstDrawMs\" : 412.5"))
        #expect(jsonString.contains("\"crashCount\" : 1"))
    }

    @Test func `Redactor strips stop IDs, UUIDs, coordinates, URLs, and user paths`() throws {
        let store = makeDiagnosticsStore()
        let manager = MockMetricKitManager()
        let subscriber = MetricKitSubscriber(manager: manager, store: store)

        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let end = Date(timeIntervalSince1970: 1_700_003_600)

        let dirtyText = [
            "Crash near stop 1_75403",
            "stop_id=40_565",
            "trip_id:1_998877",
            "uuid=550E8400-E29B-41D4-A716-446655440000",
            "coords 47.6062,-122.3321",
            "lat=47.6550 lon=-122.3080",
            "https://api.example.com/api/where/stop.json?key=SECRET&lat=47.6&lon=-122.3",
            "/Users/alice/Library/Containers/app"
        ].joined(separator: " ")

        subscriber.ingestDiagnosticPayloads([
            StubDiagnosticPayload(
                timeStampBegin: start,
                timeStampEnd: end,
                appVersion: "26.5.0 stop_id=1_100 550E8400-E29B-41D4-A716-446655440000",
                crashes: [
                    MetricKitCrashSummary(
                        exceptionType: 6,
                        exceptionCode: 0,
                        signal: 6,
                        terminationReason: dirtyText
                    )
                ]
            )
        ], recordedAt: end)

        let jsonString = try #require(store.exportedJSONString())
        let forbiddenTokens = [
            "1_75403",
            "40_565",
            "1_998877",
            "1_100",
            "550E8400-E29B-41D4-A716-446655440000",
            "47.6062",
            "-122.3321",
            "47.6550",
            "-122.3080",
            "SECRET",
            "api.example.com",
            "/Users/alice",
        ]
        for token in forbiddenTokens {
            #expect(!jsonString.contains(token), "Redacted JSON unexpectedly contained PII token: \(token)")
        }
    }

    @Test func `Store rotates files when appending exceeds size cap`() throws {
        let cap = 700
        let store = makeDiagnosticsStore(maxFileSizeBytes: cap, maxRotatedFiles: 2)
        let manager = MockMetricKitManager()
        let subscriber = MetricKitSubscriber(manager: manager, store: store)

        let base = Date(timeIntervalSince1970: 1_700_000_000)
        for index in 0..<8 {
            let begin = base.addingTimeInterval(Double(index) * 3600)
            let end = begin.addingTimeInterval(3600)
            subscriber.ingestMetricPayloads([
                StubMetricPayload(
                    timeStampBegin: begin,
                    timeStampEnd: end,
                    appVersion: "26.5.\(index)",
                    launchTimeToFirstDrawMs: Double(200 + index),
                    hangDurationMs: Double(10 + index),
                    foregroundNormalExitCount: index
                )
            ], recordedAt: end)
        }

        let activeData = try Data(contentsOf: store.activeFileURL)
        #expect(activeData.count <= cap, "Active file exceeded cap: \(activeData.count) > \(cap)")

        let files = store.existingFileURLs()
        #expect(files.count == 3, "Expected active + 2 rotated files, got \(files.map(\.lastPathComponent).joined(separator: ", "))")
        #expect(FileManager.default.fileExists(atPath: store.rotatedFileURL(index: 1).path))
        #expect(FileManager.default.fileExists(atPath: store.rotatedFileURL(index: 2).path))
        #expect(!FileManager.default.fileExists(atPath: store.rotatedFileURL(index: 3).path))
    }

    /// Rotation used to leave the export and the log viewer with only the newest summary.
    @Test func `Export and log viewer keep the summaries in rotated files, oldest first`() throws {
        // Too small for two summaries, so each one rotates the file before it.
        let store = makeDiagnosticsStore(maxFileSizeBytes: 512, maxRotatedFiles: 2)
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        for index in 0..<3 {
            let end = base.addingTimeInterval(Double(index) * 3600)
            store.recordDiagnosticSummary(MetricKitDiagnosticSummary(
                recordedAt: end,
                timeStampBegin: end.addingTimeInterval(-3600),
                timeStampEnd: end,
                appVersion: "26.5.\(index)",
                crashCount: 1
            ))
        }
        try #require(store.existingFileURLs().count == 3)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let exportURL = try #require(try store.writeExportFile(in: temporaryDirectory))
        let exported = try decoder.decode(MetricKitDiagnosticsReport.self, from: Data(contentsOf: exportURL))
        #expect(exported.diagnosticSummaries.map(\.appVersion) == ["26.5.0", "26.5.1", "26.5.2"])
        #expect(exported.updatedAt == base.addingTimeInterval(2 * 3600))

        let displayed = store.combinedLogAndDiagnosticsText(logs: "")
        #expect(displayed.contains("26.5.0"))

        // An unreadable active file doesn't hide the rotated ones.
        try Data("not JSON".utf8).write(to: store.activeFileURL)
        let remaining = try decoder.decode(MetricKitDiagnosticsReport.self, from: try #require(store.exportedJSONData()))
        #expect(remaining.diagnosticSummaries.map(\.appVersion) == ["26.5.0", "26.5.1"])
    }

    /// Both files used to be offered as plain data, which hides them from apps that take text or JSON.
    @Test(arguments: [("app-logs.txt", UTType.plainText), ("metrickit-diagnostics.json", UTType.json)])
    func `A shared diagnostics file is offered as its own type`(filename: String, contentType: UTType) async throws {
        let contents = Data("{}".utf8)
        let provider = NSItemProvider()
        provider.register(ExportedDiagnosticFile(filename: filename, contentType: contentType, data: contents))

        #expect(provider.registeredTypeIdentifiers == [contentType.identifier])

        let shared: (name: String, data: Data) = try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadFileRepresentation(for: contentType) { url, _, error in
                continuation.resume(with: Result {
                    guard let url else { throw error ?? CocoaError(.fileNoSuchFile) }
                    return (url.lastPathComponent, try Data(contentsOf: url))
                })
            }
        }
        #expect(shared.name == filename)
        #expect(shared.data == contents)
    }

    @Test func `Oversized single diagnostic payload trims sub-entries to stay within size cap`() throws {
        let cap = 600
        let store = makeDiagnosticsStore(maxFileSizeBytes: cap, maxRotatedFiles: 1)
        let crashes = (0..<20).map { index in
            MetricKitCrashSummary(
                exceptionType: index,
                exceptionCode: index,
                signal: 11,
                terminationReason: "Termination reason #\(index)"
            )
        }
        let summary = MetricKitDiagnosticSummary(
            recordedAt: Date(timeIntervalSince1970: 1_700_000_000),
            timeStampBegin: Date(timeIntervalSince1970: 1_699_996_400),
            timeStampEnd: Date(timeIntervalSince1970: 1_700_000_000),
            appVersion: "26.5.0",
            crashCount: crashes.count,
            hangCount: 0,
            crashes: crashes
        )

        store.recordDiagnosticSummary(summary)

        let data = try Data(contentsOf: store.activeFileURL)
        #expect(data.count <= cap, "Single oversized summary exceeded cap: \(data.count) > \(cap)")
        let report = try #require(store.loadReport())
        #expect(report.diagnosticSummaries.first?.crashCount == 20)
        #expect((report.diagnosticSummaries.first?.crashes.count ?? 20) < 20)
    }

    @Test func `Subscriber start, stop, and deinit cleanly manage MetricKit registration`() {
        let manager = MockMetricKitManager()
        let store = makeDiagnosticsStore()

        do {
            let subscriber = MetricKitSubscriber(manager: manager, store: store)
            #expect(!subscriber.subscribed)

            subscriber.start()
            subscriber.start() // idempotent
            #expect(subscriber.subscribed)
            #expect(manager.addCount == 1)
            #expect(manager.activeSubscriberCount == 1)

            subscriber.stop()
            subscriber.stop() // idempotent
            #expect(!subscriber.subscribed)
            #expect(manager.removeCount == 1)
            #expect(manager.activeSubscriberCount == 0)

            subscriber.start()
            #expect(manager.addCount == 2)
            #expect(manager.activeSubscriberCount == 1)
        }

        // Releasing subscriber while active tears down registration on deinit.
        #expect(manager.removeCount == 2)
        #expect(manager.activeSubscriberCount == 0)
    }

    @Test func `LogViewerViewController exports persisted MetricKit diagnostics JSON`() async throws {
        let store = makeDiagnosticsStore()
        store.recordMetricSummary(
            MetricKitMetricSummary(
                recordedAt: Date(timeIntervalSince1970: 1_700_000_000),
                timeStampBegin: Date(timeIntervalSince1970: 1_699_996_400),
                timeStampEnd: Date(timeIntervalSince1970: 1_700_000_000),
                appVersion: "26.5.0",
                launchTimeToFirstDrawMs: 310.0
            )
        )

        let application = buildApplication(queue: OperationQueue(), dataLoader: MockDataLoader(testName: name))
        let controller = LogViewerViewController(application: application, diagnosticsStore: store)
        let exportItems = await controller.makeExportItems()

        let jsonFile = try #require(exportItems.first { $0.lastPathComponent == MetricKitDiagnosticsStore.activeFileName })
        let exportedData = try Data(contentsOf: jsonFile)
        let exportedText = try #require(String(data: exportedData, encoding: .utf8))
        #expect(exportedText.contains("\"launchTimeToFirstDrawMs\" : 310"))

        let combined = store.combinedLogAndDiagnosticsText(logs: "")
        #expect(combined.contains("MetricKit Diagnostics"))
        #expect(combined.contains("310"))

        let render = try HostedRender(
            NavigationStack { MoreLogsView(diagnosticsStore: store) },
            size: CGSize(width: 402, height: 874)
        )
        #expect(render.width > 0 && render.height > 0)
    }

    @Test func `defaultDirectoryURL uses CFBundleIdentifier and falls back when missing or blank`() throws {
        let bundleDir = temporaryDirectory.appendingPathComponent("bundle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: bundleDir, withIntermediateDirectories: true)
        let bundle = try #require(StubDiagnosticsBundle(path: bundleDir.path))

        bundle.stubBundleIdentifier = "  org.example.transit  "
        let namedURL = MetricKitDiagnosticsStore.defaultDirectoryURL(bundle: bundle)
        #expect(namedURL.lastPathComponent == "Diagnostics")
        #expect(namedURL.deletingLastPathComponent().lastPathComponent == "org.example.transit")

        for missingValue: Any? in [nil, "", "   \n", 42] {
            bundle.stubBundleIdentifier = missingValue
            let fallbackURL = MetricKitDiagnosticsStore.defaultDirectoryURL(bundle: bundle)
            #expect(fallbackURL.lastPathComponent == "Diagnostics")
            #expect(fallbackURL.deletingLastPathComponent().lastPathComponent == "org.opentransit.diagnostics")
        }
    }
}

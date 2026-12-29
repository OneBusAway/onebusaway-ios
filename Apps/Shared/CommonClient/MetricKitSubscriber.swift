//
//  MetricKitSubscriber.swift
//  App
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
#if canImport(MetricKit)
import MetricKit
#endif
import Synchronization
import OBAKitCore

/// Abstraction over `MXMetricManager` so tests can verify subscription lifecycle without
/// touching the system MetricKit daemon on Simulator.
nonisolated protocol MetricKitManaging: Sendable {
    func addSubscriber(_ subscriber: AnyObject)
    func removeSubscriber(_ subscriber: AnyObject)
}

#if canImport(MetricKit)
nonisolated struct SystemMetricKitManager: MetricKitManaging {
    func addSubscriber(_ subscriber: AnyObject) {
        guard let mxSubscriber = subscriber as? any MXMetricManagerSubscriber else { return }
        MXMetricManager.shared.add(mxSubscriber)
    }

    func removeSubscriber(_ subscriber: AnyObject) {
        guard let mxSubscriber = subscriber as? any MXMetricManagerSubscriber else { return }
        MXMetricManager.shared.remove(mxSubscriber)
    }
}
#endif

/// Protocol representation of a MetricKit metric payload so tests can deterministically inject
/// launch, hang, and exit metrics on iOS Simulator.
nonisolated protocol MetricKitMetricPayloadInput {
    var timeStampBegin: Date { get }
    var timeStampEnd: Date { get }
    var appVersion: String? { get }
    var launchTimeToFirstDrawMs: Double? { get }
    var launchOptimizedTimeToFirstDrawMs: Double? { get }
    var hangDurationMs: Double? { get }
    var foregroundNormalExitCount: Int { get }
    var foregroundAbnormalExitCount: Int { get }
    var foregroundMemoryExitCount: Int { get }
    var foregroundWatchdogExitCount: Int { get }
    var backgroundNormalExitCount: Int { get }
    var backgroundAbnormalExitCount: Int { get }
    var backgroundMemoryExitCount: Int { get }
    var backgroundWatchdogExitCount: Int { get }
}

/// Protocol representation of a MetricKit diagnostic payload so tests can deterministically inject
/// crash, hang, disk-write, and CPU diagnostics on iOS Simulator.
nonisolated protocol MetricKitDiagnosticPayloadInput {
    var timeStampBegin: Date { get }
    var timeStampEnd: Date { get }
    var appVersion: String? { get }
    var crashes: [MetricKitCrashSummary] { get }
    var hangs: [MetricKitHangSummary] { get }
    var diskWriteExceptionCount: Int { get }
    var cpuExceptionCount: Int { get }
}

/// Subscribes to Apple `MetricKit` (`MXMetricManager`) and persists privacy-redacted crash,
/// hang, launch, and exit summaries into `MetricKitDiagnosticsStore`.
nonisolated final class MetricKitSubscriber {
    private let manager: any MetricKitManaging
    private let store: MetricKitDiagnosticsStore
    private let isSubscribed = Mutex(false)
    #if canImport(MetricKit)
    private let proxy: SubscriberProxy
    #else
    private let proxy = NSObject()
    #endif

    init(
        manager: any MetricKitManaging = SystemMetricKitManager(),
        store: MetricKitDiagnosticsStore = .shared
    ) {
        self.manager = manager
        self.store = store
        #if canImport(MetricKit)
        self.proxy = SubscriberProxy(store: store)
        #endif
    }

    deinit {
        stop()
    }

    var subscribed: Bool {
        isSubscribed.withLock { $0 }
    }

    func start() {
        let shouldAdd = isSubscribed.withLock { current -> Bool in
            guard !current else { return false }
            current = true
            return true
        }
        guard shouldAdd else { return }
        manager.addSubscriber(proxy)
    }

    func stop() {
        let shouldRemove = isSubscribed.withLock { current -> Bool in
            guard current else { return false }
            current = false
            return true
        }
        guard shouldRemove else { return }
        manager.removeSubscriber(proxy)
    }

    func ingestMetricPayloads(_ payloads: [any MetricKitMetricPayloadInput], recordedAt: Date = Date()) {
        Self.ingestMetricPayloads(payloads, into: store, recordedAt: recordedAt)
    }

    func ingestDiagnosticPayloads(_ payloads: [any MetricKitDiagnosticPayloadInput], recordedAt: Date = Date()) {
        Self.ingestDiagnosticPayloads(payloads, into: store, recordedAt: recordedAt)
    }

    fileprivate static func ingestMetricPayloads(
        _ payloads: [any MetricKitMetricPayloadInput],
        into store: MetricKitDiagnosticsStore,
        recordedAt: Date = Date()
    ) {
        for payload in payloads {
            let summary = MetricKitMetricSummary(
                recordedAt: recordedAt,
                timeStampBegin: payload.timeStampBegin,
                timeStampEnd: payload.timeStampEnd,
                appVersion: payload.appVersion,
                launchTimeToFirstDrawMs: payload.launchTimeToFirstDrawMs,
                launchOptimizedTimeToFirstDrawMs: payload.launchOptimizedTimeToFirstDrawMs,
                hangDurationMs: payload.hangDurationMs,
                foregroundNormalExitCount: payload.foregroundNormalExitCount,
                foregroundAbnormalExitCount: payload.foregroundAbnormalExitCount,
                foregroundMemoryExitCount: payload.foregroundMemoryExitCount,
                foregroundWatchdogExitCount: payload.foregroundWatchdogExitCount,
                backgroundNormalExitCount: payload.backgroundNormalExitCount,
                backgroundAbnormalExitCount: payload.backgroundAbnormalExitCount,
                backgroundMemoryExitCount: payload.backgroundMemoryExitCount,
                backgroundWatchdogExitCount: payload.backgroundWatchdogExitCount
            )
            store.recordMetricSummary(summary)
        }
    }

    fileprivate static func ingestDiagnosticPayloads(
        _ payloads: [any MetricKitDiagnosticPayloadInput],
        into store: MetricKitDiagnosticsStore,
        recordedAt: Date = Date()
    ) {
        for payload in payloads {
            let summary = MetricKitDiagnosticSummary(
                recordedAt: recordedAt,
                timeStampBegin: payload.timeStampBegin,
                timeStampEnd: payload.timeStampEnd,
                appVersion: payload.appVersion,
                crashCount: payload.crashes.count,
                hangCount: payload.hangs.count,
                diskWriteExceptionCount: payload.diskWriteExceptionCount,
                cpuExceptionCount: payload.cpuExceptionCount,
                crashes: payload.crashes,
                hangs: payload.hangs
            )
            store.recordDiagnosticSummary(summary)
        }
    }
}

#if canImport(MetricKit)
private nonisolated final class SubscriberProxy: NSObject, MXMetricManagerSubscriber {
    private let store: MetricKitDiagnosticsStore

    init(store: MetricKitDiagnosticsStore) {
        self.store = store
        super.init()
    }

    func didReceive(_ payloads: [MXMetricPayload]) {
        MetricKitSubscriber.ingestMetricPayloads(payloads, into: store)
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        MetricKitSubscriber.ingestDiagnosticPayloads(payloads, into: store)
    }
}

nonisolated extension MXMetricPayload: MetricKitMetricPayloadInput {
    var appVersion: String? {
        metaData?.applicationBuildVersion
    }

    var launchTimeToFirstDrawMs: Double? {
        Self.averageDurationMs(from: applicationLaunchMetrics?.histogrammedTimeToFirstDraw)
    }

    var launchOptimizedTimeToFirstDrawMs: Double? {
        Self.averageDurationMs(from: applicationLaunchMetrics?.histogrammedOptimizedTimeToFirstDraw)
    }

    var hangDurationMs: Double? {
        Self.averageDurationMs(from: applicationResponsivenessMetrics?.histogrammedApplicationHangTime)
    }

    var foregroundNormalExitCount: Int {
        Int(applicationExitMetrics?.foregroundExitData.cumulativeNormalAppExitCount ?? 0)
    }

    var foregroundAbnormalExitCount: Int {
        let fg = applicationExitMetrics?.foregroundExitData
        return Int(
            (fg?.cumulativeAbnormalExitCount ?? 0)
                + (fg?.cumulativeBadAccessExitCount ?? 0)
                + (fg?.cumulativeIllegalInstructionExitCount ?? 0)
        )
    }

    var foregroundMemoryExitCount: Int {
        Int(applicationExitMetrics?.foregroundExitData.cumulativeMemoryResourceLimitExitCount ?? 0)
    }

    var foregroundWatchdogExitCount: Int {
        Int(applicationExitMetrics?.foregroundExitData.cumulativeAppWatchdogExitCount ?? 0)
    }

    var backgroundNormalExitCount: Int {
        Int(applicationExitMetrics?.backgroundExitData.cumulativeNormalAppExitCount ?? 0)
    }

    var backgroundAbnormalExitCount: Int {
        let bg = applicationExitMetrics?.backgroundExitData
        return Int(
            (bg?.cumulativeAbnormalExitCount ?? 0)
                + (bg?.cumulativeBadAccessExitCount ?? 0)
                + (bg?.cumulativeIllegalInstructionExitCount ?? 0)
        )
    }

    var backgroundMemoryExitCount: Int {
        let bg = applicationExitMetrics?.backgroundExitData
        return Int(
            (bg?.cumulativeMemoryResourceLimitExitCount ?? 0)
                + (bg?.cumulativeMemoryPressureExitCount ?? 0)
        )
    }

    var backgroundWatchdogExitCount: Int {
        Int(applicationExitMetrics?.backgroundExitData.cumulativeAppWatchdogExitCount ?? 0)
    }

    private static func averageDurationMs(from histogram: MXHistogram<UnitDuration>?) -> Double? {
        guard let histogram, histogram.totalBucketCount > 0 else { return nil }
        var totalCount = 0
        var weightedMs = 0.0
        for case let bucket as MXHistogramBucket<UnitDuration> in histogram.bucketEnumerator {
            let startMs = bucket.bucketStart.converted(to: .milliseconds).value
            let endMs = bucket.bucketEnd.converted(to: .milliseconds).value
            let midpointMs = (startMs + endMs) / 2.0
            weightedMs += midpointMs * Double(bucket.bucketCount)
            totalCount += bucket.bucketCount
        }
        guard totalCount > 0 else { return nil }
        return weightedMs / Double(totalCount)
    }
}

nonisolated extension MXDiagnosticPayload: MetricKitDiagnosticPayloadInput {
    var appVersion: String? {
        crashDiagnostics?.first?.metaData.applicationBuildVersion
            ?? hangDiagnostics?.first?.metaData.applicationBuildVersion
            ?? diskWriteExceptionDiagnostics?.first?.metaData.applicationBuildVersion
            ?? cpuExceptionDiagnostics?.first?.metaData.applicationBuildVersion
    }

    var crashes: [MetricKitCrashSummary] {
        (crashDiagnostics ?? []).map { crash in
            MetricKitCrashSummary(
                exceptionType: crash.exceptionType?.intValue,
                exceptionCode: crash.exceptionCode?.intValue,
                signal: crash.signal?.intValue,
                terminationReason: crash.terminationReason
            )
        }
    }

    var hangs: [MetricKitHangSummary] {
        (hangDiagnostics ?? []).map { hang in
            MetricKitHangSummary(durationMs: hang.hangDuration.converted(to: .milliseconds).value)
        }
    }

    var diskWriteExceptionCount: Int {
        diskWriteExceptionDiagnostics?.count ?? 0
    }

    var cpuExceptionCount: Int {
        cpuExceptionDiagnostics?.count ?? 0
    }
}
#endif

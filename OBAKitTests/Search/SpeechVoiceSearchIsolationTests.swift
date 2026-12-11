//
//  SpeechVoiceSearchIsolationTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import AVFoundation
import Foundation
import Speech
import Testing
@testable import OBAKit

/// The audio tap and the speech-authorization handler run off the main actor.
/// A `@MainActor` closure traps there (`swift_task_reportUnexpectedExecutor`).
/// These call the same helpers production installs, from a background executor.
@Suite(.serialized)
struct SpeechVoiceSearchIsolationTests {

    @Test nonisolated func `Audio tap block appends off the main actor`() async {
        await Task.detached {
            let request = SFSpeechAudioBufferRecognitionRequest()
            let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1)!
            buffer.frameLength = 1
            let block = SpeechVoiceSearchController.captureTapBlock(appendingTo: request)
            block(buffer, AVAudioTime())
        }.value
    }

    @Test nonisolated func `Speech authorization handler resumes off the main actor`() async {
        let authorized = await Task.detached {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                let handler = SpeechVoiceSearchController.speechAuthorizationHandler { granted in
                    continuation.resume(returning: granted)
                }
                handler(.authorized)
            }
        }.value

        #expect(authorized)
    }

    @Test nonisolated func `Speech recognition handler forwards cancellation off the main actor`() async {
        let received = await Task.detached {
            await withCheckedContinuation { (continuation: CheckedContinuation<SpeechRecognitionUpdate, Never>) in
                let handler = SpeechVoiceSearchController.recognitionTaskHandler { update in
                    continuation.resume(returning: update)
                }
                handler(nil, NSError(domain: "kAFAssistantErrorDomain", code: 216))
            }
        }.value

        #expect(received == .cancelled)
    }

    @Test nonisolated func `Audio interruption handler forwards interruption type off the main actor`() async {
        let received = await Task.detached {
            await withCheckedContinuation { (continuation: CheckedContinuation<AVAudioSession.InterruptionType?, Never>) in
                let handler = SpeechVoiceSearchController.interruptionNotificationHandler { type in
                    continuation.resume(returning: type)
                }
                handler(Notification(
                    name: AVAudioSession.interruptionNotification,
                    object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue]
                ))
            }
        }.value

        #expect(received == .began)
    }

    @Test nonisolated func `Audio route change handler forwards reason off the main actor`() async {
        let received = await Task.detached {
            await withCheckedContinuation { (continuation: CheckedContinuation<AVAudioSession.RouteChangeReason?, Never>) in
                let handler = SpeechVoiceSearchController.routeChangeNotificationHandler { reason in
                    continuation.resume(returning: reason)
                }
                handler(Notification(
                    name: AVAudioSession.routeChangeNotification,
                    object: nil,
                    userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue]
                ))
            }
        }.value

        #expect(received == .oldDeviceUnavailable)
    }

    /// A reset leaves the engine unusable, so the live engine builds a new one,
    /// even with no search running.
    @MainActor
    @Test func `A media services reset replaces the live audio engine`() async {
        let center = NotificationCenter()
        let engine = LiveAudioCaptureEngine(notificationCenter: center)
        let original = engine.configurationChangeObject

        center.post(name: AVAudioSession.mediaServicesWereResetNotification, object: AVAudioSession.sharedInstance())

        await poll(until: { engine.configurationChangeObject !== original })
    }

    // MARK: - Mock Audio Engine & Session Guard Tests

    @MainActor
    @Test func `Zero sample rate hardware format terminates stream with localized error without installing tap`() async {
        let harness = makeLiveDriverHarness(format: AudioCaptureFormat(sampleRate: 0, channelCount: 1))

        var events: [VoiceSearchEvent] = []
        for await event in harness.controller.start() {
            events.append(event)
        }

        #expect(events == [.failed(SpeechVoiceSearchController.audioUnavailableMessage)])
        #expect(harness.engine.startCaptureCount == 0)
        #expect(harness.session.activateCount == 1)
        #expect(harness.session.deactivateCount == 1)
    }

    @MainActor
    @Test func `Zero channel count hardware format terminates stream with localized error without installing tap`() async {
        let harness = makeLiveDriverHarness(format: AudioCaptureFormat(sampleRate: 16_000, channelCount: 0))

        var events: [VoiceSearchEvent] = []
        for await event in harness.controller.start() {
            events.append(event)
        }

        #expect(events == [.failed(SpeechVoiceSearchController.audioUnavailableMessage)])
        #expect(harness.engine.startCaptureCount == 0)
        #expect(harness.session.activateCount == 1)
        #expect(harness.session.deactivateCount == 1)
    }

    @MainActor
    @Test func `Audio interruption notification terminates active stream with localized error`() async throws {
        let harness = makeLiveDriverHarness(format: AudioCaptureFormat(sampleRate: 16_000, channelCount: 1))

        let stream = harness.controller.start()
        try await waitUntil { harness.engine.startCaptureCount == 1 }

        let center = harness.notificationCenter
        let sessionToken = harness.sessionToken
        await Task.detached {
            center.post(
                name: AVAudioSession.interruptionNotification,
                object: sessionToken,
                userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue]
            )
        }.value

        var events: [VoiceSearchEvent] = []
        for await event in stream {
            events.append(event)
        }

        #expect(events == [.failed(SpeechVoiceSearchController.audioInterruptedMessage)])
        #expect(harness.engine.stopCaptureCount == 1)
        #expect(harness.session.deactivateCount == 1)
        #expect(harness.recognizer.cancelCount == 1)
    }

    @MainActor
    @Test func `Route change with old device unavailable terminates active stream with localized error`() async throws {
        let harness = makeLiveDriverHarness(format: AudioCaptureFormat(sampleRate: 16_000, channelCount: 1))

        let stream = harness.controller.start()
        try await waitUntil { harness.engine.startCaptureCount == 1 }

        let center = harness.notificationCenter
        let sessionToken = harness.sessionToken
        await Task.detached {
            center.post(
                name: AVAudioSession.routeChangeNotification,
                object: sessionToken,
                userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue]
            )
        }.value

        var events: [VoiceSearchEvent] = []
        for await event in stream {
            events.append(event)
        }

        #expect(events == [.failed(SpeechVoiceSearchController.audioInterruptedMessage)])
        #expect(harness.engine.stopCaptureCount == 1)
        #expect(harness.session.deactivateCount == 1)
        #expect(harness.recognizer.cancelCount == 1)
    }

    @MainActor
    @Test func `Route change dropping format to zero sample rate terminates active stream with localized error`() async throws {
        let harness = makeLiveDriverHarness(format: AudioCaptureFormat(sampleRate: 16_000, channelCount: 1))

        let stream = harness.controller.start()
        try await waitUntil { harness.engine.startCaptureCount == 1 }

        harness.engine.format = AudioCaptureFormat(sampleRate: 0, channelCount: 0)
        let center = harness.notificationCenter
        let sessionToken = harness.sessionToken
        await Task.detached {
            center.post(
                name: AVAudioSession.routeChangeNotification,
                object: sessionToken,
                userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue]
            )
        }.value

        var events: [VoiceSearchEvent] = []
        for await event in stream {
            events.append(event)
        }

        #expect(events == [.failed(SpeechVoiceSearchController.audioUnavailableMessage)])
        #expect(harness.engine.stopCaptureCount == 1)
        #expect(harness.session.deactivateCount == 1)
    }

    @MainActor
    @Test func `Category change route notification with matching valid format keeps capture active`() async throws {
        let harness = makeLiveDriverHarness(format: AudioCaptureFormat(sampleRate: 16_000, channelCount: 1))

        let stream = harness.controller.start()
        try await waitUntil { harness.engine.startCaptureCount == 1 }

        let center = harness.notificationCenter
        let sessionToken = harness.sessionToken
        await Task.detached {
            center.post(
                name: AVAudioSession.routeChangeNotification,
                object: sessionToken,
                userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.categoryChange.rawValue]
            )
        }.value
        await drainMainActorTurns()

        #expect(harness.engine.stopCaptureCount == 0)

        harness.recognizer.onUpdate?(.final("route 40"))
        var events: [VoiceSearchEvent] = []
        for await event in stream {
            events.append(event)
        }

        #expect(events == [.final("route 40")])
        #expect(harness.engine.stopCaptureCount == 1)
        #expect(harness.session.deactivateCount == 1)
    }

    @MainActor
    @Test func `Engine configuration change stopping engine terminates active stream with localized error`() async throws {
        let harness = makeLiveDriverHarness(format: AudioCaptureFormat(sampleRate: 16_000, channelCount: 1))

        let stream = harness.controller.start()
        try await waitUntil { harness.engine.startCaptureCount == 1 }

        harness.engine.isRunning = false
        let center = harness.notificationCenter
        let engineToken = harness.engineToken
        await Task.detached {
            center.post(name: .AVAudioEngineConfigurationChange, object: engineToken)
        }.value

        var events: [VoiceSearchEvent] = []
        for await event in stream {
            events.append(event)
        }

        #expect(events == [.failed(SpeechVoiceSearchController.audioInterruptedMessage)])
        #expect(harness.engine.stopCaptureCount == 1)
        #expect(harness.session.deactivateCount == 1)
    }

    // MARK: - Helpers

    @MainActor
    private struct LiveDriverHarness {
        let controller: SpeechVoiceSearchController
        let engine: MockAudioCaptureEngine
        let session: MockAudioSessionController
        let recognizer: MockSpeechRecognizer
        let notificationCenter: NotificationCenter
        let sessionToken: NotificationToken
        let engineToken: NotificationToken
    }

    @MainActor
    private func makeLiveDriverHarness(format: AudioCaptureFormat) -> LiveDriverHarness {
        let sessionToken = NotificationToken()
        let engineToken = NotificationToken()
        let engine = MockAudioCaptureEngine(format: format, configurationChangeObject: engineToken)
        let session = MockAudioSessionController(notificationObject: sessionToken)
        let recognizer = MockSpeechRecognizer()
        let notificationCenter = NotificationCenter()
        let driver = LiveSpeechSessionDriver(
            recognizer: recognizer,
            captureEngine: engine,
            audioSession: session,
            notificationCenter: notificationCenter
        )
        let controller = SpeechVoiceSearchController(driver: driver)
        return LiveDriverHarness(
            controller: controller,
            engine: engine,
            session: session,
            recognizer: recognizer,
            notificationCenter: notificationCenter,
            sessionToken: sessionToken,
            engineToken: engineToken
        )
    }

    @MainActor
    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<100 {
            if condition() { return }
            await Task.yield()
        }
        try #require(condition())
    }

    @MainActor
    private func drainMainActorTurns(_ count: Int = 5) async {
        for _ in 0..<count {
            await Task.yield()
        }
    }
}

private final class NotificationToken: Sendable {}

@MainActor
private final class MockAudioCaptureEngine: AudioCaptureEngine {
    var format: AudioCaptureFormat
    var isRunning = false
    let configurationChangeObject: AnyObject?
    private(set) var startCaptureCount = 0
    private(set) var stopCaptureCount = 0

    init(format: AudioCaptureFormat, configurationChangeObject: AnyObject?) {
        self.format = format
        self.configurationChangeObject = configurationChangeObject
    }

    func inputOutputFormat() -> AudioCaptureFormat {
        format
    }

    func startCapture(appendingTo request: SFSpeechAudioBufferRecognitionRequest) throws {
        startCaptureCount += 1
        isRunning = true
    }

    func stopCapture() {
        stopCaptureCount += 1
        isRunning = false
    }
}

@MainActor
private final class MockAudioSessionController: AudioSessionControlling {
    var isRecordPermissionDenied = false
    let notificationObject: AnyObject?
    private(set) var activateCount = 0
    private(set) var deactivateCount = 0

    init(notificationObject: AnyObject?) {
        self.notificationObject = notificationObject
    }

    func requestRecordPermission() async -> Bool {
        true
    }

    func activateForRecording() throws {
        activateCount += 1
    }

    func deactivate() {
        deactivateCount += 1
    }
}

@MainActor
private final class MockSpeechRecognizer: SpeechRecognizing {
    var isRecognizerAvailable = true
    var isAuthorizedOrUndetermined = true
    var onUpdate: (@MainActor @Sendable (SpeechRecognitionUpdate) -> Void)?
    private(set) var cancelCount = 0

    func requestAuthorization() async -> Bool {
        true
    }

    func startTask(
        with request: SFSpeechAudioBufferRecognitionRequest,
        onUpdate: @escaping @MainActor @Sendable (SpeechRecognitionUpdate) -> Void
    ) -> (() -> Void)? {
        self.onUpdate = onUpdate
        return { [weak self] in
            self?.cancelCount += 1
        }
    }
}

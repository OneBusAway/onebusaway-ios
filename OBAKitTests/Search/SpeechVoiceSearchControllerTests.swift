//
//  SpeechVoiceSearchControllerTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKit

@MainActor
private final class MockSpeechSessionDriver: SpeechSessionDriving {
    var isAvailable = true
    var immediateSpeechAuthorized: Bool? = true
    var immediateMicAuthorized: Bool? = true
    var speechAuthorizationResults: [CheckedContinuation<Bool, Never>] = []
    var micAuthorizationCount = 0
    var captureCallbacks: [@MainActor (SpeechRecognitionUpdate) -> Void] = []
    var startCaptureCount = 0
    var stopCaptureCount = 0
    var startCaptureError: Error?

    func requestSpeechAuthorization() async -> Bool {
        if let immediateSpeechAuthorized {
            return immediateSpeechAuthorized
        }
        return await withCheckedContinuation { continuation in
            speechAuthorizationResults.append(continuation)
        }
    }

    func requestMicrophoneAuthorization() async -> Bool {
        micAuthorizationCount += 1
        return immediateMicAuthorized ?? true
    }

    func startCapture(onUpdate: @escaping @MainActor @Sendable (SpeechRecognitionUpdate) -> Void) throws {
        startCaptureCount += 1
        if let startCaptureError {
            throw startCaptureError
        }
        captureCallbacks.append(onUpdate)
    }

    func stopCapture() {
        stopCaptureCount += 1
    }
}

private struct StubVoiceSearchError: LocalizedError {
    let errorDescription: String? = "audio failed"
}

@MainActor
@Suite(.serialized)
struct SpeechVoiceSearchControllerTests {

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<100 {
            if condition() { return }
            await Task.yield()
        }
        try #require(condition())
    }

    private func drainMainActorTurns(_ count: Int = 5) async {
        for _ in 0..<count {
            await Task.yield()
        }
    }

    @Test func `Stale stream termination cannot tear down a restarted session`() async throws {
        let driver = MockSpeechSessionDriver()
        let controller = SpeechVoiceSearchController(driver: driver)

        let firstTask = Task { @MainActor in
            for await _ in controller.start() {
                break
            }
        }
        try await waitUntil { driver.captureCallbacks.count == 1 }
        driver.captureCallbacks[0](.partial("route 40"))
        _ = await firstTask.value

        // Start a second session right as the first stream terminates; a queued
        // `onTermination` task from session 1 must not stop session 2's capture.
        let secondStream = controller.start()
        try await waitUntil { driver.captureCallbacks.count == 2 }
        await drainMainActorTurns()

        #expect(driver.startCaptureCount == 2)
        #expect(driver.stopCaptureCount == 1)

        var collected: [VoiceSearchEvent] = []
        driver.captureCallbacks[1](.final("ballard"))
        for await event in secondStream {
            collected.append(event)
        }

        #expect(collected == [.final("ballard")])
        #expect(driver.stopCaptureCount == 2)
    }

    @Test func `Cancelling consumer cancels pending startup before capture starts`() async throws {
        let driver = MockSpeechSessionDriver()
        driver.immediateSpeechAuthorized = nil
        let controller = SpeechVoiceSearchController(driver: driver)

        let consumerTask = Task {
            for await _ in controller.start() {}
        }
        try await waitUntil { driver.speechAuthorizationResults.count == 1 }

        consumerTask.cancel()
        _ = await consumerTask.value
        await drainMainActorTurns()

        driver.speechAuthorizationResults[0].resume(returning: true)
        await drainMainActorTurns()

        #expect(driver.micAuthorizationCount == 0)
        #expect(driver.startCaptureCount == 0)
        #expect(driver.stopCaptureCount == 0)
    }

    @Test func `Late recognition callbacks from an older session do not corrupt a newer session`() async throws {
        let driver = MockSpeechSessionDriver()
        let controller = SpeechVoiceSearchController(driver: driver)

        let firstStream = controller.start()
        try await waitUntil { driver.captureCallbacks.count == 1 }
        _ = firstStream

        let secondStream = controller.start()
        try await waitUntil { driver.captureCallbacks.count == 2 }
        #expect(driver.stopCaptureCount == 1)

        // Simulate delayed callbacks arriving from session 1's cancelled recognition task.
        driver.captureCallbacks[0](.partial("old stop"))
        driver.captureCallbacks[0](.cancelled)
        driver.captureCallbacks[0](.final("old final"))
        driver.captureCallbacks[0](.failed("old error"))
        await drainMainActorTurns()

        #expect(driver.stopCaptureCount == 1)

        driver.captureCallbacks[1](.partial("route 40"))
        driver.captureCallbacks[1](.final("route 40"))

        var collected: [VoiceSearchEvent] = []
        for await event in secondStream {
            collected.append(event)
        }

        #expect(collected == [.partial("route 40"), .final("route 40")])
        #expect(driver.stopCaptureCount == 2)
    }

    @Test func `Capture failure tears down session and allows a clean restart`() async throws {
        let driver = MockSpeechSessionDriver()
        driver.startCaptureError = StubVoiceSearchError()
        let controller = SpeechVoiceSearchController(driver: driver)

        var firstCollected: [VoiceSearchEvent] = []
        for await event in controller.start() {
            firstCollected.append(event)
        }

        #expect(firstCollected == [.failed("audio failed")])
        #expect(driver.stopCaptureCount == 1)

        driver.startCaptureError = nil
        let secondStream = controller.start()
        try await waitUntil { driver.captureCallbacks.count == 1 }
        driver.captureCallbacks[0](.final("123"))

        var secondCollected: [VoiceSearchEvent] = []
        for await event in secondStream {
            secondCollected.append(event)
        }

        #expect(secondCollected == [.final("123")])
        #expect(driver.stopCaptureCount == 2)
    }
}

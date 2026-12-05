//
//  SpeechVoiceSearchController.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import AVFoundation
import Foundation
import Speech

nonisolated enum SpeechRecognitionUpdate: Sendable, Equatable {
    case partial(String)
    case final(String)
    case cancelled
    case failed(String)
}

@MainActor
protocol SpeechSessionDriving: AnyObject {
    var isAvailable: Bool { get }
    func requestSpeechAuthorization() async -> Bool
    func requestMicrophoneAuthorization() async -> Bool
    func startCapture(onUpdate: @escaping @MainActor @Sendable (SpeechRecognitionUpdate) -> Void) throws
    func stopCapture()
}

/// Live speech recognition backed by `SFSpeechRecognizer` + `AVAudioEngine`.
@MainActor
final class SpeechVoiceSearchController: VoiceSearchControlling {

    private let driver: SpeechSessionDriving
    private var continuation: AsyncStream<VoiceSearchEvent>.Continuation?
    /// Startup work from `start()`. Cancelled in `stop()` and when the stream terminates so a delayed
    /// permission response cannot activate the audio session after the caller ended listening —
    /// same idea as `pendingPresentation` cancellation in `SearchSheetViewModel.close()`.
    private var beginRecognitionTask: Task<Void, Never>?
    /// Monotonic token per `start()` / teardown so delayed `onTermination` tasks and cancelled
    /// `SFSpeechRecognitionTask` callbacks from an earlier session cannot tear down a newer one.
    private var sessionGeneration: UInt64 = 0
    private var engineActive = false

    convenience init(locale: Locale = .current) {
        self.init(driver: LiveSpeechSessionDriver(locale: locale))
    }

    init(driver: SpeechSessionDriving) {
        self.driver = driver
    }

    var isAvailable: Bool {
        driver.isAvailable
    }

    func start() -> AsyncStream<VoiceSearchEvent> {
        stop()

        sessionGeneration &+= 1
        let generation = sessionGeneration
        let terminate = makeStreamTerminationHandler()

        return AsyncStream { continuation in
            self.continuation = continuation
            continuation.onTermination = { _ in
                Task { @MainActor in
                    terminate()
                }
            }
            self.beginRecognitionTask = Task { @MainActor [weak self] in
                await self?.beginRecognition(generation: generation)
            }
        }
    }

    func stop() {
        sessionGeneration &+= 1
        endCurrentSession()
    }

    /// Captures this session so deferred stream cleanup can only end that session.
    func makeStreamTerminationHandler() -> @MainActor @Sendable () -> Void {
        let generation = sessionGeneration
        return { [weak self] in
            guard let self, generation == sessionGeneration else { return }
            sessionGeneration &+= 1
            endCurrentSession()
        }
    }

    // MARK: - Private

    private func beginRecognition(generation: UInt64) async {
        let speechAuthorized = await driver.requestSpeechAuthorization()
        guard !Task.isCancelled, generation == sessionGeneration else { return }
        guard speechAuthorized else {
            yieldPermissionDenied(generation: generation)
            return
        }

        let micAuthorized = await driver.requestMicrophoneAuthorization()
        guard !Task.isCancelled, generation == sessionGeneration else { return }
        guard micAuthorized else {
            yieldPermissionDenied(generation: generation)
            return
        }

        guard !Task.isCancelled, generation == sessionGeneration else { return }
        guard driver.isAvailable else {
            yield(.failed(Self.unavailableMessage), generation: generation)
            finish(generation: generation)
            return
        }

        engineActive = true
        do {
            try driver.startCapture { [weak self] update in
                self?.handleRecognition(update, generation: generation)
            }
        } catch {
            yield(.failed(error.localizedDescription), generation: generation)
            finish(generation: generation)
        }
    }

    private func yieldPermissionDenied(generation: UInt64) {
        yield(.failed(OBALoc(
            "voice_search.permission_denied",
            value: "Microphone or speech recognition access is required for voice search.",
            comment: "Shown when the user denies speech/mic permission for voice search."
        )), generation: generation)
        finish(generation: generation)
    }

    private func handleRecognition(_ update: SpeechRecognitionUpdate, generation: UInt64) {
        guard generation == sessionGeneration else { return }

        switch update {
        case .partial(let transcript):
            yield(.partial(transcript), generation: generation)
        case .final(let transcript):
            yield(.final(transcript), generation: generation)
            finish(generation: generation)
        case .cancelled:
            finish(generation: generation)
        case .failed(let message):
            yield(.failed(message), generation: generation)
            finish(generation: generation)
        }
    }

    private func yield(_ event: VoiceSearchEvent, generation: UInt64) {
        guard generation == sessionGeneration else { return }
        continuation?.yield(event)
    }

    private func finish(generation: UInt64) {
        guard generation == sessionGeneration else { return }
        sessionGeneration &+= 1
        endCurrentSession()
    }

    private func endCurrentSession() {
        beginRecognitionTask?.cancel()
        beginRecognitionTask = nil
        continuation?.onTermination = nil
        continuation?.finish()
        continuation = nil
        if engineActive {
            engineActive = false
            driver.stopCapture()
        }
    }

    static var unavailableMessage: String {
        OBALoc(
            "voice_search.unavailable",
            value: "Voice search is not available on this device.",
            comment: "Shown when SFSpeechRecognizer cannot run."
        )
    }

    /// `AVAudioNodeTapBlock` is non-Sendable, so a tap written inside a
    /// `@MainActor` method is main-actor isolated and crashes on the audio
    /// thread. Building it here keeps the closure off the main actor.
    /// `append` is the API the tap is meant to call from that thread.
    nonisolated static func captureTapBlock(
        appendingTo request: SFSpeechAudioBufferRecognitionRequest
    ) -> AVAudioNodeTapBlock {
        { buffer, _ in
            request.append(buffer)
        }
    }

    /// The Speech authorization handler is not guaranteed to run on the main
    /// queue. Form it in a nonisolated function so Swift 6 does not insert a
    /// main-executor check that traps when Speech calls back off-main.
    nonisolated static func speechAuthorizationHandler(
        _ resume: @escaping @Sendable (Bool) -> Void
    ) -> (SFSpeechRecognizerAuthorizationStatus) -> Void {
        { status in
            resume(status == .authorized)
        }
    }

    /// Builds the `SFSpeechRecognizer` result handler off the main actor so Speech
    /// callbacks invoked on a background queue do not trap on a `@MainActor` check.
    nonisolated static func recognitionTaskHandler(
        _ onUpdate: @escaping @MainActor @Sendable (SpeechRecognitionUpdate) -> Void
    ) -> (SFSpeechRecognitionResult?, Error?) -> Void {
        { result, error in
            let update: SpeechRecognitionUpdate?
            if let result {
                let transcript = result.bestTranscription.formattedString
                update = result.isFinal ? .final(transcript) : .partial(transcript)
            } else if let error {
                // Cancellation is expected when the user stops listening.
                let nsError = error as NSError
                if nsError.domain == "kAFAssistantErrorDomain", nsError.code == 216 {
                    update = .cancelled
                } else {
                    update = .failed(error.localizedDescription)
                }
            } else {
                update = nil
            }
            guard let update else { return }
            Task { @MainActor in
                onUpdate(update)
            }
        }
    }
}

@MainActor
private final class LiveSpeechSessionDriver: SpeechSessionDriving {
    private let speechRecognizer: SFSpeechRecognizer?
    private let audioEngine = AVAudioEngine()
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?

    init(locale: Locale) {
        self.speechRecognizer = SFSpeechRecognizer(locale: locale)
    }

    var isAvailable: Bool {
        guard let speechRecognizer, speechRecognizer.isAvailable else { return false }
        switch SFSpeechRecognizer.authorizationStatus() {
        case .denied, .restricted:
            return false
        case .authorized, .notDetermined:
            break
        @unknown default:
            return false
        }
        // Hide the mic when the mic itself is permanently denied — speech auth alone
        // is not enough (design: hide when unavailable or permanently denied).
        switch AVAudioApplication.shared.recordPermission {
        case .denied:
            return false
        case .granted, .undetermined:
            return true
        @unknown default:
            return false
        }
    }

    func requestSpeechAuthorization() async -> Bool {
        await Self.requestSpeechAuthorizationOffMain()
    }

    func requestMicrophoneAuthorization() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    func startCapture(onUpdate: @escaping @MainActor @Sendable (SpeechRecognitionUpdate) -> Void) throws {
        guard let speechRecognizer, speechRecognizer.isAvailable else {
            throw NSError(
                domain: "OBAVoiceSearch",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: SpeechVoiceSearchController.unavailableMessage]
            )
        }

        try configureAudioSession()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        // Cloud recognition by choice: better accuracy for stop/route names than
        // on-device alone. Audio leaves the device for Apple's speech servers.
        request.requiresOnDeviceRecognition = false
        recognitionRequest = request

        let inputNode = audioEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        // Form the tap in a nonisolated helper. A closure written here inherits
        // this type's @MainActor isolation and Swift 6 inserts an executor check
        // that traps when AVAudioEngine calls the tap on its I/O thread.
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(
            onBus: 0,
            bufferSize: 1024,
            format: format,
            block: SpeechVoiceSearchController.captureTapBlock(appendingTo: request)
        )

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            throw error
        }

        recognitionTask = speechRecognizer.recognitionTask(
            with: request,
            resultHandler: SpeechVoiceSearchController.recognitionTaskHandler(onUpdate)
        )
    }

    func stopCapture() {
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        if audioEngine.isRunning {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
        }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func configureAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: .duckOthers)
        try session.setActive(true, options: .notifyOthersOnDeactivation)
    }

    nonisolated private static func requestSpeechAuthorizationOffMain() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization(SpeechVoiceSearchController.speechAuthorizationHandler { granted in
                continuation.resume(returning: granted)
            })
        }
    }
}

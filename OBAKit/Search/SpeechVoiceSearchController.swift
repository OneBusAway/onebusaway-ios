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

    nonisolated static var unavailableMessage: String {
        OBALoc(
            "voice_search.unavailable",
            value: "Voice search is not available on this device.",
            comment: "Shown when SFSpeechRecognizer cannot run."
        )
    }

    nonisolated static var audioUnavailableMessage: String {
        OBALoc(
            "voice_search.audio_unavailable",
            value: "Audio input is unavailable right now. Please try again.",
            comment: "Shown when the audio input hardware has no valid sample rate or channels."
        )
    }

    nonisolated static var audioInterruptedMessage: String {
        OBALoc(
            "voice_search.audio_interrupted",
            value: "Voice search was interrupted. Please try again.",
            comment: "Shown when an audio interruption or route change stops voice search."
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

    /// Extracts the `AVAudioSession.InterruptionType` off the main actor so background
    /// audio notifications do not trap on a `@MainActor` check.
    nonisolated static func interruptionNotificationHandler(
        _ onInterruption: @escaping @MainActor @Sendable (AVAudioSession.InterruptionType?) -> Void
    ) -> @Sendable (Notification) -> Void {
        { notification in
            let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let type = rawType.flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            Task { @MainActor in
                onInterruption(type)
            }
        }
    }

    /// Extracts the `AVAudioSession.RouteChangeReason` off the main actor so background
    /// route-change notifications do not trap on a `@MainActor` check.
    nonisolated static func routeChangeNotificationHandler(
        _ onRouteChange: @escaping @MainActor @Sendable (AVAudioSession.RouteChangeReason?) -> Void
    ) -> @Sendable (Notification) -> Void {
        { notification in
            let rawReason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let reason = rawReason.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            Task { @MainActor in
                onRouteChange(reason)
            }
        }
    }

    /// Forwards `AVAudioEngineConfigurationChange` or media-services-reset signals onto `@MainActor`.
    nonisolated static func engineConfigurationChangeHandler(
        _ onChange: @escaping @MainActor @Sendable () -> Void
    ) -> @Sendable (Notification) -> Void {
        { _ in
            Task { @MainActor in
                onChange()
            }
        }
    }
}

nonisolated struct AudioCaptureFormat: Equatable, Sendable {
    let sampleRate: Double
    let channelCount: UInt32

    var isValid: Bool {
        sampleRate > 0 && channelCount > 0
    }

    init(sampleRate: Double, channelCount: UInt32) {
        self.sampleRate = sampleRate
        self.channelCount = channelCount
    }

    init(_ format: AVAudioFormat) {
        self.sampleRate = format.sampleRate
        self.channelCount = format.channelCount
    }
}

nonisolated enum SpeechVoiceSearchError: LocalizedError, Equatable {
    case recognizerUnavailable
    case audioInputUnavailable
    case audioInterrupted

    var errorDescription: String? {
        switch self {
        case .recognizerUnavailable:
            return SpeechVoiceSearchController.unavailableMessage
        case .audioInputUnavailable:
            return SpeechVoiceSearchController.audioUnavailableMessage
        case .audioInterrupted:
            return SpeechVoiceSearchController.audioInterruptedMessage
        }
    }
}

@MainActor
protocol AudioCaptureEngine: AnyObject {
    var isRunning: Bool { get }
    var configurationChangeObject: AnyObject? { get }
    func inputOutputFormat() -> AudioCaptureFormat
    func startCapture(appendingTo request: SFSpeechAudioBufferRecognitionRequest) throws
    func stopCapture()
}

@MainActor
protocol AudioSessionControlling: AnyObject {
    var isRecordPermissionDenied: Bool { get }
    var notificationObject: AnyObject? { get }
    func requestRecordPermission() async -> Bool
    func activateForRecording() throws
    func deactivate()
}

@MainActor
protocol SpeechRecognizing: AnyObject {
    var isRecognizerAvailable: Bool { get }
    var isAuthorizedOrUndetermined: Bool { get }
    func requestAuthorization() async -> Bool
    func startTask(
        with request: SFSpeechAudioBufferRecognitionRequest,
        onUpdate: @escaping @MainActor @Sendable (SpeechRecognitionUpdate) -> Void
    ) -> (() -> Void)?
}

@MainActor
final class LiveAudioCaptureEngine: AudioCaptureEngine {
    private var audioEngine = AVAudioEngine()
    private var tapInstalled = false
    private let notificationCenter: NotificationCenter
    private var mediaServicesResetObserver: NSObjectProtocol?

    /// Watches for a media-services reset for as long as the engine lives, not only
    /// while capturing: the reset leaves this `AVAudioEngine` unusable, and Apple's
    /// guidance is to build a new one, so the next search doesn't reuse it.
    init(notificationCenter: NotificationCenter = .default) {
        self.notificationCenter = notificationCenter
        mediaServicesResetObserver = notificationCenter.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: AVAudioSession.sharedInstance(),
            queue: nil,
            using: SpeechVoiceSearchController.engineConfigurationChangeHandler { [weak self] in
                self?.rebuildAudioEngine()
            }
        )
    }

    isolated deinit {
        if let mediaServicesResetObserver {
            notificationCenter.removeObserver(mediaServicesResetObserver)
        }
    }

    var isRunning: Bool {
        audioEngine.isRunning
    }

    var configurationChangeObject: AnyObject? {
        audioEngine
    }

    func inputOutputFormat() -> AudioCaptureFormat {
        AudioCaptureFormat(audioEngine.inputNode.outputFormat(forBus: 0))
    }

    func startCapture(appendingTo request: SFSpeechAudioBufferRecognitionRequest) throws {
        let inputNode = audioEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        // Guard against 0 Hz sample rate or 0 channels (e.g., simulators without audio
        // hardware or transient route states) before installTap, which otherwise throws
        // an uncatchable NSException.
        guard AudioCaptureFormat(format).isValid else {
            throw SpeechVoiceSearchError.audioInputUnavailable
        }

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
        tapInstalled = true

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            tapInstalled = false
            throw error
        }
    }

    func stopCapture() {
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        if tapInstalled {
            audioEngine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
    }

    private func rebuildAudioEngine() {
        stopCapture()
        audioEngine = AVAudioEngine()
    }
}

@MainActor
private final class LiveAudioSessionController: AudioSessionControlling {
    var isRecordPermissionDenied: Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .denied:
            return true
        case .granted, .undetermined:
            return false
        @unknown default:
            return true
        }
    }

    var notificationObject: AnyObject? {
        AVAudioSession.sharedInstance()
    }

    func requestRecordPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    func activateForRecording() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: .duckOthers)
        try session.setActive(true, options: .notifyOthersOnDeactivation)
    }

    func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

@MainActor
private final class LiveSpeechRecognizer: SpeechRecognizing {
    private let speechRecognizer: SFSpeechRecognizer?

    init(locale: Locale) {
        self.speechRecognizer = SFSpeechRecognizer(locale: locale)
    }

    var isRecognizerAvailable: Bool {
        guard let speechRecognizer else { return false }
        return speechRecognizer.isAvailable
    }

    var isAuthorizedOrUndetermined: Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .denied, .restricted:
            return false
        case .authorized, .notDetermined:
            return true
        @unknown default:
            return false
        }
    }

    func requestAuthorization() async -> Bool {
        await Self.requestSpeechAuthorizationOffMain()
    }

    func startTask(
        with request: SFSpeechAudioBufferRecognitionRequest,
        onUpdate: @escaping @MainActor @Sendable (SpeechRecognitionUpdate) -> Void
    ) -> (() -> Void)? {
        guard let speechRecognizer else { return nil }
        let task = speechRecognizer.recognitionTask(
            with: request,
            resultHandler: SpeechVoiceSearchController.recognitionTaskHandler(onUpdate)
        )
        return { task.cancel() }
    }

    nonisolated private static func requestSpeechAuthorizationOffMain() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization(SpeechVoiceSearchController.speechAuthorizationHandler { granted in
                continuation.resume(returning: granted)
            })
        }
    }
}

@MainActor
final class LiveSpeechSessionDriver: SpeechSessionDriving {
    private let recognizer: SpeechRecognizing
    private let captureEngine: AudioCaptureEngine
    private let audioSession: AudioSessionControlling
    private let notificationCenter: NotificationCenter
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var cancelRecognitionTask: (() -> Void)?
    private var notificationObservers: [NSObjectProtocol] = []
    private var activeCaptureFormat: AudioCaptureFormat?
    private var captureGeneration: UInt64 = 0
    private var isCapturing = false
    private var isSessionActive = false
    private var onUpdate: (@MainActor @Sendable (SpeechRecognitionUpdate) -> Void)?

    convenience init(locale: Locale) {
        self.init(
            recognizer: LiveSpeechRecognizer(locale: locale),
            captureEngine: LiveAudioCaptureEngine(),
            audioSession: LiveAudioSessionController(),
            notificationCenter: .default
        )
    }

    init(
        recognizer: SpeechRecognizing,
        captureEngine: AudioCaptureEngine,
        audioSession: AudioSessionControlling,
        notificationCenter: NotificationCenter = .default
    ) {
        self.recognizer = recognizer
        self.captureEngine = captureEngine
        self.audioSession = audioSession
        self.notificationCenter = notificationCenter
    }

    isolated deinit {
        removeAudioObservers()
    }

    var isAvailable: Bool {
        guard recognizer.isRecognizerAvailable, recognizer.isAuthorizedOrUndetermined else {
            return false
        }
        // Hide the mic when the mic itself is permanently denied — speech auth alone
        // is not enough (design: hide when unavailable or permanently denied).
        return !audioSession.isRecordPermissionDenied
    }

    func requestSpeechAuthorization() async -> Bool {
        await recognizer.requestAuthorization()
    }

    func requestMicrophoneAuthorization() async -> Bool {
        await audioSession.requestRecordPermission()
    }

    func startCapture(onUpdate: @escaping @MainActor @Sendable (SpeechRecognitionUpdate) -> Void) throws {
        stopCapture()

        guard recognizer.isRecognizerAvailable else {
            throw SpeechVoiceSearchError.recognizerUnavailable
        }

        try audioSession.activateForRecording()
        isSessionActive = true

        let format = captureEngine.inputOutputFormat()
        guard format.isValid else {
            stopCapture()
            throw SpeechVoiceSearchError.audioInputUnavailable
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        // Cloud recognition by choice: better accuracy for stop/route names than
        // on-device alone. Audio leaves the device for Apple's speech servers.
        request.requiresOnDeviceRecognition = false

        do {
            try captureEngine.startCapture(appendingTo: request)
        } catch {
            stopCapture()
            throw error
        }

        guard let cancelTask = recognizer.startTask(with: request, onUpdate: onUpdate) else {
            captureEngine.stopCapture()
            stopCapture()
            throw SpeechVoiceSearchError.recognizerUnavailable
        }

        captureGeneration &+= 1
        let generation = captureGeneration
        isCapturing = true
        recognitionRequest = request
        cancelRecognitionTask = cancelTask
        activeCaptureFormat = format
        self.onUpdate = onUpdate

        installAudioObservers(generation: generation)
    }

    func stopCapture() {
        captureGeneration &+= 1
        removeAudioObservers()
        onUpdate = nil
        activeCaptureFormat = nil
        cancelRecognitionTask?()
        cancelRecognitionTask = nil
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        if isCapturing {
            isCapturing = false
            captureEngine.stopCapture()
        }
        if isSessionActive {
            isSessionActive = false
            audioSession.deactivate()
        }
    }

    private func installAudioObservers(generation: UInt64) {
        let sessionObject = audioSession.notificationObject

        let interruptionObserver = notificationCenter.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: sessionObject,
            queue: nil,
            using: SpeechVoiceSearchController.interruptionNotificationHandler { [weak self] type in
                self?.handleInterruption(type, generation: generation)
            }
        )

        let routeChangeObserver = notificationCenter.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: sessionObject,
            queue: nil,
            using: SpeechVoiceSearchController.routeChangeNotificationHandler { [weak self] reason in
                self?.handleRouteChange(reason, generation: generation)
            }
        )

        let mediaResetObserver = notificationCenter.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: sessionObject,
            queue: nil,
            using: SpeechVoiceSearchController.engineConfigurationChangeHandler { [weak self] in
                self?.handleMediaServicesReset(generation: generation)
            }
        )

        var observers: [NSObjectProtocol] = [interruptionObserver, routeChangeObserver, mediaResetObserver]

        if let engineObject = captureEngine.configurationChangeObject {
            let configObserver = notificationCenter.addObserver(
                forName: .AVAudioEngineConfigurationChange,
                object: engineObject,
                queue: nil,
                using: SpeechVoiceSearchController.engineConfigurationChangeHandler { [weak self] in
                    self?.handleEngineConfigurationChange(generation: generation)
                }
            )
            observers.append(configObserver)
        }

        notificationObservers = observers
    }

    private func removeAudioObservers() {
        for observer in notificationObservers {
            notificationCenter.removeObserver(observer)
        }
        notificationObservers.removeAll()
    }

    private func handleInterruption(_ type: AVAudioSession.InterruptionType?, generation: UInt64) {
        guard generation == captureGeneration, isCapturing else { return }
        guard type == .began else { return }
        failActiveCapture(message: SpeechVoiceSearchController.audioInterruptedMessage)
    }

    private func handleRouteChange(_ reason: AVAudioSession.RouteChangeReason?, generation: UInt64) {
        guard generation == captureGeneration, isCapturing else { return }

        let currentFormat = captureEngine.inputOutputFormat()
        if !currentFormat.isValid {
            failActiveCapture(message: SpeechVoiceSearchController.audioUnavailableMessage)
            return
        }

        if !captureEngine.isRunning || (activeCaptureFormat != nil && currentFormat != activeCaptureFormat) {
            failActiveCapture(message: SpeechVoiceSearchController.audioInterruptedMessage)
            return
        }

        switch reason {
        case .oldDeviceUnavailable, .noSuitableRouteForCategory:
            failActiveCapture(message: SpeechVoiceSearchController.audioInterruptedMessage)
        case .categoryChange, .newDeviceAvailable, .override, .wakeFromSleep, .routeConfigurationChange, .unknown, nil:
            break
        @unknown default:
            break
        }
    }

    private func handleEngineConfigurationChange(generation: UInt64) {
        guard generation == captureGeneration, isCapturing else { return }
        let currentFormat = captureEngine.inputOutputFormat()
        if !currentFormat.isValid {
            failActiveCapture(message: SpeechVoiceSearchController.audioUnavailableMessage)
            return
        }
        if !captureEngine.isRunning || (activeCaptureFormat != nil && currentFormat != activeCaptureFormat) {
            failActiveCapture(message: SpeechVoiceSearchController.audioInterruptedMessage)
        }
    }

    private func handleMediaServicesReset(generation: UInt64) {
        guard generation == captureGeneration, isCapturing else { return }
        failActiveCapture(message: SpeechVoiceSearchController.audioInterruptedMessage)
    }

    private func failActiveCapture(message: String) {
        let callback = onUpdate
        stopCapture()
        callback?(.failed(message))
    }
}

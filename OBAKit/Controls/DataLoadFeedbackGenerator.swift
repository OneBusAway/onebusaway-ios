//
//  DataLoadFeedbackGenerator.swift
//  OBAKit
//
//  Created by Alan Chu on 8/12/21.
//

import Combine
import UIKit

/// Abstracts `UISelectionFeedbackGenerator` so `DataLoadFeedbackGenerator` can verify
/// preparation and retention in unit tests.
protocol SelectionFeedbackGenerating: AnyObject {
    func prepare()
    func selectionChanged()
}

/// Abstracts `UINotificationFeedbackGenerator` so `DataLoadFeedbackGenerator` can verify
/// preparation and retention in unit tests.
protocol NotificationFeedbackGenerating: AnyObject {
    func prepare()
    func notificationOccurred(_ notificationType: UINotificationFeedbackGenerator.FeedbackType)
}

extension UISelectionFeedbackGenerator: SelectionFeedbackGenerating {}
extension UINotificationFeedbackGenerator: NotificationFeedbackGenerating {}

/// Provides appropriate haptic feedback depending on a data load result.
/// This class DRYs lifecycle management of the system's Feedback Generators and
/// standardizes haptic feedback across the app.
///
/// Conforms to `ObservableObject` with no `@Published` properties so SwiftUI sheet
/// views can retain a single instance via `@StateObject` across body re-evaluations.
final class DataLoadFeedbackGenerator: ObservableObject {
    enum FeedbackType {
        case success
        case failed
    }
    static let EnabledUserDefaultsKey = "DataLoadFeedbackGenerator.enabled"

    private let userDefaults: UserDefaults
    private var isUserEnabled: Bool {
        userDefaults.bool(forKey: DataLoadFeedbackGenerator.EnabledUserDefaultsKey)
    }

    private let makeSelectionFeedback: () -> any SelectionFeedbackGenerating
    private let makeNotificationFeedback: () -> any NotificationFeedbackGenerating
    private var defaultsObserver: (any NSObjectProtocol)?

    // Retained across pre-warming (`prepare(_:)`) and playback (`dataLoad(_:)`) so a
    // pre-warmed generator is reused at actuation time and queued feedback is not torn
    // down immediately; cleared when haptics are disabled.
    private(set) var selectionFeedback: (any SelectionFeedbackGenerating)?
    private(set) var notificationFeedback: (any NotificationFeedbackGenerating)?

    init(
        userDefaults: UserDefaults,
        makeSelectionFeedback: @escaping () -> any SelectionFeedbackGenerating = { UISelectionFeedbackGenerator() },
        makeNotificationFeedback: @escaping () -> any NotificationFeedbackGenerating = { UINotificationFeedbackGenerator() }
    ) {
        self.userDefaults = userDefaults
        self.makeSelectionFeedback = makeSelectionFeedback
        self.makeNotificationFeedback = makeNotificationFeedback
        userDefaults.register(defaults: [DataLoadFeedbackGenerator.EnabledUserDefaultsKey: true])

        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: userDefaults,
            queue: nil
        ) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleUserDefaultsDidChange()
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.handleUserDefaultsDidChange()
                }
            }
        }
    }

    convenience init(application: Application) {
        self.init(userDefaults: application.userDefaults)
    }

    isolated deinit {
        if let defaultsObserver {
            NotificationCenter.default.removeObserver(defaultsObserver)
        }
    }

    /// Pre-warms the feedback generator for `feedback` when haptics are enabled.
    func prepare(_ feedback: FeedbackType) {
        guard isUserEnabled else {
            releaseGenerators()
            return
        }

        switch feedback {
        case .success:
            ensureSelectionFeedback().prepare()
        case .failed:
            ensureNotificationFeedback().prepare()
        }
    }

    func dataLoad(_ feedback: FeedbackType) {
        switch feedback {
        case .success: dataLoadSuccess()
        case .failed:  dataLoadFailed()
        }
    }

    fileprivate func dataLoadSuccess() {
        guard isUserEnabled else {
            releaseGenerators()
            return
        }

        ensureSelectionFeedback().selectionChanged()
    }

    fileprivate func dataLoadFailed() {
        guard isUserEnabled else {
            releaseGenerators()
            return
        }

        ensureNotificationFeedback().notificationOccurred(.error)
    }

    private func handleUserDefaultsDidChange() {
        if !isUserEnabled {
            releaseGenerators()
        }
    }

    private func ensureSelectionFeedback() -> any SelectionFeedbackGenerating {
        if let selectionFeedback {
            return selectionFeedback
        }
        let generator = makeSelectionFeedback()
        selectionFeedback = generator
        return generator
    }

    private func ensureNotificationFeedback() -> any NotificationFeedbackGenerating {
        if let notificationFeedback {
            return notificationFeedback
        }
        let generator = makeNotificationFeedback()
        notificationFeedback = generator
        return generator
    }

    private func releaseGenerators() {
        selectionFeedback = nil
        notificationFeedback = nil
    }
}

//
//  LoadingOverlayPresenter.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Observation
import OBAKitCore
import SwiftUI
import UIKit

/// Presents lightweight, accessible loading, success, and error overlays over
/// the active window or an injected container view.
@MainActor
@Observable
public final class LoadingOverlayPresenter {

    /// Visual style of a presented overlay.
    public enum OverlayKind: Equatable, Sendable {
        case loading, success, error
    }

    /// Visual state rendered by `LoadingOverlayView`.
    public struct OverlayState: Equatable, Sendable {
        public let kind: OverlayKind
        public let message: String?
        public let allowsInteraction: Bool

        public init(kind: OverlayKind, message: String? = nil, allowsInteraction: Bool = true) {
            self.kind = kind
            self.message = message
            self.allowsInteraction = allowsInteraction
        }
    }

    /// Opaque cancellation token identifying a single overlay presentation.
    ///
    /// Pass the token returned by `show(...)` to `dismiss(token:)` so an older
    /// task's `defer` block cannot dismiss a newer overlay that superseded it.
    public struct Token: Hashable, Sendable {
        public let id: UUID
        public init(id: UUID = UUID()) { self.id = id }
    }

    /// Shared app-wide presenter used by static convenience helpers.
    public static let shared = LoadingOverlayPresenter()

    /// The currently presented overlay state, or `nil` when hidden.
    public private(set) var state: OverlayState?

    /// Token for the active presentation, or `nil` when hidden.
    public private(set) var activeToken: Token?

    /// `true` while an overlay is presented.
    public var isPresented: Bool { state != nil }

    /// Duration of appearance/dismissal transitions, or `0` when Reduce Motion is active.
    var transitionDuration: TimeInterval { reduceMotionProvider() ? 0 : 0.15 }

    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let containerProvider: @MainActor () -> UIView?
    @ObservationIgnored private let reduceMotionProvider: @MainActor () -> Bool
    @ObservationIgnored private let announcer: @MainActor (String) -> Void
    @ObservationIgnored private var autoDismissTask: Task<Void, Never>?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var containerView: OverlayPassThroughView?
    @ObservationIgnored private var hostingController: UIHostingController<LoadingOverlayView>?

    /// Creates a presenter with injectable clock, container, reduce-motion, and announcement hooks.
    init(
        clock: any Clock<Duration> = ContinuousClock(),
        containerProvider: @escaping @MainActor () -> UIView? = { UIApplication.shared.keyWindowFromScene },
        reduceMotionProvider: @escaping @MainActor () -> Bool = { UIAccessibility.isReduceMotionEnabled },
        announcer: @escaping @MainActor (String) -> Void = { AccessibilityAnnouncement.post($0) }
    ) {
        self.clock = clock
        self.containerProvider = containerProvider
        self.reduceMotionProvider = reduceMotionProvider
        self.announcer = announcer
    }

    isolated deinit { autoDismissTask?.cancel() }

    // MARK: - Static Convenience API

    /// Shows an indeterminate loading overlay on `shared`.
    @discardableResult
    public static func show(_ message: String? = nil, interaction: Bool = true) -> Token {
        shared.show(message, interaction: interaction)
    }

    /// Shows a success overlay on `shared` and dismisses it after `dismissAfter` seconds.
    @discardableResult
    public static func showSuccessAndDismiss(message: String? = nil, dismissAfter: TimeInterval = 3.0) -> Token {
        shared.showSuccessAndDismiss(message: message, dismissAfter: dismissAfter)
    }

    /// Shows an error overlay on `shared` and dismisses it after `dismissAfter` seconds.
    @discardableResult
    public static func showError(_ message: String? = nil, interaction: Bool = false, dismissAfter: TimeInterval = 3.0) -> Token {
        shared.showError(message, interaction: interaction, dismissAfter: dismissAfter)
    }

    /// Dismisses the active overlay on `shared` (or only if `token` is still active).
    public static func dismiss(token: Token? = nil) { shared.dismiss(token: token) }

    /// Presents a loading overlay on `shared` for the duration of `operation`.
    public static func withOverlay<T>(_ message: String? = nil, interaction: Bool = true, operation: () async throws -> T) async rethrows -> T {
        try await shared.withOverlay(message, interaction: interaction, operation: operation)
    }

    // MARK: - Instance API

    /// Presents an indeterminate loading overlay and returns its cancellation token.
    @discardableResult
    public func show(_ message: String? = nil, interaction: Bool = true) -> Token {
        present(OverlayState(kind: .loading, message: message, allowsInteraction: interaction), dismissAfter: nil)
    }

    /// Presents a success indicator and schedules automatic dismissal after `dismissAfter` seconds.
    @discardableResult
    public func showSuccessAndDismiss(message: String? = nil, dismissAfter: TimeInterval = 3.0) -> Token {
        present(OverlayState(kind: .success, message: message, allowsInteraction: false), dismissAfter: .seconds(max(0, dismissAfter)))
    }

    /// Presents an error indicator and schedules automatic dismissal after `dismissAfter` seconds.
    @discardableResult
    public func showError(_ message: String? = nil, interaction: Bool = false, dismissAfter: TimeInterval = 3.0) -> Token {
        present(OverlayState(kind: .error, message: message, allowsInteraction: interaction), dismissAfter: .seconds(max(0, dismissAfter)))
    }

    /// Dismisses the overlay. When `token` is non-nil, dismissal occurs only if `token` matches `activeToken`.
    public func dismiss(token: Token? = nil) {
        if let token, token != activeToken { return }

        autoDismissTask?.cancel()
        autoDismissTask = nil
        activeToken = nil
        state = nil
        generation &+= 1
        let expectedGeneration = generation

        guard let containerView else { return }

        let duration = transitionDuration
        guard duration > 0 else {
            teardownContainer()
            return
        }

        UIView.animate(withDuration: duration, delay: 0, options: [.allowUserInteraction, .curveEaseIn]) {
            containerView.alpha = 0
        } completion: { _ in
            guard self.generation == expectedGeneration, self.state == nil else { return }
            self.teardownContainer()
        }
    }

    /// Runs `operation` with a loading overlay shown, dismissing via its token when `operation` finishes or its `Task` is cancelled.
    public func withOverlay<T>(_ message: String? = nil, interaction: Bool = true, operation: () async throws -> T) async rethrows -> T {
        let token = show(message, interaction: interaction)
        defer { dismiss(token: token) }
        return try await operation()
    }

    /// Maps an overlay kind and optional message to the string announced by VoiceOver.
    static func announcement(for kind: OverlayKind, message: String?) -> String {
        if let message, !message.isEmpty { return message }
        switch kind {
        case .loading: return Strings.loading
        case .success: return Strings.done
        case .error: return Strings.error
        }
    }

    // MARK: - Private Presentation

    private func present(_ newState: OverlayState, dismissAfter: Duration?) -> Token {
        autoDismissTask?.cancel()
        autoDismissTask = nil
        generation &+= 1

        let token = Token()
        activeToken = token
        state = newState

        announcer(Self.announcement(for: newState.kind, message: newState.message))
        attachOrUpdateOverlay(with: newState)

        if let dismissAfter {
            autoDismissTask = Task { @MainActor [weak self] in
                guard let self else { return }
                do { try await self.clock.sleep(for: dismissAfter) } catch { return }
                guard !Task.isCancelled else { return }
                self.dismiss(token: token)
            }
        }
        return token
    }

    private func attachOrUpdateOverlay(with newState: OverlayState) {
        guard let hostView = containerProvider() else { return }
        let overlayView = LoadingOverlayView(state: newState, reduceMotionOverride: reduceMotionProvider())

        if let containerView, let hostingController {
            containerView.layer.removeAllAnimations()
            containerView.allowsInteraction = newState.allowsInteraction
            containerView.alpha = 1
            hostingController.rootView = overlayView
            if containerView.superview !== hostView {
                hostView.addSubview(containerView)
                pin(containerView, to: hostView)
            } else {
                hostView.bringSubviewToFront(containerView)
            }
            return
        }

        let container = OverlayPassThroughView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.backgroundColor = .clear
        container.allowsInteraction = newState.allowsInteraction

        let hosting = UIHostingController(rootView: overlayView)
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        hosting.view.backgroundColor = .clear
        container.addSubview(hosting.view)
        pin(hosting.view, to: container, bottomAnchor: container.keyboardLayoutGuide.topAnchor)

        hostView.addSubview(container)
        pin(container, to: hostView)
        containerView = container
        hostingController = hosting

        let duration = transitionDuration
        if duration > 0 {
            container.alpha = 0
            UIView.animate(withDuration: duration, delay: 0, options: [.allowUserInteraction, .curveEaseOut]) {
                container.alpha = 1
            }
        }
    }

    private func pin(_ child: UIView, to parent: UIView, bottomAnchor: NSLayoutYAxisAnchor? = nil) {
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
            child.topAnchor.constraint(equalTo: parent.topAnchor),
            child.bottomAnchor.constraint(equalTo: bottomAnchor ?? parent.bottomAnchor),
        ])
    }

    private func teardownContainer() {
        hostingController?.view.removeFromSuperview()
        containerView?.removeFromSuperview()
        hostingController = nil
        containerView = nil
    }
}

// MARK: - SwiftUI Overlay View

/// Frosted status card rendered inside `LoadingOverlayPresenter`.
struct LoadingOverlayView: View {
    let state: LoadingOverlayPresenter.OverlayState
    var reduceMotionOverride: Bool?

    @Environment(\.accessibilityReduceMotion) private var envReduceMotion
    @ScaledMetric(relativeTo: .title) private var iconPointSize: CGFloat = 32

    private var effectiveReduceMotion: Bool { reduceMotionOverride ?? envReduceMotion }

    private var trimmedMessage: String? {
        guard let trimmed = state.message?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }

    var body: some View {
        ZStack {
            if !state.allowsInteraction {
                Color.black.opacity(0.2).ignoresSafeArea()
            }

            VStack(spacing: 12) {
                iconView
                if let message = trimmedMessage {
                    Text(message)
                        .font(.headline)
                        .foregroundStyle(Color(uiColor: .label))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(20)
            .frame(minWidth: 112, maxWidth: 280, minHeight: 112)
            .background {
                let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
                shape.fill(.regularMaterial)
                shape.fill(Color(uiColor: .tertiarySystemFill))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color(uiColor: .separator).opacity(0.6), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
            .padding(.horizontal, 24)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(LoadingOverlayPresenter.announcement(for: state.kind, message: trimmedMessage))
        }
        .animation(effectiveReduceMotion ? nil : .easeInOut(duration: 0.15), value: state)
    }

    @ViewBuilder
    private var iconView: some View {
        let symbolSize = min(iconPointSize, 56)
        switch state.kind {
        case .loading:
            ProgressView()
                .controlSize(.large)
                .tint(Color(uiColor: .label))
        case .success:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: symbolSize, weight: .semibold))
                .foregroundStyle(Color(uiColor: .systemGreen))
        case .error:
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: symbolSize, weight: .semibold))
                .foregroundStyle(Color(uiColor: .systemRed))
        }
    }
}

private final class OverlayPassThroughView: UIView {
    var allowsInteraction = true

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        allowsInteraction ? nil : super.hitTest(point, with: event)
    }
}

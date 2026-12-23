//
//  PromptCardPresenter.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import UIKit
import OBAKitCore

/// Puts one `PromptCard` at a time on screen, above everything, in a window of its own.
///
/// The window is at alert level on the scene `promptTargetScene` picks: presenting from
/// `topViewController` lands inside the map panel's home sheet, which holds whatever it
/// presents to its current detent.
@MainActor
final class PromptCardPresenter {

    static let shared = PromptCardPresenter()

    /// The card on screen. Nil as soon as it starts to close, though its window stays until
    /// the card has gone.
    private(set) var card: PromptCard?

    /// The window holding the card, from `show` until the card has finished leaving.
    private(set) var window: UIWindow?

    private var stage: PromptCardStage?

    /// Watches the window's scene for a disconnect, which would otherwise leave the window,
    /// and every later card, stuck.
    private var sceneDisconnectObserver: NSObjectProtocol?

    /// Shows `card` on the scene a rider is using; see `promptTargetScene`.
    /// - Returns: Whether `card` went up.
    @discardableResult
    func show(_ card: PromptCard, in application: UIApplication) -> Bool {
        guard let scene = application.promptTargetScene else {
            Logger.error("Prompt dropped: no foreground-active window scene available to host it.")
            return false
        }
        return show(card, in: scene)
    }

    /// Shows `card` in a new window on `scene`. Does nothing while another card is up: the
    /// first one stays, so a prompt shown again doesn't stack a second copy.
    /// - Returns: Whether `card` went up.
    @discardableResult
    func show(_ card: PromptCard, in scene: UIWindowScene) -> Bool {
        guard self.card == nil else {
            Logger.info("Prompt '\(card.title)' dropped: another prompt is on screen.")
            return false
        }
        // A card still on its way out goes now, so the new one has the window level to itself.
        teardown()

        let stage = PromptCardStage()
        let host = UIHostingController(rootView: PromptCardOverlay(
            card: card,
            stage: stage,
            onAction: { [weak self] action in self?.press(action) },
            onClose: { [weak self] in self?.dismiss() }
        ))
        host.view.backgroundColor = .clear

        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert
        window.backgroundColor = .clear
        window.rootViewController = host
        // Not key: windows are hit-tested by level, so the card's buttons get their touches
        // without taking key status from the app.
        window.isHidden = false

        self.card = card
        self.window = window
        self.stage = stage
        observeDisconnect(of: scene)

        UIAccessibility.post(notification: .screenChanged, argument: host.view)
        return true
    }

    /// What a button on the card does: its own action, then close. A second tap while the
    /// card is leaving does nothing.
    func press(_ action: PromptCard.Action) {
        guard card != nil else { return }
        action.perform()
        dismiss()
    }

    /// Closes the card: it leaves the screen, then its window goes. Unanimated, both go at once.
    func dismiss(animated: Bool = true) {
        guard window != nil else { return }
        card = nil

        guard animated, let stage else {
            teardown()
            return
        }
        let window = window
        withAnimation(PromptCardOverlay.exit) {
            stage.isPresented = false
        } completion: { [weak self] in
            // A newer card may have taken over in the meantime; leave its window alone.
            guard let self, self.window === window else { return }
            self.teardown()
        }
    }

    /// Tears the window down if `scene` disconnects with a card still up. Takes any object, not
    /// a `UIWindowScene`, so tests can post the notification without one.
    internal func observeDisconnect(of scene: AnyObject) {
        if let sceneDisconnectObserver {
            NotificationCenter.default.removeObserver(sceneDisconnectObserver)
        }
        // No queue: UIKit posts scene notifications on the main thread.
        sceneDisconnectObserver = NotificationCenter.default.addObserver(
            forName: UIScene.didDisconnectNotification,
            object: scene,
            queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.teardown()
            }
        }
    }

    private func teardown() {
        card = nil
        stage = nil

        if let sceneDisconnectObserver {
            NotificationCenter.default.removeObserver(sceneDisconnectObserver)
            self.sceneDisconnectObserver = nil
        }

        guard let window else { return }
        let scene = window.windowScene
        window.rootViewController = nil
        window.isHidden = true
        window.windowScene = nil
        self.window = nil

        // iOS doesn't always give key status back when an alert level window hides, so the
        // app's own window takes it back here.
        scene?.windows
            .first(where: { !$0.isHidden && $0.windowLevel == .normal })?
            .makeKey()
    }
}

extension UIApplication {
    /// The `UIWindowScene` a prompt card should go to.
    ///
    /// Prefers the scene whose key window is actually key, which is where the rider is
    /// working on a multi-window iPad. Leaves out external displays
    /// (`.windowExternalDisplayNonInteractive`), so a card never lands on a secondary screen
    /// no one is touching. Falls back to the first foreground-active app scene when no key
    /// window can be found.
    var promptTargetScene: UIWindowScene? {
        let activeAppScenes = connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive && $0.session.role == .windowApplication }

        if let interactiveScene = activeAppScenes.first(where: { scene in
            scene.windows.contains(where: \.isKeyWindow)
        }) {
            return interactiveScene
        }
        return activeAppScenes.first
    }
}

/// Whether the card is on screen, so it can animate in and out of its window.
@Observable
final class PromptCardStage {
    var isPresented = false
}

/// The window's content: a dimmed backdrop and the card, rising from the bottom (fading, with
/// Reduce Motion on). A tap on the backdrop or a swipe down on the card closes it.
struct PromptCardOverlay: View {
    let card: PromptCard
    let stage: PromptCardStage
    let onAction: (PromptCard.Action) -> Void
    let onClose: () -> Void

    static let entrance = Animation.spring(duration: 0.4, bounce: 0.15)
    static let exit = Animation.easeIn(duration: 0.25)

    /// How far down a swipe has to go, or be flung, to close the card.
    private static let swipeDistance: CGFloat = 100
    /// The margin around the card.
    private static let edgeSpacing: CGFloat = 12
    /// The card's width on a regular width screen, where it sits in the middle.
    private static let regularWidth: CGFloat = 444

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var dragOffset: CGFloat = 0

    var body: some View {
        let isRegular = horizontalSizeClass == .regular
        ZStack(alignment: isRegular ? .center : .bottom) {
            if stage.isPresented {
                Color.black.opacity(0.5)
                    .ignoresSafeArea()
                    .onTapGesture(perform: onClose)
                    // The close button and the escape gesture do this for VoiceOver.
                    .accessibilityHidden(true)
                    .transition(.opacity)

                PromptCardView(card: card, onAction: onAction, onClose: onClose)
                    .frame(maxWidth: isRegular ? Self.regularWidth : .infinity)
                    .padding(Self.edgeSpacing)
                    .offset(y: dragOffset)
                    .gesture(swipeDown)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            withAnimation(Self.entrance) {
                stage.isPresented = true
            }
        }
    }

    private var swipeDown: some Gesture {
        DragGesture()
            .onChanged { value in
                dragOffset = max(value.translation.height, 0)
            }
            .onEnded { value in
                if max(value.translation.height, value.predictedEndTranslation.height) > Self.swipeDistance {
                    onClose()
                } else {
                    withAnimation(Self.entrance) {
                        dragOffset = 0
                    }
                }
            }
    }
}

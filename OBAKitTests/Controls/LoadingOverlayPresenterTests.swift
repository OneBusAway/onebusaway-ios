//
//  LoadingOverlayPresenterTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OBAKitCore
import SwiftUI
import Testing
import UIKit
@testable import OBAKit

@MainActor
@Suite(.serialized)
struct LoadingOverlayPresenterTests {

    private final class AnnouncementRecorder {
        var messages: [String] = []
    }

    private struct Harness {
        let presenter: LoadingOverlayPresenter
        let recorder: AnnouncementRecorder
        let clock: TestClock
    }

    private func makeSut(
        clock: TestClock = TestClock(),
        container: UIView? = nil,
        reduceMotion: Bool = true
    ) -> Harness {
        let recorder = AnnouncementRecorder()
        let presenter = LoadingOverlayPresenter(
            clock: clock,
            containerProvider: { container },
            reduceMotionProvider: { reduceMotion },
            announcer: { recorder.messages.append($0) }
        )
        return Harness(presenter: presenter, recorder: recorder, clock: clock)
    }

    // MARK: - State & Cancellation Tokens

    @Test func `Show and dismiss with active token`() {
        let sut = makeSut()

        let token = sut.presenter.show("Loading route")
        #expect(sut.presenter.isPresented)
        #expect(sut.presenter.activeToken == token)
        #expect(sut.presenter.state == .init(kind: .loading, message: "Loading route", allowsInteraction: true))

        sut.presenter.dismiss(token: token)
        #expect(!sut.presenter.isPresented)
        #expect(sut.presenter.activeToken == nil)
        #expect(sut.presenter.state == nil)
    }

    @Test func `Stale cancellation token does not dismiss superseding presentation`() {
        let sut = makeSut()

        let firstToken = sut.presenter.show("First")
        let secondToken = sut.presenter.show("Second", interaction: false)
        #expect(firstToken != secondToken)

        sut.presenter.dismiss(token: firstToken)
        #expect(sut.presenter.isPresented)
        #expect(sut.presenter.activeToken == secondToken)
        #expect(sut.presenter.state == .init(kind: .loading, message: "Second", allowsInteraction: false))

        sut.presenter.dismiss(token: secondToken)
        #expect(!sut.presenter.isPresented)
    }

    @Test func `Auto-dismiss fires after duration on TestClock`() async {
        let sut = makeSut()

        sut.presenter.showSuccessAndDismiss(message: "Saved", dismissAfter: 2.0)
        #expect(sut.presenter.isPresented)
        #expect(sut.presenter.state == .init(kind: .success, message: "Saved", allowsInteraction: false))

        await sut.clock.waitForSleepers(count: 1)
        sut.clock.advance(by: .seconds(1))
        await Task.yield()
        #expect(sut.presenter.isPresented)

        sut.clock.advance(by: .seconds(1))
        await poll(until: { !sut.presenter.isPresented })
        #expect(!sut.presenter.isPresented)
    }

    @Test func `Superseding show cancels prior auto-dismiss timer`() async {
        let sut = makeSut()

        sut.presenter.showSuccessAndDismiss(message: "Saved", dismissAfter: 1.0)
        await sut.clock.waitForSleepers(count: 1)

        let nextToken = sut.presenter.show("Still working")
        sut.clock.advance(by: .seconds(5))
        await Task.yield()

        #expect(sut.presenter.isPresented)
        #expect(sut.presenter.activeToken == nextToken)
        #expect(sut.presenter.state?.message == "Still working")
    }

    @Test func `Task cancellation dismisses withOverlay cleanly`() async {
        let sut = makeSut()

        let task = Task {
            try await sut.presenter.withOverlay("Fetching") {
                try await sut.clock.sleep(for: .seconds(10))
            }
        }

        await sut.clock.waitForSleepers(count: 1)
        #expect(sut.presenter.isPresented)
        #expect(sut.presenter.state?.message == "Fetching")

        task.cancel()
        _ = await task.result
        #expect(!sut.presenter.isPresented)
        #expect(sut.presenter.activeToken == nil)
    }

    // MARK: - VoiceOver Accessibility Announcements

    @Test func `VoiceOver announces loading, success, and error states with fallbacks`() {
        let sut = makeSut()

        sut.presenter.show(nil)
        sut.presenter.show("Loading stops")
        sut.presenter.showSuccessAndDismiss(message: nil)
        sut.presenter.showSuccessAndDismiss(message: "")
        sut.presenter.showSuccessAndDismiss(message: "Bookmark added")
        sut.presenter.showError(nil)
        sut.presenter.showError("Unable to save")

        #expect(sut.recorder.messages == [
            Strings.loading,
            "Loading stops",
            Strings.done,
            Strings.done,
            "Bookmark added",
            Strings.error,
            "Unable to save",
        ])
    }

    // MARK: - Reduce Motion & Window Attachment

    @Test func `Reduce Motion disables transition duration and tears down synchronously`() throws {
        let window = UIWindow(windowScene: try testWindowScene())
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.isHidden = false
        defer { window.isHidden = true }

        let reduced = makeSut(container: window, reduceMotion: true)
        let animated = makeSut(container: window, reduceMotion: false)

        #expect(reduced.presenter.transitionDuration == 0)
        #expect(animated.presenter.transitionDuration == 0.15)

        let token = reduced.presenter.show("Loading")
        #expect(window.subviews.count == 1)

        reduced.presenter.dismiss(token: token)
        #expect(window.subviews.isEmpty)
        #expect(!reduced.presenter.isPresented)
    }

    @Test func `Interaction flag controls hitTest pass-through on overlay container`() throws {
        let window = UIWindow(windowScene: try testWindowScene())
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.isHidden = false
        defer { window.isHidden = true }

        let sut = makeSut(container: window, reduceMotion: true)

        sut.presenter.show("Interactive", interaction: true)
        window.layoutIfNeeded()
        let interactiveOverlay = try #require(window.subviews.first)
        #expect(interactiveOverlay.hitTest(CGPoint(x: 20, y: 20), with: nil) == nil)

        sut.presenter.show("Blocking", interaction: false)
        window.layoutIfNeeded()
        let blockingOverlay = try #require(window.subviews.first)
        #expect(blockingOverlay.hitTest(CGPoint(x: 20, y: 20), with: nil) != nil)

        sut.presenter.dismiss()
        #expect(window.subviews.isEmpty)
    }

    @Test func `Re-presenting during animated dismiss keeps new overlay attached`() async throws {
        let window = UIWindow(windowScene: try testWindowScene())
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.isHidden = false
        defer { window.isHidden = true }

        let sut = makeSut(container: window, reduceMotion: false)

        sut.presenter.show("First")
        #expect(window.subviews.count == 1)

        sut.presenter.dismiss()
        sut.presenter.show("Second")

        await poll(until: { window.subviews.first?.alpha == 1 })
        #expect(sut.presenter.isPresented)
        #expect(sut.presenter.state?.message == "Second")
        #expect(window.subviews.count == 1)
        #expect(window.subviews.first?.alpha == 1)

        sut.presenter.dismiss()
        await poll(until: { window.subviews.isEmpty })
        #expect(window.subviews.isEmpty)
    }

    // MARK: - HostedRender: Light, Dark, Dynamic Type AX3, Reduce Motion

    @Test func `HostedRender adapts frosted card across Light and Dark mode`() throws {
        let size = CGSize(width: 320, height: 240)
        let state = LoadingOverlayPresenter.OverlayState(kind: .loading, message: "Loading", allowsInteraction: true)
        let content = ZStack {
            Color(uiColor: .systemBackground)
            LoadingOverlayView(state: state, reduceMotionOverride: true)
        }

        let lightRender = try HostedRender(content, size: size, userInterfaceStyle: .light)
        let darkRender = try HostedRender(content, size: size, userInterfaceStyle: .dark)

        let fullBounds = CGRect(x: 0, y: 0, width: lightRender.width, height: lightRender.height)
        let lightPixels = lightRender.lightPixelCount(in: fullBounds)
        let darkPixels = darkRender.lightPixelCount(in: fullBounds)

        #expect(lightPixels > darkPixels)
        #expect(darkPixels < lightPixels / 4)
    }

    @Test func `HostedRender renders success and error SF Symbols with semantic colors`() throws {
        let size = CGSize(width: 320, height: 240)
        let successState = LoadingOverlayPresenter.OverlayState(kind: .success, message: "Done", allowsInteraction: false)
        let errorState = LoadingOverlayPresenter.OverlayState(kind: .error, message: "Failed", allowsInteraction: false)

        let successRender = try HostedRender(
            ZStack {
                Color(uiColor: .systemBackground)
                LoadingOverlayView(state: successState, reduceMotionOverride: true)
            },
            size: size,
            userInterfaceStyle: .light
        )
        let errorRender = try HostedRender(
            ZStack {
                Color(uiColor: .systemBackground)
                LoadingOverlayView(state: errorState, reduceMotionOverride: true)
            },
            size: size,
            userInterfaceStyle: .light
        )

        let lightTraits = UITraitCollection(userInterfaceStyle: .light)
        let green = UIColor.systemGreen.resolvedColor(with: lightTraits)
        let red = UIColor.systemRed.resolvedColor(with: lightTraits)

        #expect(try successRender.boundingBox(of: green) != nil)
        #expect(try errorRender.boundingBox(of: red) != nil)
    }

    @Test func `HostedRender scales cleanly to Dynamic Type AX3 without horizontal clipping`() throws {
        let size = CGSize(width: 375, height: 420)
        let state = LoadingOverlayPresenter.OverlayState(
            kind: .loading,
            message: "Loading departure predictions",
            allowsInteraction: true
        )

        let defaultRender = try HostedRender(
            ZStack {
                Color(uiColor: .systemBackground)
                LoadingOverlayView(state: state, reduceMotionOverride: true)
            }
            .environment(\.dynamicTypeSize, .large),
            size: size,
            userInterfaceStyle: .light
        )

        let ax3Render = try HostedRender(
            ZStack {
                Color(uiColor: .systemBackground)
                LoadingOverlayView(state: state, reduceMotionOverride: true)
            }
            .environment(\.dynamicTypeSize, .accessibility3),
            size: size,
            userInterfaceStyle: .light
        )

        let lightTraits = UITraitCollection(userInterfaceStyle: .light)
        let labelColor = UIColor.label.resolvedColor(with: lightTraits)
        let defaultBox = try #require(try defaultRender.boundingBox(of: labelColor))
        let ax3Box = try #require(try ax3Render.boundingBox(of: labelColor))

        #expect(ax3Box.height > defaultBox.height)
        #expect(ax3Box.minX > 10)
        #expect(ax3Box.maxX < CGFloat(ax3Render.width - 10))
    }
}

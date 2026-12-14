//
//  OnboardingScaffoldTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
// LICENSE file in the root directory of this source tree.
//

import Foundation
import SwiftUI
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
@MainActor
final class OnboardingScaffoldTests: OBATestCase {

    @Test func `OnboardingHeroCircle sizes to outer ring 168x168`() {
        let host = UIHostingController(rootView: OnboardingHeroCircle(systemImageName: "bus.fill"))
        let fitted = host.sizeThatFits(in: CGSize(width: 400, height: 400))
        #expect(fitted == CGSize(width: 168, height: 168))
    }

    @Test func `OnboardingScaffold shows progress indicator when progress is provided`() {
        let scaffold = OnboardingScaffold(
            progress: (index: 1, total: 3),
            title: "Welcome to OneBusAway",
            bodyText: "Real-time transit arrivals and trip planning.",
            primaryTitle: "Continue",
            primaryDisabled: false,
            primaryAction: {}
        ) {
            Text("Custom content")
        }
        let host = UIHostingController(rootView: withProgress)
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        host.view.layoutIfNeeded()

        // Find the progress indicator (HStack containing Capsules)
        let progressView = host.view.findViews(ofType: UIStackView.self).first { stack in
            stack.arrangedSubviews.contains { $0 is UIControl || $0 is UIStackView }
        }
        // The progress bar is rendered as a horizontal stack of capsules
        #expect(progressView != nil, "Progress indicator should be visible when progress is provided")
    }

    @Test func `OnboardingScaffold hides progress indicator when progress is nil`() {
        let scaffold = OnboardingScaffold(
            progress: nil,
            title: "Choose Region",
            bodyText: "Select your transit agency.",
            primaryTitle: "Continue",
            primaryDisabled: true,
            primaryAction: {}
        ) {
            EmptyView()
        }
        let host = UIHostingController(rootView: withoutProgress)
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        host.view.layoutIfNeeded()

        // Should not have progress indicator
        let progressView = host.view.findViews(ofType: UIStackView.self).first { stack in
            stack.arrangedSubviews.contains { $0 is UIControl || $0 is UIStackView }
        }
        #expect(progressView == nil, "Progress indicator should be hidden when progress is nil")
    }

    @Test func `OnboardingScaffold primary button is enabled when primaryDisabled is false`() {
        let scaffold = OnboardingScaffold(
            progress: (index: 1, total: 3),
            title: "Welcome to OneBusAway",
            bodyText: "Real-time transit arrivals and trip planning.",
            primaryTitle: "Continue",
            primaryDisabled: false,
            primaryAction: {}
        ) {
            Text("Custom content")
        }
        let host = UIHostingController(rootView: withProgress)
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        host.view.layoutIfNeeded()

        let button = host.view.findViews(ofType: UIButton.self).first { $0.titleLabel?.text == "Continue" }
        #expect(button != nil, "Primary button should exist")
        #expect(button?.isEnabled == true, "Primary button should be enabled when primaryDisabled is false")
    }

    @Test func `OnboardingScaffold primary button is disabled when primaryDisabled is true`() {
        let scaffold = OnboardingScaffold(
            progress: nil,
            title: "Choose Region",
            bodyText: "Select your transit agency.",
            primaryTitle: "Continue",
            primaryDisabled: true,
            primaryAction: {}
        ) {
            EmptyView()
        }
        let host = UIHostingController(rootView: withoutProgress)
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        host.view.layoutIfNeeded()

        let button = host.view.findViews(ofType: UIButton.self).first { $0.titleLabel?.text == "Continue" }
        #expect(button != nil, "Primary button should exist")
        #expect(button?.isEnabled == false, "Primary button should be disabled when primaryDisabled is true")
    }

    @Test func `OnboardingHeroCircle sizes to outer ring 168x168`() {
        let host = UIHostingController(rootView: OnboardingHeroCircle(systemImageName: "bus.fill"))
        let fitted = host.sizeThatFits(in: CGSize(width: 400, height: 400))
        #expect(fitted == CGSize(width: 168, height: 168))
    }
}

// MARK: - View Hierarchy Helpers

extension UIView {
    func findViews<T: UIView>(ofType type: T.Type) -> [T] {
        var results: [T] = []
        if let view = self as? T {
            results.append(view)
        }
        for subview in subviews {
            results.append(contentsOf: subview.findViews(ofType: type))
        }
        return results
    }
}
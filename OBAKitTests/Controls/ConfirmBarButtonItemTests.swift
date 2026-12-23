//
//  ConfirmBarButtonItemTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
struct ConfirmBarButtonItemTests {

    @objc private final class Target: NSObject {
        @objc func fire() {}
    }

    @available(iOS 26.0, *)
    @Test("A confirm item is a white checkmark on a brandAccent capsule, so the system can't pick a dark glyph")
    func whiteCheckmarkOnAccent() throws {
        let target = Target()
        let item = UIBarButtonItem.confirm(title: Strings.done, target: target, action: #selector(Target.fire))

        #expect(item.style == .prominent)
        #expect(item.tintColor == ThemeColors.shared.brandAccent)
        let image = try #require(item.image)
        #expect(image.renderingMode == .alwaysOriginal)
        #expect(item.title == Strings.done)
        #expect(item.accessibilityLabel == Strings.done)
        #expect(item.target === target)
        #expect(item.action == #selector(Target.fire))
    }

    @available(iOS 26.0, *)
    @Test("The closure form keeps its action and the same look")
    func closureForm() {
        let action = UIAction(identifier: .init("confirm-test")) { _ in }
        let item = UIBarButtonItem.confirm(title: Strings.save, primaryAction: action)

        // UIKit stores a copy of the action, so compare its identifier.
        #expect(item.primaryAction?.identifier == action.identifier)
        #expect(item.style == .prominent)
        #expect(item.tintColor == ThemeColors.shared.brandAccent)
        #expect(item.image?.renderingMode == .alwaysOriginal)
        #expect(item.title == Strings.save)
        #expect(item.accessibilityLabel == Strings.save)
    }
}

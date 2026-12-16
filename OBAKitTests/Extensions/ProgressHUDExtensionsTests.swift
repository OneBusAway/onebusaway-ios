//
//  ProgressHUDExtensionsTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
import UIKit
import OBAKitCore
@testable import OBAKit

@MainActor
@Suite(.serialized)
final class ProgressHUDExtensionsTests {
    
    @Test func `Show success and dismiss with message`() {
        // This test is limited since ProgressHUD is a third-party library
        // and we can't easily mock its behavior in unit tests
        // But we can verify the method exists and doesn't crash when called
        
        ProgressHUD.showSuccessAndDismiss(message: "Test Message", dismissAfter: 0.1)
        
        // Verify the method completes without throwing
        #expect(true)
    }
    
    @Test func `Show success and dismiss without message`() {
        ProgressHUD.showSuccessAndDismiss(dismissAfter: 0.1)

        // Verify the method completes without throwing
        #expect(true)
    }

    /// The HUD never takes VoiceOver focus, so its message is announced.
    @Test func `The success announcement is the HUD's message`() {
        #expect(ProgressHUD.successAnnouncement(for: "Bookmark added") == "Bookmark added")
    }

    @Test func `A bare checkmark is announced as Done`() {
        #expect(ProgressHUD.successAnnouncement(for: nil) == Strings.done)
        #expect(ProgressHUD.successAnnouncement(for: "") == Strings.done)
    }

    // MARK: - Subview lifecycle & dismissal synchronization

    private func waitUntil(_ condition: () -> Bool) async throws -> Bool {
        for _ in 0..<80 {
            if condition() {
                return true
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        return condition()
    }

    @Test func `Switching HUD modes replaces subviews without trapping and cleans up on dismiss`() async throws {
        let hud = ProgressHUD()
        defer { hud.hudDestroy() }

        hud.setup(status: "Loading", hide: false, interaction: true)
        #expect(hud.viewBackground != nil)
        #expect(hud.toolbarHUD != nil)
        #expect(hud.toolbarHUD?.alpha == 1)
        #expect(hud.labelStatus?.text == "Loading")
        #expect(hud.viewAnimation?.superview != nil)

        hud.setup(status: "Progress", progress: 0.5, hide: false, interaction: true)
        #expect(hud.viewProgress?.superview != nil)
        #expect(hud.viewAnimation?.superview == nil)

        hud.setup(status: "Done", animatedIcon: .succeed, hide: false, interaction: true)
        #expect(hud.viewAnimatedIcon?.superview != nil)
        #expect(hud.viewProgress?.superview == nil)

        hud.setup(status: "Bookmark", staticImage: UIImage(systemName: "bookmark.fill"), hide: false, interaction: true)
        #expect(hud.staticImageView?.superview != nil)
        #expect(hud.viewAnimatedIcon?.superview == nil)

        hud.hudHide()
        let dismissed = try await waitUntil {
            hud.viewBackground == nil && hud.alpha == 0 && hud.pendingHideCompletionCount == 0
        }

        #expect(dismissed)
        #expect(hud.viewBackground == nil)
        #expect(hud.alpha == 0)
        #expect(hud.pendingHideCompletionCount == 0)
        #expect(hud.toolbarHUD == nil)
        #expect(hud.labelStatus == nil)
        #expect(hud.viewProgress == nil)
        #expect(hud.viewAnimation == nil)
        #expect(hud.viewAnimatedIcon == nil)
        #expect(hud.staticImageView == nil)
    }

    @Test func `Showing HUD during dismiss animation keeps the new HUD active`() async throws {
        let hud = ProgressHUD()
        defer { hud.hudDestroy() }

        hud.setup(status: "First", hide: false, interaction: true)
        #expect(hud.alpha == 1)

        hud.hudHide()
        hud.setup(status: "Second", hide: false, interaction: true)

        // Wait deterministically for the superseded dismiss animation completion block to execute.
        let hideCompleted = try await waitUntil {
            hud.pendingHideCompletionCount == 0
        }

        #expect(hideCompleted)
        #expect(hud.alpha == 1)
        #expect(hud.viewBackground != nil)
        #expect(hud.toolbarHUD != nil)
        #expect(hud.toolbarHUD?.alpha == 1)
        #expect(hud.labelStatus?.text == "Second")
    }
}

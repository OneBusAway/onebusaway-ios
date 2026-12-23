//
//  PromptCardPresenterTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
import UIKit
@testable import OBAKit

/// How a prompt card comes and goes. Each test has a presenter of its own, shown in the test
/// host's scene, and closes it unanimated at the end so no window is left behind.
@MainActor
@Suite(.serialized)
struct PromptCardPresenterTests {

    private func makeCard(title: String = "Change Region?", onPrimary: @escaping () -> Void = {}) -> PromptCard {
        PromptCard(
            title: title,
            message: "Your region is set to Puget Sound, but you appear to be in Tampa Bay.",
            primary: PromptCard.Action(title: "Change to Tampa Bay", perform: onPrimary),
            secondary: PromptCard.Action(title: "Show Puget Sound on the map") {}
        )
    }

    @Test func `Showing a card puts it in a window above the app`() throws {
        let presenter = PromptCardPresenter()
        defer { presenter.dismiss(animated: false) }

        presenter.show(makeCard(), in: try testWindowScene())

        #expect(presenter.card?.title == "Change Region?")
        let window = try #require(presenter.window)
        #expect(window.windowLevel == .alert)
        #expect(!window.isHidden)
    }

    @Test func `A button runs its action, then closes the card`() throws {
        let presenter = PromptCardPresenter()
        defer { presenter.dismiss(animated: false) }
        var changed = 0
        let card = makeCard { changed += 1 }

        presenter.show(card, in: try testWindowScene())
        presenter.press(try #require(card.primary))

        #expect(changed == 1)
        #expect(presenter.card == nil)
    }

    @Test func `A button pressed while the card is closing does nothing`() throws {
        let presenter = PromptCardPresenter()
        defer { presenter.dismiss(animated: false) }
        var changed = 0
        let card = makeCard { changed += 1 }
        let change = try #require(card.primary)

        presenter.show(card, in: try testWindowScene())
        presenter.press(change)
        presenter.press(change)

        #expect(changed == 1)
    }

    @Test func `Closing runs no button`() throws {
        let presenter = PromptCardPresenter()
        defer { presenter.dismiss(animated: false) }
        var changed = 0

        presenter.show(makeCard { changed += 1 }, in: try testWindowScene())
        presenter.dismiss()

        #expect(presenter.card == nil)
        #expect(changed == 0)
    }

    @Test func `A second card while one is up is dropped`() throws {
        let presenter = PromptCardPresenter()
        defer { presenter.dismiss(animated: false) }
        let scene = try testWindowScene()

        presenter.show(makeCard(title: "First"), in: scene)
        let window = presenter.window
        presenter.show(makeCard(title: "Second"), in: scene)

        #expect(presenter.card?.title == "First")
        #expect(presenter.window === window)
    }

    @Test func `Closed unanimated, the card's window goes at once`() throws {
        let presenter = PromptCardPresenter()

        presenter.show(makeCard(), in: try testWindowScene())
        let window = try #require(presenter.window)
        presenter.dismiss(animated: false)

        #expect(presenter.window == nil)
        #expect(window.isHidden)
        #expect(window.windowScene == nil)
    }

    /// A card left up when its scene goes would keep its window, and drop every later card.
    @Test func `A scene disconnect takes the card and its window down`() throws {
        let presenter = PromptCardPresenter()
        defer { presenter.dismiss(animated: false) }
        // A stand-in for the scene, so the notification reaches no one else.
        let scene = NSObject()

        presenter.show(makeCard(), in: try testWindowScene())
        presenter.observeDisconnect(of: scene)
        NotificationCenter.default.post(name: UIScene.didDisconnectNotification, object: scene)

        #expect(presenter.card == nil)
        #expect(presenter.window == nil)
    }
}

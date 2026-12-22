//
//  AgencyAlertBulletinTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

/// The card shown for a new high severity agency alert.
@MainActor
@Suite(.serialized)
struct AgencyAlertBulletinTests {

    private let locale = Locale(identifier: "en_US")

    private func translated(_ text: String) -> TransitRealtime_TranslatedString {
        var translation = TransitRealtime_TranslatedString.Translation()
        translation.language = "en"
        translation.text = text
        var string = TransitRealtime_TranslatedString()
        string.translation = [translation]
        return string
    }

    /// A region-wide alert with whichever of a title, body and link it is given.
    private func makeAlert(title: String?, body: String? = nil, link: URL? = nil) throws -> AgencyAlert {
        var regionWide = TransitRealtime_EntitySelector()
        regionWide.agencyID = ""

        var alert = TransitRealtime_Alert()
        alert.severityLevel = .severe
        alert.informedEntity = [regionWide]
        if let title { alert.headerText = translated(title) }
        if let body { alert.descriptionText = translated(body) }
        if let link { alert.url = translated(link.absoluteString) }

        var entity = TransitRealtime_FeedEntity()
        entity.id = "alert"
        entity.alert = alert
        return try AgencyAlert(feedEntity: entity, agency: nil)
    }

    @Test func `No card for an alert without a title`() throws {
        let alert = try makeAlert(title: nil, body: "Buses are detouring.")
        #expect(AgencyAlertBulletin(agencyAlert: alert, locale: locale) == nil)
    }

    @Test func `The card shows the alert's title and body under a badge`() throws {
        let alert = try makeAlert(title: "Snow routes", body: "Buses are on snow routes today.")
        let card = try #require(AgencyAlertBulletin(agencyAlert: alert, locale: locale)).card

        #expect(card.title == "Snow routes")
        #expect(card.message == "Buses are on snow routes today.")
        #expect(card.badge != nil)
        #expect(card.secondary?.title == Strings.dismiss)
    }

    @Test func `Learn More hands the alert's link to the handler`() throws {
        let link = try #require(URL(string: "https://example.com/alerts/snow"))
        let bulletin = try #require(AgencyAlertBulletin(agencyAlert: try makeAlert(title: "Snow routes", link: link), locale: locale))
        var opened: [URL] = []
        bulletin.showMoreInformationHandler = { opened.append($0) }

        let learnMore = try #require(bulletin.card.primary)
        #expect(learnMore.title == Strings.learnMore)
        learnMore.perform()

        #expect(opened == [link])
    }

    @Test func `An alert without a link has no Learn More`() throws {
        let bulletin = try #require(AgencyAlertBulletin(agencyAlert: try makeAlert(title: "Snow routes"), locale: locale))

        #expect(bulletin.card.primary == nil)
        #expect(bulletin.card.secondary?.title == Strings.dismiss)
    }

    @Test func `Dismiss closes the card`() throws {
        let bulletin = try #require(AgencyAlertBulletin(agencyAlert: try makeAlert(title: "Snow routes"), locale: locale))
        let presenter = PromptCardPresenter()
        defer { presenter.dismiss(animated: false) }

        presenter.show(bulletin.card, in: try testWindowScene())
        #expect(presenter.card?.title == "Snow routes")

        presenter.press(try #require(bulletin.card.secondary))
        #expect(presenter.card == nil)
    }
}

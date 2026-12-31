//
//  TransitAlertHTMLInjectionTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import SwiftUI
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

// MARK: - Mocks

/// Minimal in-memory implementation of `TransitAlertViewModel` for native rendering tests.
private struct MockTransitAlert: TransitAlertViewModel {
    var mockTitle: String?
    var mockBody: String?
    var mockURL: URL?

    func title(forLocale locale: Locale) -> String? { mockTitle }
    func body(forLocale locale: Locale) -> String? { mockBody }
    func url(forLocale locale: Locale) -> URL? { mockURL }
}

// MARK: - HTML Escaping Tests

/// Tests for `String.htmlEscaped`.
///
/// The helper is the lowest-level defence against HTML injection. These tests
/// verify each of the five escaped characters individually, confirm that
/// combinations are handled, and that plain text is returned unchanged.
@Suite(.serialized)
struct StringHTMLEscapedTests {

    @Test
    func `Ampersand is escaped`() {
        #expect("a & b".htmlEscaped == "a &amp; b")
    }

    @Test
    func `Less-than is escaped`() {
        #expect("<script>".htmlEscaped == "&lt;script&gt;")
    }

    @Test
    func `Greater-than is escaped`() {
        #expect("a > b".htmlEscaped == "a &gt; b")
    }

    @Test
    func `Double quote is escaped`() {
        #expect("say \"hi\"".htmlEscaped == "say &quot;hi&quot;")
    }

    @Test
    func `Single quote is escaped`() {
        #expect("it's".htmlEscaped == "it&#x27;s")
    }

    @Test
    func `Plain text is returned unchanged`() {
        let plain = "Normal alert: buses delayed on route 44."
        #expect(plain.htmlEscaped == plain)
    }

    @Test
    func `Script injection payload is neutralised`() {
        let payload = "<script>alert('xss')</script>"
        let escaped = payload.htmlEscaped
        #expect(!escaped.contains("<script>"))
        #expect(!escaped.contains("</script>"))
        #expect(escaped.contains("&lt;script&gt;"))
    }

    @Test
    func `img onerror payload is neutralised`() {
        let payload = #"<img src=x onerror="fetch('//evil.example')">"#
        let escaped = payload.htmlEscaped
        #expect(!escaped.contains("<img"))
        #expect(escaped.contains("&lt;img"))
    }

    @Test
    func `All five special characters in one string`() {
        let payload = #"<b id="x" class='y'>a & b</b>"#
        let escaped = payload.htmlEscaped
        #expect(escaped.contains("&lt;b"))
        #expect(escaped.contains("&amp;"))
        #expect(escaped.contains("&quot;"))
        #expect(escaped.contains("&#x27;"))
        #expect(!escaped.contains("<b"))
    }
}

// MARK: - Native Content & Sanitization Tests

/// Tests for `TransitAlertDetailContent`, the text `TransitAlertDetailView` renders.
@Suite(.serialized)
@MainActor
struct TransitAlertNativeContentTests {

    private let locale = Locale(identifier: "en")

    private func makeAttributedBody(_ body: String) -> AttributedString {
        let alert = MockTransitAlert(mockTitle: "Service Disruption", mockBody: body)
        return TransitAlertDetailContent(alert: alert, locale: locale).attributedBody
    }

    private func linkURLs(in attributed: AttributedString) -> [URL] {
        attributed.runs.compactMap(\.link)
    }

    @Test
    func `Normal title, body, and valid destination URL populate content`() {
        let alert = MockTransitAlert(
            mockTitle: "Service Disruption",
            mockBody: "Route 44 delayed.",
            mockURL: URL(string: "https://alerts.example.com/44")
        )
        let content = TransitAlertDetailContent(alert: alert, locale: locale)
        #expect(content.title == "Service Disruption")
        #expect(content.body == "Route 44 delayed.")
        #expect(content.destinationURL == URL(string: "https://alerts.example.com/44"))
    }

    @Test
    func `Unsafe destination URL schemes are dropped from content`() {
        let alert = MockTransitAlert(
            mockTitle: "Service Disruption",
            mockBody: "Route 44 delayed.",
            mockURL: URL(string: "javascript:alert('xss')")
        )
        let content = TransitAlertDetailContent(alert: alert, locale: locale)
        #expect(content.destinationURL == nil)
    }

    @Test
    func `Script and HTML payloads render literally without link attributes`() {
        let payload = #"<script>steal(document.cookie)</script> <img src=x onerror="fetch('//evil.example')">"#
        let attributed = makeAttributedBody(payload)
        #expect(String(attributed.characters) == payload)
        #expect(linkURLs(in: attributed).isEmpty)
    }

    @Test
    func `Javascript markdown link has link attribute stripped`() {
        let attributed = makeAttributedBody("Click [here](javascript:alert(1)) for details")
        #expect(String(attributed.characters) == "Click here for details")
        #expect(linkURLs(in: attributed).isEmpty)
    }

    @Test
    func `HTTP and HTTPS markdown and bare URLs become clickable links`() {
        let attributed = makeAttributedBody("Read [notice](https://alerts.example.com/1) or visit http://transit.example.org")
        let urls = linkURLs(in: attributed)
        #expect(urls.contains(URL(string: "https://alerts.example.com/1")!))
        #expect(urls.contains(URL(string: "http://transit.example.org")!))
    }

    /// How `HTMLText` writes a link it found in an alert's HTML.
    @Test
    func `An address in parentheses links without the parentheses`() {
        let attributed = makeAttributedBody("See the map (https://example.com/929).")
        #expect(linkURLs(in: attributed) == [URL(string: "https://example.com/929")!])
    }

    @Test
    func `Links are underlined so they read without color`() {
        let attributed = makeAttributedBody("Visit https://transit.example.org today")
        let linkRuns = attributed.runs.filter { $0.link != nil }
        #expect(!linkRuns.isEmpty)
        #expect(linkRuns.allSatisfy { $0.swiftUI.underlineStyle != nil })
    }

    @Test
    func `Body sets no font, so Dynamic Type sizes it`() {
        let attributed = makeAttributedBody("**Detour** on *45th St*, see https://transit.example.org")
        #expect(attributed.runs.allSatisfy { $0.swiftUI.font == nil && $0.uiKit.font == nil })
        #expect(attributed.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
    }

    @Test
    func `Newlines in body are preserved`() {
        let attributed = makeAttributedBody("Line one\nLine two")
        #expect(String(attributed.characters) == "Line one\nLine two")
    }
}

// MARK: - Destination URL Scheme Tests

/// Tests for `TransitAlertDetailContent.isValidAlertURL(_:)`, which gates both the
/// Learn More button and links in the body.
@Suite(.serialized)
struct TransitAlertDestinationURLTests {

    @Test
    func `https URL is valid`() {
        #expect(TransitAlertDetailContent.isValidAlertURL(URL(string: "https://alerts.example.com/1")!))
    }

    @Test
    func `http URL is valid`() {
        #expect(TransitAlertDetailContent.isValidAlertURL(URL(string: "http://alerts.example.com/1")!))
    }

    @Test
    func `HTTPS uppercase scheme is valid`() {
        #expect(TransitAlertDetailContent.isValidAlertURL(URL(string: "HTTPS://alerts.example.com/1")!))
    }

    @Test
    func `javascript URL is invalid`() {
        #expect(!TransitAlertDetailContent.isValidAlertURL(URL(string: "javascript:alert('xss')")!))
    }

    @Test
    func `ftp URL is invalid`() {
        #expect(!TransitAlertDetailContent.isValidAlertURL(URL(string: "ftp://files.example.com/alert.pdf")!))
    }

    @Test
    func `data URL is invalid`() {
        #expect(!TransitAlertDetailContent.isValidAlertURL(URL(string: "data:text/html,<script>evil()</script>")!))
    }
}

// MARK: - Native Rendering, Link Handling & Dark Mode Tests

@Suite(.serialized)
@MainActor
final class TransitAlertNativeRenderingTests {

    private func makePage(_ alert: MockTransitAlert) -> TransitAlertDetailView {
        TransitAlertDetailView(model: TransitAlertDetailModel(
            alert: alert,
            timeframe: TransitAlertTimeframe(timeZone: .current),
            cachedRoutes: nil,
            routeLoader: nil
        ))
    }

    private func hasWKWebView(in view: UIView) -> Bool {
        if String(describing: type(of: view)).contains("WKWebView") {
            return true
        }
        return view.subviews.contains(where: hasWKWebView(in:))
    }

    @Test
    func `Page renders natively with zero WebKit views`() {
        let alert = MockTransitAlert(
            mockTitle: "Route 44 Detour",
            mockBody: "Buses rerouted via 45th St.",
            mockURL: URL(string: "https://alerts.example.com/44")
        )
        let host = UIHostingController(rootView: makePage(alert))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()

        #expect(!hasWKWebView(in: host.view))
        window.isHidden = true
    }

    @Test
    func `Dark mode resolves adaptive page background`() throws {
        let host = UIHostingController(rootView: makePage(MockTransitAlert(mockTitle: "Alert", mockBody: "Body")))
        let backgroundColor = try #require(host.view.backgroundColor)
        let lightColor = backgroundColor.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        let darkColor = backgroundColor.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
        #expect(lightColor != darkColor)
    }

    @Test
    func `https and http link taps open Safari while non-HTTP schemes are rejected`() {
        #expect(TransitAlertDetailView.safariLink(for: URL(string: "https://example.com")!)?.url == URL(string: "https://example.com"))
        #expect(TransitAlertDetailView.safariLink(for: URL(string: "http://example.com")!) != nil)
        #expect(TransitAlertDetailView.safariLink(for: URL(string: "javascript:alert(1)")!) == nil)
        #expect(TransitAlertDetailView.safariLink(for: URL(string: "ftp://files.example.com/alert.pdf")!) == nil)
        #expect(TransitAlertDetailView.safariLink(for: URL(string: "data:text/html,<script>evil()</script>")!) == nil)
    }
}

//
//  TransitAlertHTMLInjectionTests.swift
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

/// Tests for `TransitAlertDetailContent` and native rendering in `TransitAlertDetailViewController`.
@Suite(.serialized)
@MainActor
struct TransitAlertNativeContentTests {

    private let locale = Locale(identifier: "en")

    private func makeAttributedBody(_ body: String) -> NSAttributedString {
        let alert = MockTransitAlert(mockTitle: "Service Disruption", mockBody: body)
        let content = TransitAlertDetailContent(alert: alert, locale: locale)
        return content.attributedBody(compatibleWith: UITraitCollection(preferredContentSizeCategory: .large))
    }

    private func linkURLs(in attributed: NSAttributedString) -> [URL] {
        var urls: [URL] = []
        attributed.enumerateAttribute(.link, in: NSRange(location: 0, length: attributed.length)) { value, _, _ in
            if let url = value as? URL {
                urls.append(url)
            }
        }
        return urls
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
        #expect(attributed.string == payload)
        #expect(linkURLs(in: attributed).isEmpty)
    }

    @Test
    func `Javascript markdown link has link attribute stripped`() {
        let attributed = makeAttributedBody("Click [here](javascript:alert(1)) for details")
        #expect(attributed.string == "Click here for details")
        #expect(linkURLs(in: attributed).isEmpty)
    }

    @Test
    func `HTTP and HTTPS markdown and bare URLs become clickable links`() {
        let attributed = makeAttributedBody("Read [notice](https://alerts.example.com/1) or visit http://transit.example.org")
        let urls = linkURLs(in: attributed)
        #expect(urls.contains(URL(string: "https://alerts.example.com/1")!))
        #expect(urls.contains(URL(string: "http://transit.example.org")!))
    }

    @Test
    func `Newlines in body are preserved`() {
        let attributed = makeAttributedBody("Line one\nLine two")
        #expect(attributed.string == "Line one\nLine two")
    }
}

// MARK: - Destination URL Scheme Tests

/// Tests for `TransitAlertDetailViewController.isValidAlertURL(_:)`.
///
/// `destinationURL` is private, so the scheme gate is tested via the
/// `isValidAlertURL` static helper it delegates to.
@Suite(.serialized)
struct TransitAlertDestinationURLTests {

    @Test
    func `https URL is valid`() {
        #expect(TransitAlertDetailViewController.isValidAlertURL(URL(string: "https://alerts.example.com/1")!))
    }

    @Test
    func `http URL is valid`() {
        #expect(TransitAlertDetailViewController.isValidAlertURL(URL(string: "http://alerts.example.com/1")!))
    }

    @Test
    func `HTTPS uppercase scheme is valid`() {
        #expect(TransitAlertDetailViewController.isValidAlertURL(URL(string: "HTTPS://alerts.example.com/1")!))
    }

    @Test
    func `javascript URL is invalid`() {
        #expect(!TransitAlertDetailViewController.isValidAlertURL(URL(string: "javascript:alert('xss')")!))
    }

    @Test
    func `ftp URL is invalid`() {
        #expect(!TransitAlertDetailViewController.isValidAlertURL(URL(string: "ftp://files.example.com/alert.pdf")!))
    }

    @Test
    func `data URL is invalid`() {
        #expect(!TransitAlertDetailViewController.isValidAlertURL(URL(string: "data:text/html,<script>evil()</script>")!))
    }
}

// MARK: - Native Rendering, Link Handling, Dark Mode & Dynamic Type Tests

@Suite(.serialized)
@MainActor
final class TransitAlertNativeRenderingTests {

    private func hasWKWebView(in view: UIView) -> Bool {
        if String(describing: type(of: view)).contains("WKWebView") {
            return true
        }
        return view.subviews.contains(where: hasWKWebView(in:))
    }

    @Test
    func `View hierarchy renders natively with zero WebKit views`() {
        let alert = MockTransitAlert(
            mockTitle: "Route 44 Detour",
            mockBody: "Buses rerouted via 45th St.",
            mockURL: URL(string: "https://alerts.example.com/44")
        )
        let vc = TransitAlertDetailViewController(alert, locale: .current)
        _ = vc.view

        #expect(!hasWKWebView(in: vc.view))
        #expect(vc.testTitleLabel.text == "Route 44 Detour")
        #expect(vc.testBodyTextView.text == "Buses rerouted via 45th St.")
        #expect(vc.testLearnMoreButton != nil)
    }

    @Test
    func `Learn More button is omitted when alert URL is missing or non-HTTP`() {
        let noURLVC = TransitAlertDetailViewController(MockTransitAlert(mockTitle: "Alert", mockBody: "Body"))
        _ = noURLVC.view
        #expect(noURLVC.testLearnMoreButton == nil)

        let unsafeURLVC = TransitAlertDetailViewController(
            MockTransitAlert(mockTitle: "Alert", mockBody: "Body", mockURL: URL(string: "javascript:alert(1)"))
        )
        _ = unsafeURLVC.view
        #expect(unsafeURLVC.testLearnMoreButton == nil)
    }

    @Test
    func `Dark mode resolves adaptive systemBackground color`() throws {
        let alert = MockTransitAlert(mockTitle: "Alert", mockBody: "Body")
        let vc = TransitAlertDetailViewController(alert, locale: .current)
        _ = vc.view

        let backgroundColor = try #require(vc.view.backgroundColor)
        let lightColor = backgroundColor.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        let darkColor = backgroundColor.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
        #expect(lightColor != darkColor)
    }

    @Test
    func `Dynamic Type scales title and body fonts`() throws {
        let alert = MockTransitAlert(mockTitle: "Service Alert", mockBody: "Expect delays.")
        let vc = TransitAlertDetailViewController(alert, locale: .current)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = vc
        window.makeKeyAndVisible()

        vc.traitOverrides.preferredContentSizeCategory = .medium
        vc.updateTraitsIfNeeded()
        vc.view.layoutIfNeeded()

        let mediumTitleSize = vc.testTitleLabel.font.pointSize
        let mediumBodyFont = try #require(
            vc.testBodyTextView.attributedText.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
        )

        vc.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraLarge
        vc.updateTraitsIfNeeded()
        vc.view.layoutIfNeeded()

        let axTitleSize = vc.testTitleLabel.font.pointSize
        let axBodyFont = try #require(
            vc.testBodyTextView.attributedText.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
        )

        #expect(axTitleSize > mediumTitleSize)
        #expect(axBodyFont.pointSize > mediumBodyFont.pointSize)
    }

    @Test
    func `https and http link taps are accepted while non-HTTP schemes are rejected`() {
        let alert = MockTransitAlert(mockTitle: "t", mockBody: "b")
        let vc = TransitAlertDetailViewController(alert, locale: .current)
        _ = vc.view

        #expect(vc.handleLinkTap(URL(string: "https://example.com")!))
        #expect(vc.handleLinkTap(URL(string: "http://example.com")!))
        #expect(!vc.handleLinkTap(URL(string: "javascript:alert(1)")!))
        #expect(!vc.handleLinkTap(URL(string: "ftp://files.example.com/alert.pdf")!))
        #expect(!vc.handleLinkTap(URL(string: "data:text/html,<script>evil()</script>")!))
    }
}

// MARK: - ServiceAlert HTMLBuilder Tests

@Suite(.serialized)
struct ServiceAlertHTMLBuilderTests {

    private func rendered(tag: HTMLBuilder.Tag = .p, value: String) -> String {
        var builder = HTMLBuilder()
        builder.append(tag, value: value)
        return builder.HTML
    }

    @Test
    func `Script payload in value is escaped`() {
        let html = rendered(value: "<script>alert('xss')</script>")
        #expect(!html.contains("<script>"))
        #expect(html.contains("&lt;script&gt;"))
    }

    @Test
    func `img onerror payload in value is escaped`() {
        let html = rendered(value: #"<img src=x onerror="evil()">"#)
        #expect(!html.contains("<img"))
        #expect(html.contains("&lt;img"))
    }

    @Test
    func `Ampersand and quotes in value are escaped`() {
        let html = rendered(value: #"Buses & Trains "express" 'local'"#)
        #expect(html.contains("&amp;"))
        #expect(html.contains("&quot;"))
        #expect(html.contains("&#x27;"))
    }

    @Test
    func `Tag structure survives escaping`() {
        let html = rendered(tag: .h1, value: "Hello <b>world</b>")
        #expect(html.hasPrefix("<h1>"))
        #expect(html.hasSuffix("</h1>"))
        #expect(html.contains("Hello &lt;b&gt;world&lt;/b&gt;"))
    }

    @Test
    func `Plain text passes through with tags only`() {
        let html = rendered(value: "Route 44 delayed.")
        #expect(html == "<p>Route 44 delayed.</p>")
    }
}

// MARK: - ServiceAlert URL Routing Tests

@Suite(.serialized)
struct ServiceAlertURLRoutingTests {

    @Test
    func `https URL routes to Safari`() {
        let url = URL(string: "https://example.com/alert")!
        #expect(ServiceAlertViewController.isSafariURL(url))
        #expect(!ServiceAlertViewController.isBlockedURL(url))
    }

    @Test
    func `http URL routes to Safari`() {
        let url = URL(string: "http://example.com/alert")!
        #expect(ServiceAlertViewController.isSafariURL(url))
    }

    @Test
    func `tel URL routes to system open, not Safari`() {
        let url = URL(string: "tel:+12065550100")!
        #expect(!ServiceAlertViewController.isSafariURL(url))
        #expect(!ServiceAlertViewController.isBlockedURL(url))
    }

    @Test
    func `mailto URL routes to system open, not Safari`() {
        let url = URL(string: "mailto:info@example.com")!
        #expect(!ServiceAlertViewController.isSafariURL(url))
        #expect(!ServiceAlertViewController.isBlockedURL(url))
    }

    @Test
    func `custom app scheme routes to system open`() {
        let url = URL(string: "transitapp://open?stop=123")!
        #expect(!ServiceAlertViewController.isSafariURL(url))
        #expect(!ServiceAlertViewController.isBlockedURL(url))
    }

    @Test
    func `own app scheme is dropped`() {
        guard let scheme = Bundle.main.extensionURLScheme else {
            Issue.record("missing extensionURLScheme")
            return
        }
        let url = URL(string: "\(scheme)://add-region?name=test")!
        #expect(!ServiceAlertViewController.isSafariURL(url))
        #expect(ServiceAlertViewController.isBlockedURL(url))
    }

    @Test
    func `javascript URL is dropped`() {
        let url = URL(string: "javascript:alert(1)")!
        #expect(!ServiceAlertViewController.isSafariURL(url))
        #expect(ServiceAlertViewController.isBlockedURL(url))
    }

    @Test
    func `data URL is dropped`() {
        let url = URL(string: "data:text/html,<script>evil()</script>")!
        #expect(!ServiceAlertViewController.isSafariURL(url))
        #expect(ServiceAlertViewController.isBlockedURL(url))
    }
}

// MARK: - Retain Cycle Tests

/// Verifies that `TransitAlertDetailViewController` deallocates after its last
/// strong reference is released — covering back-button, edge-swipe, and
/// swipe-to-dismiss exits that never call `close()`.
@Suite(.serialized)
@MainActor
final class TransitAlertRetainCycleTests {

    /// Creates a view controller, loads its native view hierarchy and button/text
    /// actions, then releases the only strong reference and asserts deallocation.
    @Test
    func `Controller deallocates when view is loaded and last reference is released`() {
        let alert = MockTransitAlert(
            mockTitle: "Service Disruption",
            mockBody: "Route 44 delayed.",
            mockURL: URL(string: "https://alerts.example.com/44")
        )
        weak var weakVC: TransitAlertDetailViewController?

        // Scope + autoreleasepool ensures UIKit/ObjC temporary retains drain at exit.
        autoreleasepool {
            let vc = TransitAlertDetailViewController(alert, locale: .current)
            weakVC = vc
            _ = vc.view
        }

        // If a retain cycle exists, `weakVC` remains non-nil here.
        #expect(weakVC == nil, "TransitAlertDetailViewController was not deallocated")
    }
}

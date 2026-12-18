//
//  ServiceAlertReaderTests.swift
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

// MARK: - HTML Sanitization Tests

@Suite(.serialized)
struct ServiceAlertHTMLSanitizerTests {

    private func plainString(_ html: String) -> String {
        String(ServiceAlertHTMLSanitizer.sanitizeToAttributedString(html).characters)
    }

    @Test
    func `Script elements and inner payload are completely stripped`() {
        let payloads = [
            "<script>alert('xss')</script>Route 44 delayed.",
            "<SCRIPT SRC=\"https://evil.example/x.js\">steal()</SCRIPT>Route 44 delayed.",
            "Route 44 delayed.<script>alert(1)",
            "<scr<script>ipt>alert(1)</script>Route 44 delayed."
        ]

        for payload in payloads {
            let output = plainString(payload)
            #expect(!output.contains("alert("))
            #expect(!output.contains("steal("))
            #expect(!output.lowercased().contains("<script"))
            #expect(output.contains("Route 44 delayed."))
        }
    }

    @Test
    func `Dangerous active tags and comments are stripped`() {
        let html = """
        <style>body{display:none}</style>\
        <!-- hidden comment -->\
        <iframe src="https://evil.example">frame text</iframe>\
        <svg onload="alert(1)"><text>svg text</text></svg>\
        <object data="x">obj</object>\
        <embed src="x">\
        <img src=x alt="a > b" onerror="fetch('//evil.example')">\
        <p>Safe alert body.</p>\
        <!-- unclosed comment
        """

        let output = plainString(html)
        #expect(output == "Safe alert body.")
    }

    @Test
    func `Event handler attributes on safe formatting tags are stripped while preserving formatting`() {
        let html = #"<b onclick="alert(1)">Important:</b> <i onmouseover="evil()">Detour</i>"#
        let attributed = ServiceAlertHTMLSanitizer.sanitizeToAttributedString(html)
        #expect(String(attributed.characters) == "Important: Detour")

        let boldRun = attributed.runs.first { String(attributed[$0.range].characters) == "Important:" }
        let italicRun = attributed.runs.first { String(attributed[$0.range].characters) == "Detour" }
        #expect(boldRun?.inlinePresentationIntent?.contains(.stronglyEmphasized) == true)
        #expect(italicRun?.inlinePresentationIntent?.contains(.emphasized) == true)
    }

    @Test
    func `Escaped HTML entities decode after tag parsing without re-interpreting tags`() {
        let html = "&lt;script&gt;alert(&#x27;xss&#x27;)&lt;/script&gt; &amp; &quot;quoted&quot; &mdash; Route&nbsp;44&rsquo;s stop"
        let output = plainString(html)
        #expect(output == "<script>alert('xss')</script> & \"quoted\" — Route 44’s stop")
    }

    @Test
    func `Malformed tags and literal angle brackets do not swallow alert text`() {
        let text = "Wait < 5 minutes and > 2 buses; <b>Detour"
        let output = plainString(text)
        #expect(output == "Wait < 5 minutes and > 2 buses; Detour")
    }

    @Test
    func `Block tags and lists format cleanly into native paragraphs and bullets`() {
        let html = """
        <p>First paragraph.</p>
        <p>Second<br>line.</p>
        <ul>
          <li>Stop A</li>
          <li>Stop B</li>
        </ul>
        """
        let output = plainString(html)
        #expect(output == "First paragraph.\n\nSecond\nline.\n\n• Stop A\n• Stop B")
    }
}

// MARK: - Link Filtering Tests

@Suite(.serialized)
struct ServiceAlertLinkFilteringTests {

    private func links(in attributed: AttributedString) -> [(text: String, url: URL)] {
        attributed.runs.compactMap { run in
            guard let url = run.link else { return nil }
            return (String(attributed[run.range].characters), url)
        }
    }

    @Test
    func `Safe http, https, mailto, and tel anchor links are preserved`() {
        let html = """
        Visit <a href="https://alerts.example.com/detour?a=1&amp;b=2">detour map</a>, \
        <a href='http://transit.example.org'>homepage</a>, \
        <a href="mailto:rider@example.com">email</a>, or \
        <a href="tel:+12065550100">call us</a>.
        """
        let attributed = ServiceAlertHTMLSanitizer.sanitizeToAttributedString(html)
        let found = links(in: attributed)

        #expect(found.count == 4)
        #expect(found[0].text == "detour map")
        #expect(found[0].url == URL(string: "https://alerts.example.com/detour?a=1&b=2"))
        #expect(found[1].text == "homepage")
        #expect(found[1].url == URL(string: "http://transit.example.org"))
        #expect(found[2].text == "email")
        #expect(found[2].url == URL(string: "mailto:rider@example.com"))
        #expect(found[3].text == "call us")
        #expect(found[3].url == URL(string: "tel:+12065550100"))
    }

    @Test
    func `Dangerous and smuggled URL schemes are stripped while preserving anchor text`() {
        let html = """
        <a href="javascript:alert(1)">js1</a> \
        <a href="JAVASCRIPT:alert(2)">js2</a> \
        <a href="&#106;avascript:alert(3)">js3</a> \
        <a href="java\nscript:alert(4)">js4</a> \
        <a href="data:text/html,<script>evil()</script>">data</a> \
        <a href="vbscript:msgbox(1)">vb</a> \
        <a href="file:///etc/passwd">file</a> \
        <a href="ftp://files.example.com/a.pdf">ftp</a>
        """
        let attributed = ServiceAlertHTMLSanitizer.sanitizeToAttributedString(html)
        #expect(links(in: attributed).isEmpty)
        let text = String(attributed.characters)
        for label in ["js1", "js2", "js3", "js4", "data", "vb", "file", "ftp"] {
            #expect(text.contains(label))
        }
    }

    @Test
    func `Own app extension scheme is stripped from links`() throws {
        let scheme = try #require(Bundle.main.extensionURLScheme)
        let html = #"<a href="\#(scheme)://add-region?name=evil">Deep link</a>"#
        let attributed = ServiceAlertHTMLSanitizer.sanitizeToAttributedString(html)
        #expect(String(attributed.characters) == "Deep link")
        #expect(links(in: attributed).isEmpty)
    }

    @Test
    func `Bare safe links in plain text are auto-detected while unsafe schemes are ignored`() {
        let text = "Check https://alerts.example.com or email help@example.com; ignore javascript:alert(1)."
        let attributed = ServiceAlertHTMLSanitizer.sanitizeToAttributedString(text)
        let urls = links(in: attributed).map(\.url)
        #expect(urls.contains(URL(string: "https://alerts.example.com")!))
        #expect(urls.contains(URL(string: "mailto:help@example.com")!))
        #expect(!urls.contains { $0.scheme?.lowercased() == "javascript" })
    }

    @Test
    func `sanitizedLinkURL enforces scheme and target validity`() {
        #expect(ServiceAlertHTMLSanitizer.sanitizedLinkURL(from: "https://example.com/alert") != nil)
        #expect(ServiceAlertHTMLSanitizer.sanitizedLinkURL(from: "http://example.com/alert") != nil)
        #expect(ServiceAlertHTMLSanitizer.sanitizedLinkURL(from: "mailto:info@example.com") != nil)
        #expect(ServiceAlertHTMLSanitizer.sanitizedLinkURL(from: "tel:+12065550100") != nil)

        #expect(ServiceAlertHTMLSanitizer.sanitizedLinkURL(from: "javascript:alert(1)") == nil)
        #expect(ServiceAlertHTMLSanitizer.sanitizedLinkURL(from: "&#106;avascript:alert(1)") == nil)
        #expect(ServiceAlertHTMLSanitizer.sanitizedLinkURL(from: "data:text/html,<script>1</script>") == nil)
        #expect(ServiceAlertHTMLSanitizer.sanitizedLinkURL(from: "https://") == nil)
        #expect(ServiceAlertHTMLSanitizer.sanitizedLinkURL(from: "mailto:") == nil)
        #expect(ServiceAlertHTMLSanitizer.sanitizedLinkURL(from: "   ") == nil)
    }

    @Test @MainActor
    func `ServiceAlertDetailContent drops unsafe alert URL and sanitizes title and body`() throws {
        let json = """
        {
          "id": "alert-xss-1",
          "creationTime": 1700000000000,
          "reason": "CONSTRUCTION",
          "severity": "SEVERE",
          "summary": { "lang": "en", "value": "<b>Route 44</b> <script>evil()</script>Detour" },
          "description": { "lang": "en", "value": "<p>Use stop <a href=\\"javascript:alert(1)\\">North</a> or <a href=\\"https://example.com/map\\">map</a>.</p>" },
          "url": { "lang": "en", "value": "javascript:alert(1)" },
          "activeWindows": [],
          "allAffects": [],
          "consequences": [],
          "publicationWindows": []
        }
        """
        let alert = try JSONDecoder.RESTDecoder().decode(ServiceAlert.self, from: Data(json.utf8))
        let formatters = Formatters(locale: Locale(identifier: "en_US"), calendar: Calendar(identifier: .gregorian), themeColors: ThemeColors.shared)
        let content = ServiceAlertDetailContent(serviceAlert: alert, formatters: formatters)

        #expect(content.title == "Route 44 Detour")
        #expect(content.learnMoreURL == nil)
        let body = try #require(content.body)
        #expect(String(body.characters) == "Use stop North or map.")
        #expect(links(in: body).map(\.url) == [URL(string: "https://example.com/map")!])
    }
}

// MARK: - Native UIKit Host Tests

@Suite(.serialized)
final class ServiceAlertNativeHostingTests: OBATestCase {
    var queue: OperationQueue!

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    private func createApplication(dataLoader: MockDataLoader) -> Application {
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)

        let locManager = MockAuthorizedLocationManager(
            updateLocation: TestData.mockSeattleLocation,
            updateHeading: TestData.mockHeading
        )
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)

        let config = makeAppConfig(
            regionsBaseURL: regionsURL,
            apiKey: apiKey,
            appVersion: appVersion,
            userDefaults: userDefaults,
            analytics: AnalyticsMock(),
            queue: queue,
            locationService: locationService,
            bundledRegionsFilePath: bundledRegionsPath,
            regionsAPIPath: regionsAPIPath,
            dataLoader: dataLoader,
            fixedRegionName: Fixtures.pugetSoundRegion.name
        )

        return Application(config: config)
    }

    private func loadServiceAlert() throws -> ServiceAlert {
        let data = Fixtures.loadData(file: "arrival-and-departure-for-stop-MTS_11589.json")
        let response = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<ArrivalDeparture>.self, from: data)
        return try #require(response.references?.serviceAlerts.first)
    }

    private func hasWKWebView(in view: UIView) -> Bool {
        if String(describing: type(of: view)).contains("WKWebView") {
            return true
        }
        return view.subviews.contains(where: hasWKWebView(in:))
    }

    @Test @MainActor
    func `ServiceAlertViewController hosts native view hierarchy with zero WebKit views`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let alert = try loadServiceAlert()

        let vc = ServiceAlertViewController(serviceAlert: alert, application: app)
        _ = vc.view
        vc.view.layoutIfNeeded()

        #expect(!hasWKWebView(in: vc.view))
    }

    @Test @MainActor
    func `ServiceAlertViewController openAlertURL filters allowed and blocked schemes`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let alert = try loadServiceAlert()
        let vc = ServiceAlertViewController(serviceAlert: alert, application: app)
        _ = vc.view

        #expect(vc.openAlertURL(URL(string: "https://example.com")!))
        #expect(vc.openAlertURL(URL(string: "http://example.com")!))
        #expect(vc.openAlertURL(URL(string: "mailto:info@example.com")!))
        #expect(vc.openAlertURL(URL(string: "tel:+12065550100")!))

        #expect(!vc.openAlertURL(URL(string: "javascript:alert(1)")!))
        #expect(!vc.openAlertURL(URL(string: "data:text/html,<script>1</script>")!))
        if let scheme = Bundle.main.extensionURLScheme {
            #expect(!vc.openAlertURL(URL(string: "\(scheme)://add-region?name=test")!))
        }
    }

    @Test @MainActor
    func `ServiceAlertViewController deallocates cleanly with no retain cycle`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let alert = try loadServiceAlert()

        weak var weakVC: ServiceAlertViewController?
        autoreleasepool {
            let vc = ServiceAlertViewController(serviceAlert: alert, application: app)
            weakVC = vc
            _ = vc.view
            vc.viewDidAppear(false)
        }

        #expect(weakVC == nil, "ServiceAlertViewController was not deallocated")
    }
}

// MARK: - Dark Mode & AX3 HostedRender Tests

@Suite(.serialized)
@MainActor
struct ServiceAlertHostedRenderTests {

    private func sampleContent() -> ServiceAlertDetailContent {
        let html = """
        <p><b>Route 44</b> is rerouted via 45th St due to construction. \
        Visit <a href="https://alerts.example.com/44">service map</a> or \
        call <a href="tel:+12065550100">206-555-0100</a>.</p>\
        <script>alert('xss')</script>
        """
        return ServiceAlertDetailContent(
            title: "Route 44 Detour",
            createdAtText: "Dec 18, 2026 at 8:00 AM",
            body: ServiceAlertHTMLSanitizer.sanitizeToAttributedString(html),
            learnMoreURL: URL(string: "https://alerts.example.com/44"),
            sections: [
                ServiceAlertDetailSection(
                    id: "in_effect",
                    title: "In Effect",
                    items: ["Dec 18, 2026 – Dec 20, 2026"]
                ),
                ServiceAlertDetailSection(
                    id: "affected_routes",
                    title: "Affected Routes",
                    items: ["44", "45"]
                )
            ]
        )
    }

    @Test
    func `Light mode and Dark mode render adaptive backgrounds and legible text`() throws {
        let size = CGSize(width: 390, height: 640)
        let content = sampleContent()

        let lightRender = try HostedRender(
            ServiceAlertDetailView(content: content)
                .environment(\.colorScheme, .light),
            size: size,
            userInterfaceStyle: .light
        )
        // Top-left padding pixel reflects light systemBackground.
        #expect(lightRender.luminance(x: 4, y: 4) > 200)

        let darkRender = try HostedRender(
            ServiceAlertDetailView(content: content)
                .environment(\.colorScheme, .dark),
            size: size,
            userInterfaceStyle: .dark
        )
        // Top-left padding pixel reflects dark systemBackground.
        #expect(darkRender.luminance(x: 4, y: 4) < 50)
        // Light text & accent ink draws across the content area in Dark Mode.
        let contentRegion = CGRect(x: 0, y: 0, width: darkRender.width, height: darkRender.height)
        #expect(darkRender.lightPixelCount(in: contentRegion) > 500)
    }

    @Test
    func `Dark mode with AX3 Dynamic Type and Increased Contrast renders and expands vertically`() throws {
        let size = CGSize(width: 390, height: 844)
        let content = sampleContent()

        let mediumHost = UIHostingController(
            rootView: ServiceAlertDetailView(content: content)
                .environment(\.dynamicTypeSize, .medium)
        )
        let mediumSize = mediumHost.sizeThatFits(in: CGSize(width: size.width, height: .greatestFiniteMagnitude))

        let ax3View = ServiceAlertDetailView(content: content)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, .accessibility3)

        let ax3Host = UIHostingController(rootView: ax3View)
        ax3Host.traitOverrides.accessibilityContrast = .high
        let ax3Size = ax3Host.sizeThatFits(in: CGSize(width: size.width, height: .greatestFiniteMagnitude))
        #expect(ax3Size.height > mediumSize.height)

        let ax3DarkRender = try HostedRender(
            ax3View,
            size: size,
            userInterfaceStyle: .dark,
            accessibilityContrast: .high
        )
        #expect(ax3DarkRender.luminance(x: 4, y: 4) < 50)
        let contentRegion = CGRect(x: 0, y: 0, width: ax3DarkRender.width, height: ax3DarkRender.height)
        #expect(ax3DarkRender.lightPixelCount(in: contentRegion) > 500)
    }
}

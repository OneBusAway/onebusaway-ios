//
//  DocumentWebView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import WebKit
import UIKit

/// Navigation policy helper enforcing safe local/external scheme rules on `DocumentWebView`.
enum DocumentWebViewNavigationPolicy {
    static func navigationActionPolicy(
        for url: URL?,
        allowedExternalSchemes: Set<String> = ["https", "http"],
        isMainFrame: Bool = true
    ) -> WKNavigationActionPolicy {
        guard let url else { return .cancel }
        guard let scheme = url.scheme?.lowercased() else { return .cancel }

        // Permit internal loadHTMLString blank documents only.
        if url.absoluteString == "about:blank" || scheme == "about" {
            return url.absoluteString == "about:blank" ? .allow : .cancel
        }

        // Reject file://, javascript:, data:, and custom scheme payloads inside document views.
        guard allowedExternalSchemes.contains(scheme), url.host != nil else {
            return .cancel
        }

        return isMainFrame ? .allow : .cancel
    }
}

/// A web view expressly meant for rendering local content, like documents and credits.
///
/// Set content using the `setPageContent()` method, which will wrap the specified
/// HTML fragment with an HTML document, allowing for comfortable reading on a phone.
class DocumentWebView: WKWebView, WKNavigationDelegate {

    static let actionButtonHandlerName = "actionButtonClicked"

    /// Optional handler invoked when the user taps an allowed external HTTP(S) link
    /// while `DocumentWebView` remains its own `WKNavigationDelegate`.
    var onLinkActivated: ((URL) -> Void)?

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        let hardenedConfig = Self.hardenedConfiguration(basedOn: configuration)
        super.init(frame: frame, configuration: hardenedConfig)
        navigationDelegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Returns a copy/hardened configuration using ephemeral non-persistent website storage
    /// and disabling programmatic popup windows.
    static func hardenedConfiguration(basedOn configuration: WKWebViewConfiguration = WKWebViewConfiguration()) -> WKWebViewConfiguration {
        let hardened = (configuration.copy() as? WKWebViewConfiguration) ?? WKWebViewConfiguration()
        hardened.websiteDataStore = .nonPersistent()
        let copiedPreferences = (try? NSKeyedArchiver.archivedData(withRootObject: configuration.preferences, requiringSecureCoding: true))
            .flatMap { try? NSKeyedUnarchiver.unarchivedObject(ofClass: WKPreferences.self, from: $0) }
            ?? WKPreferences()
        copiedPreferences.javaScriptCanOpenWindowsAutomatically = false
        hardened.preferences = copiedPreferences
        return hardened
    }

    /// Pass along either a plain string or an HTML fragment to render it in the web view.
    ///
    /// Example: You can pass in either values like "hello world" or `"<h1>Hello</h1><p>World</p>"`
    ///
    /// - Parameter htmlFragment: The content to render in the web view.
    /// - Parameter actionButtonTitle: The title of the optional button shown at the bottom of the web view.
    func setPageContent(_ htmlFragment: String, actionButtonTitle: String? = nil) {
        var content = pageBody
            .replacingOccurrences(of: "{{{oba_page_content}}}", with: htmlFragment)
            .replacingOccurrences(of: "{{{accent_color}}}", with: accentHexColor)
            .replacingOccurrences(of: "{{{accent_foreground_color}}}", with: accentForegroundColor)

        // Construct button HTML if actionButtonTitle is present and not empty
        let buttonText: String? = actionButtonTitle.flatMap { title in
            title.isEmpty ? nil : """
                <div class="actions__button-container">
                    <button type="button" class="actions__button-container__button" onclick="window.webkit.messageHandlers.actionButtonClicked.postMessage({})">
                        \(title)
                    </button>
                </div>
                """
        }
        // Use coalescing operator to remove action button placeholder if buttonText is nil
        content = content.replacingOccurrences(of: "{{{oba_page_actions}}}", with: buttonText ?? "")

        loadHTMLString(content, baseURL: nil)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        let url = navigationAction.request.url
        let policy = DocumentWebViewNavigationPolicy.navigationActionPolicy(
            for: url,
            isMainFrame: isMainFrame
        )

        if policy == .allow,
           navigationAction.navigationType == .linkActivated,
           let url,
           url.host != nil,
           let onLinkActivated {
            onLinkActivated(url)
            decisionHandler(.cancel)
            return
        }

        decisionHandler(policy)
    }

    private var accentForegroundColor: String {
        let hex = UIColor.accentColor.contrastingTextColor.toHex!
        return "#\(hex)"
    }

    private var accentHexColor: String {
        let hex = UIColor.accentColor.toHex!
        return "#\(hex)"
    }

    private var pageBody: String {
        let htmlPath = Bundle.module.path(forResource: "document_web_view_content", ofType: "html")!
        return try! String(contentsOfFile: htmlPath, encoding: .utf8) // swiftlint:disable:this force_try
    }
}

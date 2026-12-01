//
//  TransitAlertDetailViewController.swift
//  OBAKit
//
//  Created by Alan Chu on 10/31/20.
//

import OBAKitCore
import UIKit
@preconcurrency import WebKit
import SafariServices

/// Renders a full page version of a `TransitAlertViewModel`
///
/// This includes an optional "Learn More" button at the bottom of the page if the transit alert has a value for `url(forLocale:)`.
class TransitAlertDetailViewController: UIViewController, WKScriptMessageHandler, WKNavigationDelegate {
    private let locale: Locale
    var onClose: (() -> Void)?

    init(_ transitAlert: TransitAlertViewModel, locale: Locale = .current, onClose: (() -> Void)? = nil) {
        self.transitAlert = transitAlert
        self.locale = locale
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)

        self.title = Strings.serviceAlert

        navigationItem.largeTitleDisplayMode = .never
    }

    override func viewDidLoad() {
        if navigationItem.rightBarButtonItem == nil {
            navigationItem.rightBarButtonItem = UIBarButtonItem(customView: closeButton)
        }

        view.addSubview(webView)

        let html = Self.htmlFragment(for: transitAlert, locale: locale)
        webView.setPageContent(html, actionButtonTitle: destinationURL != nil ? Strings.learnMore : nil)
    }

    /// Builds the HTML fragment for a transit alert, with all user-supplied strings escaped.
    /// Exposed as `internal` so tests can assert on the output directly without loading a view.
    static func htmlFragment(for alert: TransitAlertViewModel, locale: Locale) -> String {
        let title = (alert.title(forLocale: locale) ?? Strings.serviceAlert).htmlEscaped
        let rawBody = alert.body(forLocale: locale) ?? OBALoc("transit_alert.no_additional_details.body", value: "No additional details available.", comment: "A notice when a transit alert doesn't have body text.")
        // Escape first, then convert newlines to <br> so the line breaks survive
        // HTML rendering without re-introducing any injection surface.
        let body = rawBody.htmlEscaped.replacingOccurrences(of: "\n", with: "<br>")
        return """
        <h1 class='title'>\(title)</h1>
        <p class='body'>\(body)</p>
        """
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard isModalInPresentation else { return }
        self.navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(close))
    }

    // MARK: - Transit Alert

    private let transitAlert: TransitAlertViewModel

    /// Returns the alert's URL only when its scheme is `https` or `http`.
    /// Any other scheme (e.g. `javascript:`) is silently dropped.
    private var destinationURL: URL? {
        guard let url = transitAlert.url(forLocale: locale),
              Self.isValidAlertURL(url) else {
            return nil
        }
        return url
    }

    /// Returns `true` when `url` has an `http` or `https` scheme (case-insensitive).
    /// Exposed as `internal` so tests can assert on scheme-gating directly.
    static func isValidAlertURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "https" || scheme == "http"
    }

    // MARK: - Web View

    var testWebView: DocumentWebView { webView }

    private lazy var webView: DocumentWebView = {
        let configuration = WKWebViewConfiguration()
        let userContentController = WKUserContentController()
        userContentController.add(WeakScriptMessageHandler(self), name: DocumentWebView.actionButtonHandlerName)
        configuration.userContentController = userContentController

        let view = DocumentWebView(frame: view.bounds, configuration: configuration)
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.navigationDelegate = self
        view.isOpaque = false
        view.backgroundColor = ThemeColors.shared.systemBackground
        view.isInspectable = true

        return view
    }()

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard
            message.name == DocumentWebView.actionButtonHandlerName,
            let destinationURL
        else {
            return
        }

        let safari = SFSafariViewController(url: destinationURL)
        present(safari, animated: true)
    }

    // MARK: - WKNavigationDelegate

    /// Handles navigation policy for the alert web view:
    /// - Non-link navigations (e.g. the initial `loadHTMLString` load) are allowed.
    /// - User-tapped links with a valid http/https URL are opened in Safari; the
    ///   in-app navigation is cancelled.
    /// - User-tapped links with any other scheme are cancelled without opening anything.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        // Allow non-link navigations (page load, form submits, etc.).
        guard navigationAction.navigationType == .linkActivated else {
            decisionHandler(.allow)
            return
        }

        // For link taps, only open http/https URLs in Safari; cancel everything else.
        if let url = navigationAction.request.url, Self.isValidAlertURL(url) {
            let safari = SFSafariViewController(url: url)
            present(safari, animated: true)
        }
        decisionHandler(.cancel)
    }

    // MARK: - Script message handler

    /// `WKUserContentController` retains its `WKScriptMessageHandler` strongly;
    /// forward through a weak target so it never retains this controller.
    private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
        weak var target: WKScriptMessageHandler?

        init(_ target: WKScriptMessageHandler) {
            self.target = target
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            target?.userContentController(userContentController, didReceive: message)
        }
    }

    // MARK: - Close

    private lazy var closeButton: UIButton = {
        let btn = UIButton.buildCloseButton()
        btn.addTarget(self, action: #selector(close), for: .touchUpInside)

        return btn
    }()

    @objc func close() {
        if let onClose {
            onClose()
        } else if let navController = self.navigationController,
                  navController.topViewController == self,
                  navController.viewControllers.count > 1 {
            // Pushed onto an existing navigation stack: pop, don't dismiss.
            navController.popViewController(animated: true)
        } else {
            self.dismiss(animated: true, completion: nil)
        }
    }

    required init?(coder aDecoder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

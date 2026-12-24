//
//  DocumentWebViewTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
import WebKit
@testable import OBAKit

/// Tests for the `DocumentWebView` component.
@Suite(.serialized)
@MainActor
final class DocumentWebViewTests {

    /// Helper delegate to bridge WKNavigationDelegate callbacks to async/await.
    private nonisolated final class NavigationDelegate: NSObject, WKNavigationDelegate, @unchecked Sendable {
        var onFinish: (@Sendable (WKWebView) -> Void)?
        var onError: (@Sendable (Error) -> Void)?

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onFinish?(webView)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            onError?(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            onError?(error)
        }
    }

    /// Thread-safe wrapper to ensure the continuation is resumed exactly once.
    private nonisolated final class CancellableContinuation: @unchecked Sendable {
        private var continuation: CheckedContinuation<Void, Error>?
        private var result: Result<Void, Error>?
        private var hasResumed = false
        private let lock = NSLock()

        nonisolated func set(_ c: CheckedContinuation<Void, Error>) {
            var storedResult: Result<Void, Error>?
            lock.lock()
            if hasResumed {
                lock.unlock()
                return
            }
            if let res = result {
                hasResumed = true
                storedResult = res
            } else {
                continuation = c
            }
            lock.unlock()
            
            if let res = storedResult {
                switch res {
                case .success: c.resume()
                case .failure(let e): c.resume(throwing: e)
                }
            }
        }

        nonisolated func resume() {
            var cToResume: CheckedContinuation<Void, Error>?
            lock.lock()
            if hasResumed || result != nil {
                lock.unlock()
                return
            }
            if let c = continuation {
                hasResumed = true
                cToResume = c
                continuation = nil
            } else {
                result = .success(())
            }
            lock.unlock()
            
            cToResume?.resume()
        }

        nonisolated func resume(throwing error: Error) {
            var cToResume: CheckedContinuation<Void, Error>?
            lock.lock()
            if hasResumed || result != nil {
                lock.unlock()
                return
            }
            if let c = continuation {
                hasResumed = true
                cToResume = c
                continuation = nil
            } else {
                result = .failure(error)
            }
            lock.unlock()
            
            cToResume?.resume(throwing: error)
        }
    }

    private struct TimeoutError: Error {}

    /// Verifies that the internal JS action button handler name is correct.
    @Test func testActionButtonHandlerName() {
        #expect(DocumentWebView.actionButtonHandlerName == "actionButtonClicked")
    }

    /// Verifies that setting page content injects the HTML and button appropriately.
    @Test func testSetPageContentRendersHTMLWithButton() async throws {
        let webView = DocumentWebView()
        let delegate = NavigationDelegate()
        let cancellable = CancellableContinuation()
        
        delegate.onFinish = { _ in cancellable.resume() }
        delegate.onError = { error in cancellable.resume(throwing: error) }
        webView.navigationDelegate = delegate

        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                        cancellable.set(continuation)

                        DispatchQueue.main.async {
                            webView.setPageContent("<h1>Test Content</h1>", actionButtonTitle: "Test Button")
                        }
                    }
                } onCancel: {
                    cancellable.resume(throwing: CancellationError())
                    DispatchQueue.main.async {
                        webView.stopLoading()
                    }
                }
            }

            group.addTask {
                try await Task.sleep(nanoseconds: 30_000_000_000)
                throw TimeoutError()
            }

            try await group.next()
            group.cancelAll()
        }

        let html = try await webView.evaluateJavaScript("document.documentElement.outerHTML") as? String ?? ""
        withExtendedLifetime(delegate) {
            #expect(html.contains("Test Content"))
            #expect(html.contains("Test Button"))
            #expect(html.contains("actionButtonClicked"))
        }
    }

    /// Verifies that setting page content without a button title omits the action button.
    @Test func testSetPageContentRendersHTMLWithoutButton() async throws {
        let webView = DocumentWebView()
        let delegate = NavigationDelegate()
        let cancellable = CancellableContinuation()
        
        delegate.onFinish = { _ in cancellable.resume() }
        delegate.onError = { error in cancellable.resume(throwing: error) }
        webView.navigationDelegate = delegate

        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                        cancellable.set(continuation)

                        DispatchQueue.main.async {
                            webView.setPageContent("<h1>Test Content</h1>", actionButtonTitle: nil)
                        }
                    }
                } onCancel: {
                    cancellable.resume(throwing: CancellationError())
                    DispatchQueue.main.async {
                        webView.stopLoading()
                    }
                }
            }

            group.addTask {
                try await Task.sleep(nanoseconds: 30_000_000_000)
                throw TimeoutError()
            }

            try await group.next()
            group.cancelAll()
        }

        let html = try await webView.evaluateJavaScript("document.documentElement.outerHTML") as? String ?? ""
        withExtendedLifetime(delegate) {
            #expect(html.contains("Test Content"))
            #expect(!html.contains("Test Button"))
            #expect(!html.contains("actionButtonClicked"))
        }
    }

    /// Verifies ephemeral non-persistent configuration and navigation policy allow/deny rules.
    @Test func testDocumentWebViewHardenedConfigurationAndNavigationPolicy() {
        let webView = DocumentWebView()
        #expect(!webView.configuration.websiteDataStore.isPersistent)
        #expect(!webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically)

        #expect(DocumentWebViewNavigationPolicy.navigationActionPolicy(for: URL(string: "about:blank")) == .allow)
        #expect(DocumentWebViewNavigationPolicy.navigationActionPolicy(for: URL(string: "https://onebusaway.org/faq")) == .allow)
        #expect(DocumentWebViewNavigationPolicy.navigationActionPolicy(for: URL(string: "javascript:alert(1)")) == .cancel)
        #expect(DocumentWebViewNavigationPolicy.navigationActionPolicy(for: URL(string: "file:///etc/passwd")) == .cancel)
        #expect(DocumentWebViewNavigationPolicy.navigationActionPolicy(for: URL(string: "data:text/html,<script>alert(1)</script>")) == .cancel)
        #expect(DocumentWebViewNavigationPolicy.navigationActionPolicy(for: URL(string: "https://onebusaway.org"), isMainFrame: false) == .cancel)
        #expect(DocumentWebViewNavigationPolicy.navigationActionPolicy(for: nil) == .cancel)
    }

    @Test func testHardenedConfigurationCopiesWithoutMutatingInput() {
        let input = WKWebViewConfiguration()
        input.websiteDataStore = .default()
        input.preferences.minimumFontSize = 14
        input.preferences.javaScriptCanOpenWindowsAutomatically = true

        let hardened = DocumentWebView.hardenedConfiguration(basedOn: input)

        #expect(hardened !== input)
        #expect(hardened.preferences !== input.preferences)
        #expect(hardened.preferences.minimumFontSize == 14)
        #expect(!hardened.websiteDataStore.isPersistent)
        #expect(!hardened.preferences.javaScriptCanOpenWindowsAutomatically)
        #expect(input.websiteDataStore.isPersistent)
        #expect(input.preferences.javaScriptCanOpenWindowsAutomatically)
    }

    private final class StubNavigationAction: WKNavigationAction {
        private let stubRequest: URLRequest
        private let stubNavigationType: WKNavigationType

        init(url: URL, navigationType: WKNavigationType) {
            self.stubRequest = URLRequest(url: url)
            self.stubNavigationType = navigationType
            super.init()
        }

        override var request: URLRequest { stubRequest }
        override var navigationType: WKNavigationType { stubNavigationType }
        override var targetFrame: WKFrameInfo? { nil }
    }

    @Test func testDocumentWebViewDelegateCancelsUnsafeNavigationsAndForwardsAllowedLinks() {
        let webView = DocumentWebView()
        #expect(webView.navigationDelegate === webView)

        var activatedURLs: [URL] = []
        webView.onLinkActivated = { activatedURLs.append($0) }

        func policyFor(urlString: String, navigationType: WKNavigationType) -> WKNavigationActionPolicy {
            var resolved: WKNavigationActionPolicy?
            let action = StubNavigationAction(url: URL(string: urlString)!, navigationType: navigationType)
            webView.webView(webView, decidePolicyFor: action) { policy in
                resolved = policy
            }
            return resolved ?? .allow
        }

        #expect(policyFor(urlString: "data:text/html,<script>alert(1)</script>", navigationType: .other) == .cancel)
        #expect(policyFor(urlString: "file:///etc/passwd", navigationType: .other) == .cancel)
        #expect(policyFor(urlString: "javascript:alert(1)", navigationType: .linkActivated) == .cancel)
        #expect(activatedURLs.isEmpty)

        #expect(policyFor(urlString: "https://onebusaway.org/faq", navigationType: .linkActivated) == .cancel)
        #expect(activatedURLs == [URL(string: "https://onebusaway.org/faq")!])

        webView.onLinkActivated = nil
        #expect(policyFor(urlString: "https://onebusaway.org/faq", navigationType: .linkActivated) == .allow)
    }

    @Test func testCreditViewerControllerKeepsDocumentWebViewAsNavigationDelegate() {
        let controller = CreditViewerController(title: "MIT", licenseText: "MIT License")
        controller.loadViewIfNeeded()

        let webView = controller.view.subviews.compactMap { $0 as? DocumentWebView }.first
        #expect(webView != nil)
        #expect(webView?.navigationDelegate === webView)
    }
}

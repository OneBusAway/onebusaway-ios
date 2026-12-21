//
//  CreditsViewController.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import UIKit
import WebKit
import OBAKitCore

/// One third-party dependency credit entry.
struct CreditEntry: Identifiable, Hashable {
    let title: String
    let licenseText: String

    var id: String { title }

    static func loadEntries(application: Application) -> [CreditEntry] {
        let creditsPath = Bundle.module.path(forResource: "OBAKit_Credits", ofType: "plist")!
        let dict = (try? Dictionary<String, Any>(plistPath: creditsPath)) ?? [:] // swiftlint:disable:this syntactic_sugar
        let merged = dict.merging(application.credits) { _, new in new }
        return merged.keys.localizedStandardSorted().compactMap { key in
            guard let text = merged[key] as? String else { return nil }
            return CreditEntry(title: key, licenseText: text)
        }
    }
}

/// Displays the app's third party credits.
class CreditsViewController: UIViewController, AppContext, OBAListViewDataSource {

    let listView = OBAListView()
    let application: Application

    private let entries: [CreditEntry]

    init(application: Application) {
        self.application = application
        self.entries = CreditEntry.loadEntries(application: application)

        super.init(nibName: nil, bundle: nil)

        title = OBALoc("credits_controller.title", value: "Credits", comment: "Title of the Credits controller")
    }

    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - UIViewController

    override func viewDidLoad() {
        super.viewDidLoad()

        view.backgroundColor = ThemeColors.shared.systemBackground

        view.addSubview(listView)
        listView.pinToSuperview(.edges)
        listView.obaDataSource = self
        listView.applyData()
    }

    // MARK: - Actions

    private func navigateTo(entry: CreditEntry) {
        let viewer = CreditViewerController(title: entry.title, licenseText: entry.licenseText)
        application.viewRouter.navigate(to: viewer, from: self)
    }

    func items(for listView: OBAListView) -> [OBAListViewSection] {
        let items = entries.map { entry in
            OBAListRowView.DefaultViewModel(title: entry.title, onSelectAction: { [weak self] _ in
                self?.navigateTo(entry: entry)
            })
        }

        return [OBAListViewSection(id: "credits", contents: items)]
    }
}

class CreditViewerController: UIViewController {
    private let licenseText: String
    private let webView = DocumentWebView()

    init(title: String, licenseText: String) {
        self.licenseText = licenseText
        super.init(nibName: nil, bundle: nil)

        self.title = title

        navigationItem.largeTitleDisplayMode = .never
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        webView.frame = view.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.isOpaque = false
        webView.backgroundColor = ThemeColors.shared.systemBackground
        view.addSubview(webView)

        // License text is plain text: escape it so `<name@example.com>` is not swallowed as a tag.
        let escaped = licenseText
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\n", with: "<br>")
        let mungedCredits = "<code>\(escaped)</code>"
        webView.setPageContent(mungedCredits)
    }

    required init?(coder aDecoder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

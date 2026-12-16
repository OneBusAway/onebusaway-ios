//
//  TransitAlertDetailViewController.swift
//  OBAKit
//
//  Created by Alan Chu on 10/31/20.
//

import OBAKitCore
import SafariServices
import UIKit

/// Renders a full page version of a `TransitAlertViewModel` using native UIKit
/// text controls for Dynamic Type, Dark Mode, and VoiceOver support.
///
/// Includes an optional "Learn More" button below the alert body when the
/// transit alert provides an `http` or `https` URL for `url(forLocale:)`.
class TransitAlertDetailViewController: UIViewController, UITextViewDelegate {
    private let locale: Locale
    let content: TransitAlertDetailContent
    var onClose: (() -> Void)?

    init(_ transitAlert: TransitAlertViewModel, locale: Locale = .current, onClose: (() -> Void)? = nil) {
        self.transitAlert = transitAlert
        self.locale = locale
        self.content = TransitAlertDetailContent(alert: transitAlert, locale: locale)
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)

        self.title = Strings.serviceAlert

        navigationItem.largeTitleDisplayMode = .never
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        view.backgroundColor = ThemeColors.shared.systemBackground

        if navigationItem.rightBarButtonItem == nil {
            navigationItem.rightBarButtonItem = UIBarButtonItem(customView: closeButton)
        }

        configureLayout()
        applyDynamicTypeAndAppearance()

        registerForTraitChanges(
            [UITraitPreferredContentSizeCategory.self, UITraitUserInterfaceStyle.self],
            action: #selector(applyDynamicTypeAndAppearance)
        )
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard isModalInPresentation else { return }
        self.navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(close))
    }

    // MARK: - Transit Alert

    private let transitAlert: TransitAlertViewModel

    /// Returns `true` when `url` has an `http` or `https` scheme (case-insensitive).
    /// Exposed as `internal` so tests can assert on scheme-gating directly.
    static func isValidAlertURL(_ url: URL) -> Bool {
        TransitAlertDetailContent.isValidAlertURL(url)
    }

    // MARK: - Native Views

    private lazy var scrollView: UIScrollView = {
        let scrollView = UIScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        return scrollView
    }()

    private lazy var contentStack: UIStackView = {
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 16
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 20, leading: 20, bottom: 24, trailing: 20)
        return stack
    }()

    private lazy var titleLabel: UILabel = {
        let label = UILabel.obaLabel(
            font: Self.titleFont(compatibleWith: traitCollection),
            textColor: .label
        )
        label.text = content.title
        label.accessibilityTraits.insert(.header)
        return label
    }()

    private lazy var bodyTextView: UITextView = {
        let textView = UITextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.isScrollEnabled = false
        textView.adjustsFontForContentSizeCategory = true
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.delegate = self
        return textView
    }()

    private lazy var learnMoreButton: UIButton? = {
        guard content.destinationURL != nil else { return nil }
        var config = UIButton.Configuration.filled()
        config.title = Strings.learnMore
        config.baseBackgroundColor = .accentColor
        config.baseForegroundColor = UIColor.accentColor.contrastingTextColor
        config.cornerStyle = .medium
        config.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16)
        let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
            self?.openDestinationURL()
        })
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        return button
    }()

    var testTitleLabel: UILabel { titleLabel }
    var testBodyTextView: UITextView { bodyTextView }
    var testLearnMoreButton: UIButton? { learnMoreButton }

    private func configureLayout() {
        view.addSubview(scrollView)
        scrollView.addSubview(contentStack)

        contentStack.addArrangedSubview(titleLabel)
        contentStack.addArrangedSubview(bodyTextView)
        if let learnMoreButton {
            contentStack.addArrangedSubview(learnMoreButton)
        }

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor)
        ])
    }

    @objc private func applyDynamicTypeAndAppearance() {
        titleLabel.font = Self.titleFont(compatibleWith: traitCollection)
        bodyTextView.attributedText = content.attributedBody(compatibleWith: traitCollection)
        bodyTextView.linkTextAttributes = [
            .foregroundColor: UIColor.accentColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue
        ]

        if let learnMoreButton, var config = learnMoreButton.configuration {
            let buttonFont = UIFont.preferredFont(forTextStyle: .headline, compatibleWith: traitCollection)
            config.baseBackgroundColor = .accentColor
            config.baseForegroundColor = UIColor.accentColor.contrastingTextColor
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var outgoing = incoming
                outgoing.font = buttonFont
                return outgoing
            }
            learnMoreButton.configuration = config
        }
    }

    private static func titleFont(compatibleWith traitCollection: UITraitCollection) -> UIFont {
        UIFont.preferredFont(forTextStyle: .title2, compatibleWith: traitCollection).bold
    }

    // MARK: - Link Handling

    @discardableResult
    func handleLinkTap(_ url: URL) -> Bool {
        guard Self.isValidAlertURL(url) else {
            return false
        }
        let safari = SFSafariViewController(url: url)
        present(safari, animated: true)
        return true
    }

    private func openDestinationURL() {
        guard let url = content.destinationURL else { return }
        handleLinkTap(url)
    }

    // MARK: - UITextViewDelegate

    func textView(
        _ textView: UITextView,
        primaryActionFor textItem: UITextItem,
        defaultAction: UIAction
    ) -> UIAction? {
        guard case .link(let url) = textItem.content else {
            return defaultAction
        }
        return UIAction { [weak self] _ in
            _ = self?.handleLinkTap(url)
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

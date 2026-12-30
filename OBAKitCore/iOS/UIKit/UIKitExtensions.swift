//
//  UIKit.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

#if os(iOS)

import UIKit
import UniformTypeIdentifiers
import MobileCoreServices

// MARK: - Scrollable

public protocol Scrollable where Self: UIViewController {
    var scrollView: UIScrollView { get }
}

// MARK: - UIAlertAction

public extension UIAlertAction {

    /// An alert action for cancelling an alert controller.
    class var cancelAction: UIAlertAction {
        return UIAlertAction(title: Strings.cancel, style: .cancel, handler: nil)
    }

    /// An alert action for dismissing an alert controller.
    class var dismissAction: UIAlertAction {
        return UIAlertAction(title: Strings.dismiss, style: .default, handler: nil)
    }
}

// MARK: - UIAlertController

public extension UIAlertController {

    /// Creates a `UIAlertController` designed to ask the user if they want to delete something or cancel.
    /// - Parameter title: The title of the controller.
    /// - Parameter handler: The closure called when the Delete button is pressed.
    ///
    /// - Note: No callback is invoked when the Cancel button is pressed.
    class func deletionAlert(title: String, handler: @escaping ((UIAlertAction) -> Void)) -> UIAlertController {
        let controller = UIAlertController(title: title, message: nil, preferredStyle: .alert)

        controller.addAction(UIAlertAction.cancelAction)
        controller.addAction(UIAlertAction(title: Strings.delete, style: .destructive, handler: handler))

        return controller
    }

    /// Convenience method for adding a `UIAlertAction` to the receiver.
    /// - Parameter title: The action title.
    /// - Parameter style: The style of the action.
    /// - Parameter handler: The callback for when the action is invoked by the user.
    func addAction(title: String, style: UIAlertAction.Style = .default, handler: ((UIAlertAction) -> Void)?) {
        addAction(UIAlertAction(title: title, style: style, handler: handler))
    }
}

// MARK: - UIBarButtonItem

public extension UIBarButtonItem {

    /// Convenience property for creating a `flexibleSpace`-type bar button item.
    class var flexibleSpace: UIBarButtonItem {
        return UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil)
    }

    /// A generic 'Back' button to use in cases where your view controller's title is too long.
    class var backButton: UIBarButtonItem {
        return UIBarButtonItem(title: Strings.back, style: .plain, target: nil, action: nil)
    }
}

// MARK: - UIColor

// Hex <-> UIColor conversion lives in the portable half of the module, in
// UIColor+Hex.swift.
public extension UIColor {

    /// Returns the accent color defined in the app's xcasset bundle. Make sure this is set, or calling it will crash the app!
    static var accentColor: UIColor {
        return UIColor(named: "AccentColor")!
    }

    /// Initializes a `UIColor` using `0-255` range `Int` values.
    /// - Parameter r: Red, `0-255`.
    /// - Parameter g: Green, `0-255`.
    /// - Parameter b: Blue, `0-255`.
    /// - Parameter a: Alpha, `0.0-1.0`. Default is `1.0`.
    convenience init(r: Int, g: Int, b: Int, a: CGFloat = 1.0) {
        self.init(red: CGFloat(r) / 255.0, green: CGFloat(g) / 255.0, blue: CGFloat(b) / 255.0, alpha: a)
    }

    // MARK: - Luminance

    /// Returns a dark text color if the receiver is light, and light if the receiver is dark.
    var contrastingTextColor: UIColor {
        if isLightColor {
            return UIColor.darkText
        }
        else {
            return UIColor.lightText
        }
    }

    /// Determine if the receiver is a 'light' or 'dark' color.
    var isLightColor: Bool {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0

        self.getRed(&red, green: &green, blue: &blue, alpha: &alpha)

        // Calculating the Perceived Luminance
        let luminance = 0.299 * red + 0.587 * green + 0.114 * blue
        return luminance > 0.5
    }

    /// Lightens the receiver by the specified percent.'
    /// - Parameter percentage: The percent by which to lighten the receiver. Defaults to 25%.
    /// - Returns: The lightened color.
    func lighten(by percentage: CGFloat = 0.25) -> UIColor {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0

        guard getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
            return self
        }

        return UIColor(
            red: min(red + percentage, 1.0),
            green: min(green + percentage, 1.0),
            blue: min(blue + percentage, 1.0),
            alpha: alpha
        )
    }

    /// The receiver, darkened over a light `background` or lightened over a dark
    /// one, in small steps until it reaches `minimumRatio` against it. Unchanged
    /// when it already does. Mixing toward black or white keeps the hue, so a
    /// brand colour stays recognisably itself.
    func adjusted(toContrast minimumRatio: CGFloat, against background: UIColor) -> UIColor {
        guard wcagContrastRatio(against: background) < minimumRatio else { return self }
        let target: UIColor = background.wcagRelativeLuminance > 0.18 ? .black : .white
        var candidate = self
        for step in 1...20 {
            candidate = blended(with: target, amount: CGFloat(step) / 20)
            if candidate.wcagContrastRatio(against: background) >= minimumRatio { break }
        }
        return candidate
    }

    /// Linear blend toward `other` in RGB space; `amount` is clamped to 0...1.
    func blended(with other: UIColor, amount: CGFloat) -> UIColor {
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        other.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        let t = max(0, min(1, amount))
        return UIColor(
            red: r1 + (r2 - r1) * t,
            green: g1 + (g2 - g1) * t,
            blue: b1 + (b2 - b1) * t,
            alpha: a1)
    }
}

// MARK: - UICollectionView

public extension UICollectionView {

    /// A sorted list of all visible collection view cells.
    var sortedVisibleCells: [UICollectionViewCell] {
        indexPathsForVisibleItems.sorted().compactMap { path in
            return cellForItem(at: path)
        }
    }
}

// MARK: - UIDevice

public extension UIDevice {

    /// Returns the device's model identifier. e.g. an iPhone XS is `iPhone11,2`.
    ///
    /// - Note: derived from [https://stackoverflow.com/questions/11197509/how-to-get-device-make-and-model-on-ios/11197770#11197770](https://stackoverflow.com/questions/11197509/how-to-get-device-make-and-model-on-ios/11197770#11197770)
    var modelName: String {
        var systemInfo = utsname()
        uname(&systemInfo)
        let machineMirror = Mirror(reflecting: systemInfo.machine)
        let identifier = machineMirror.children.reduce("") { identifier, element in
            guard let value = element.value as? Int8, value != 0 else { return identifier }
            return identifier + String(UnicodeScalar(UInt8(value)))
        }
        return identifier
    }
}

// MARK: - UIEdgeInsets

public extension UIEdgeInsets {

    /// Provides a way to bridge between libraries that use the deprecated `UIEdgeInsets` struct and `NSDirectionalEdgeInsets`.
    ///
    /// - Parameter directionalInsets: Edge insets
    init(directionalInsets: NSDirectionalEdgeInsets) {
        self.init(top: directionalInsets.top, left: directionalInsets.leading, bottom: directionalInsets.bottom, right: directionalInsets.trailing)
    }
}

// MARK: - UIFont

// Adapted from https://spin.atomicobject.com/2018/02/02/swift-scaled-font-bold-italic/

public extension UIFont {
    /// Returns a new font based upon the receiver with the specified traits added.
    /// - Parameter traits: The traits to add to `self`.
    func withTraits(traits: UIFontDescriptor.SymbolicTraits) -> UIFont {
        guard let descriptor = fontDescriptor.withSymbolicTraits(traits) else {
            return self
        }
        return UIFont(descriptor: descriptor, size: 0) // size 0 means keep the size as-is.
    }

    /// Returns a bold version of `self`.
    var bold: UIFont {
        return withTraits(traits: .traitBold)
    }

    /// Returns an italic version of `self`.
    var italic: UIFont {
        return withTraits(traits: .traitItalic)
    }
}

// MARK: - UIImage

// Adapted from https://gist.github.com/lynfogeek/4b6ce0117fb0acdabe229f6d8759a139
public extension UIImage {

    private var hasDrawableSize: Bool {
        size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0
    }

    /// Draws `image` onto `baseImage` at `point`.
    /// - Parameter image: The top image.
    /// - Parameter baseImage: The base image. Determines the size of the returned image.
    /// - Parameter point: The point at which to draw `image`.
    static func draw(image: UIImage, onto baseImage: UIImage, at point: CGPoint) -> UIImage {
        guard baseImage.hasDrawableSize else {
            return baseImage
        }

        UIGraphicsBeginImageContextWithOptions(baseImage.size, true, baseImage.scale)
        defer { UIGraphicsEndImageContext() }

        baseImage.draw(at: .zero)
        image.draw(at: point)

        return UIGraphicsGetImageFromCurrentImageContext() ?? baseImage
    }

    /// Darkens the image by 50%.
    ///
    /// Adapted from https://gist.github.com/mxcl/61c2b95f85dcfe4a058d25a9047e72e6
    func darkened() -> UIImage {
        guard hasDrawableSize else {
            return self
        }

        UIGraphicsBeginImageContextWithOptions(size, false, 0)
        defer { UIGraphicsEndImageContext() }

        guard let ctx = UIGraphicsGetCurrentContext(), let cgImage = cgImage else {
            return self
        }

        // flip the image, or result appears flipped
        ctx.scaleBy(x: 1.0, y: -1.0)
        ctx.translateBy(x: 0, y: -size.height)

        let rect = CGRect(origin: .zero, size: size)
        ctx.draw(cgImage, in: rect)
        UIColor(white: 0, alpha: 0.5).setFill()
        ctx.fill(rect)

        return UIGraphicsGetImageFromCurrentImageContext() ?? self
    }

    /// Colorize the image with the given tint color.
    /// - Parameter color: The tint color.
    func tinted(color: UIColor, alpha: CGFloat = 1.0) -> UIImage {
        guard hasDrawableSize else {
            return self
        }

        UIGraphicsBeginImageContextWithOptions(size, false, 0)
        defer { UIGraphicsEndImageContext() }

        color.setFill()

        let bounds = CGRect(origin: .zero, size: size)
        UIRectFill(bounds)
        draw(in: bounds, blendMode: .destinationIn, alpha: alpha)

        return UIGraphicsGetImageFromCurrentImageContext() ?? self
    }
}

// MARK: - UILabel

public extension UILabel {

    /// Resizes the label's height to fit its text, or—if it doesn't have text—a representative sample.
    func resizeHeightToFit() {
        let labelText: NSString

        if let text = self.text, text.count > 0 {
            labelText = text as NSString
        }
        else {
            labelText = "MWjy"
        }

        var attributes = [NSAttributedString.Key: Any]()
        attributes[NSAttributedString.Key.font] = font

        let rect = labelText.boundingRect(with: CGSize(width: frame.width, height: CGFloat.greatestFiniteMagnitude), options: [.usesLineFragmentOrigin], attributes: attributes, context: nil)

        frame.size.height = rect.height
    }

    /// Creates a new autolayout `UILabel` that attempts to maintain full visibility. This means it will adjust
    /// its font size, font scale, then font tightening to maintain visibility. It also adapts to the user's content
    /// size setting, provided you specify a valid `UIFont`.
    /// - parameter font: The font to set for this label. It is recommended that you use
    ///     `.preferredFont` so it will adjust for content size. The default is `.preferredFont(forTextStyle: .body)`.
    /// - parameter textColor: The text color to set. The default is `.label`.
    /// - parameter numberOfLines: The number of lines to set for this label. The default is `0`.
    /// - parameter minimumScaleFactor: The smallest multiplier for the current font size that
    ///     yields an acceptable font size to use when displaying the label’s text. The default is `1`, which means the font won't scale by default.
    class func obaLabel(font: UIFont = .preferredFont(forTextStyle: .body),
                        textColor: UIColor = ThemeColors.shared.label,
                        numberOfLines: Int = 0,
                        minimumScaleFactor: CGFloat = 1) -> Self {
        let label = Self.autolayoutNew()
        label.font = font
        label.textColor = textColor
        label.numberOfLines = numberOfLines
        label.minimumScaleFactor = minimumScaleFactor
        label.allowsDefaultTighteningForTruncation = true
        label.adjustsFontForContentSizeCategory = true
        label.adjustsFontSizeToFitWidth = true
        return label
    }
}

// MARK: - UILayoutPriority

extension UILayoutPriority {
    static func + (lhs: UILayoutPriority, rhs: Float) -> UILayoutPriority {
        return UILayoutPriority(lhs.rawValue + rhs)
    }

    static func - (lhs: UILayoutPriority, rhs: Float) -> UILayoutPriority {
        return UILayoutPriority(lhs.rawValue - rhs)
    }
}

// MARK: - UIPasteboard

public extension UIPasteboard {
    /// A convenience method for setting the pasteboard to an attributed string as RTF data.
    /// - Parameter attributedString: The attributed string to which the pasteboard will be set.
    /// - Note: adapted from [https://stackoverflow.com/a/21911997/136839](https://stackoverflow.com/a/21911997/136839)
    func set(attributedString: NSAttributedString?) {
        guard
            let attributedString = attributedString,
            let rtfData = try? attributedString.data(
                from: NSRange(location: 0, length: attributedString.length),
                documentAttributes: [NSAttributedString.DocumentAttributeKey.documentType: NSAttributedString.DocumentType.rtf]),
            let rtfString = NSString(data: rtfData, encoding: String.Encoding.utf8.rawValue)
        else { return }

        items = [[UTType.rtf.identifier: rtfString, UTType.plainText.identifier: attributedString.string]]
    }
}

// MARK: - UIStackView

public extension UIStackView {
    /// Creates a horizontal axis stack view
    ///
    /// - Parameter views: The arranged subviews
    /// - Returns: The horizontal stack view.
    class func horizontalStack(arrangedSubviews views: [UIView]) -> UIStackView {
        return stack(axis: .horizontal, arrangedSubviews: views)
    }

    /// Creates a vertical axis stack view
    ///
    /// - Parameter views: The arranged subviews
    /// - Returns: The vertical stack view.
    class func verticalStack(arrangedSubviews views: [UIView]) -> UIStackView {
        return stack(axis: .vertical, arrangedSubviews: views)
    }

    /// Creates a stack view with the specified parameters.
    ///
    /// - Parameter axis: This property determines the orientation of the arranged views. Assigning the `.vertical` value creates a column of views. Assigning the `.horizontal` value creates a row. The default value is `.horizontal`.
    /// - Parameter distribution: This property determines how the stack view lays out its arranged views along its axis. The default value is `.fill`. For a list of possible values, see `UIStackView.Distribution`.
    /// - Parameter alignment: This property determines how the stack view lays out its arranged views perpendicularly to its axis. The default value is `.fill`. For a list of possible values, see `UIStackView.Alignment`.
    /// - Parameter views: The arranged subviews
    /// - Returns: The stack view configured with the specified parameters.
    class func stack(axis: NSLayoutConstraint.Axis = .horizontal,
                     distribution: UIStackView.Distribution = .fill,
                     alignment: UIStackView.Alignment = .fill,
                     arrangedSubviews views: [UIView]) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: views)
        stack.axis = axis
        stack.distribution = distribution
        stack.alignment = alignment
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }
}

// MARK: - UIView

public extension UIView {
    /// Helper method that makes it easier to call `setContentHuggingPriority` for both of the receiver's axes.
    /// - Parameters:
    ///   - horizontal: The horizontal content hugging priority. Pass in `nil` to leave it at its default.
    ///   - vertical: The vertical content hugging priority. Pass in `nil` to leave it at its default.
    func setHugging(horizontal: UILayoutPriority? = nil, vertical: UILayoutPriority? = nil) {
        if let horizontal = horizontal {
            setContentHuggingPriority(horizontal, for: .horizontal)
        }

        if let vertical = vertical {
            setContentHuggingPriority(vertical, for: .vertical)
        }
    }

    /// Helper method that makes it easier to call `setContentCompressionResistancePriority` for both of the receiver's axes.
    /// - Parameters:
    ///   - horizontal: The horizontal content compression resistance priority. Pass in `nil` to leave it at its default.
    ///   - vertical: The vertical content compression resistance priority. Pass in `nil` to leave it at its default.
    func setCompressionResistance(horizontal: UILayoutPriority? = nil, vertical: UILayoutPriority? = nil) {
        if let horizontal = horizontal {
            setContentCompressionResistancePriority(horizontal, for: .horizontal)
        }

        if let vertical = vertical {
            setContentCompressionResistancePriority(vertical, for: .vertical)
        }
    }
}

// MARK: - UIViewController

public extension UIViewController {

    /// Returns the containing bundle for `self`. In a framework, this will not be `Bundle.main`.
    var bundle: Bundle {
        Bundle(for: type(of: self))
    }

    /// Use this to tell if the view controller has made it through `viewDidLoad()` and is currently on-screen.
    ///
    /// `true` if `isViewLoaded` is `true` and `view.window != nil`. `false` otherwise.
    var isLoadedAndOnScreen: Bool {
        isViewLoaded && view.window != nil
    }

    /// The controller at the end of this one's presentation chain, or `self` when nothing is presented.
    ///
    /// Present from here when something above `self` may already be presenting. UIKit refuses
    /// `present(_:)` on a controller whose chain already holds a `presentedViewController`, and a
    /// SwiftUI sheet raised from a hosted child is realised on the root — so `self` can be blocked
    /// by a presentation it never made, and the refusal is only ever a console line.
    ///
    /// `presentedViewController` reports what this controller *or its nearest ancestor* presented,
    /// so this resolves correctly from a controller embedded in a tab or navigation stack as well
    /// as from a root.
    ///
    /// See: https://github.com/OneBusAway/onebusaway-ios/issues/1441
    var topmostPresentedController: UIViewController {
        var top: UIViewController = self
        while let next = top.presentedViewController {
            top = next
        }
        return top
    }
}

// MARK: - UIViewController/Child Controller Containment

public extension UIViewController {

    /// Remove the child controller from `self`.
    ///
    /// - Parameter controller: The child controller to remove.
    func removeChildController(_ controller: UIViewController) {
        controller.willMove(toParent: nil)
        controller.view.removeFromSuperview()
        controller.removeFromParent()
    }

    /// Prepare a view controller to be added to `self` as a child controller.
    ///
    /// - Note: This method requires you to manually set `controller.view`'s frame, add it to a parent view, and call `didMove()`.
    ///
    /// - Parameters:
    ///   - controller: The child controller
    ///   - config: A block that allows you to prepare your controller's view: insert it into a parent view, set its frame.
    func prepareChildController(_ controller: UIViewController, block: VoidBlock) {
        controller.willMove(toParent: self)
        addChild(controller)
        block()
        controller.didMove(toParent: self)
    }

    /// Preferred to `addChild`. Adds the view controller to `self` as a child controller.
    ///
    /// - Parameters:
    ///   - controller: The child controller.
    ///   - view: Optional. The parent view for `controller.view`. Defaults to `self.view` if left unspecified.
    func addChildController(_ controller: UIViewController, to view: UIView? = nil) {
        let parentView: UIView = view ?? self.view

        prepareChildController(controller) {
            controller.view.frame = parentView.bounds
            parentView.addSubview(controller.view)
        }
    }
}

// MARK: - UIWindow

public extension UIWindow {

    /// Retrieve the top-most view controller in the receiver.
    ///
    /// - Note: Derived from [Stack Overflow](https://stackoverflow.com/a/16443826).
    var topViewController: UIViewController? {
        var top = rootViewController
        while true {
            if let presented = top?.presentedViewController {
                top = presented
            }
            else if let nav = top as? UINavigationController {
                top = nav.visibleViewController
            }
            else if let tab = top as? UITabBarController {
                top = tab.selectedViewController
            }
            else {
                break
            }
        }
        return top
    }
}

#endif // os(iOS)

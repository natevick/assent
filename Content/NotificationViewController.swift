import UIKit
import UserNotifications
import UserNotificationsUI

final class NotificationViewController: UIViewController, UNNotificationContentExtension {
    private static let tallest: CGFloat = 380
    private static let shareOfScreen: CGFloat = 0.45
    private static let restMinimum: CGFloat = 80

    private let more = UILabel()
    private let head = CardSection()
    private let rest = CardSection()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let line = UIView()
        line.backgroundColor = .separator
        more.text = "Scroll to read the whole command and its credentials"
        more.font = .preferredFont(forTextStyle: .footnote)
        more.textColor = .systemOrange
        more.textAlignment = .center
        more.numberOfLines = 0
        more.isHidden = true
        more.accessibilityIdentifier = "cardMore"
        for part in [head, more, line, rest] {
            part.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(part)
            part.leadingAnchor.constraint(equalTo: view.leadingAnchor).isActive = true
            part.trailingAnchor.constraint(equalTo: view.trailingAnchor).isActive = true
        }
        let natural = head.heightAnchor.constraint(equalTo: head.contentLayoutGuide.heightAnchor)
        natural.priority = .defaultLow
        NSLayoutConstraint.activate([
            head.topAnchor.constraint(equalTo: view.topAnchor),
            natural,
            more.topAnchor.constraint(equalTo: head.bottomAnchor),
            line.topAnchor.constraint(equalTo: more.bottomAnchor),
            line.heightAnchor.constraint(equalToConstant: 1),
            rest.topAnchor.constraint(equalTo: line.bottomAnchor),
            rest.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            rest.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.restMinimum),
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let hidden = head.height(for: view.bounds.width) <= head.bounds.height + 1
        if more.isHidden != hidden {
            more.isHidden = hidden
            if !hidden { head.flashScrollIndicators() }
        }
    }

    func didReceive(_ notification: UNNotification) {
        let content = notification.request.content
        head.clear()
        rest.clear()
        if let card = NotificationCard.decode(content.userInfo) {
            fill(card)
        } else {
            head.text(content.title, font: .preferredFont(forTextStyle: .headline))
            rest.text(content.body, font: .preferredFont(forTextStyle: .body))
        }
        let width = view.bounds.width > 0 ? view.bounds.width : 360
        let screen = view.window?.windowScene?.screen.bounds.height ?? 800
        let wanted = head.height(for: width) + rest.height(for: width) + 1
        preferredContentSize = CGSize(width: width, height: min(wanted, Self.tallest, screen * Self.shareOfScreen))
    }

    private func fill(_ card: NotificationCard) {
        head.text(card.root ? "ROOT #\(card.id)" : "#\(card.id) \(card.kind)", font: .preferredFont(forTextStyle: .headline),
                  color: card.root ? .systemRed : .label)
        head.text(card.command, font: .mono(.body), identifier: "cardCommand")
        head.field("Credentials", card.creds.isEmpty ? "none" : card.creds.joined(separator: "\n"))
        head.field("AWS", card.aws)
        rest.field("1Password", card.profile)
        rest.field("Context", card.context)
        rest.field("Details", card.details)
        rest.field("Directory", card.cwd)
        rest.field("Session, checked by the broker", card.sessionCheck)
        rest.field("Reason (claimed)", card.reason)
        rest.field("Session name (claimed)", card.sessionName)
        rest.field("Claims to be (claimed)", card.claims)
        rest.field("Pane (claimed)", card.pane)
        if !card.quickOff.isEmpty {
            rest.text("Open the app to approve: \(card.quickOff)", font: .preferredFont(forTextStyle: .body), color: .systemOrange)
        }
        rest.field("Session output (claimed)", card.tail ?? "")
    }
}

final class CardSection: UIScrollView {
    private static let margin: CGFloat = 16
    private let stack = UIStackView()

    init() {
        super.init(frame: .zero)
        contentInsetAdjustmentBehavior = .never
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentLayoutGuide.topAnchor, constant: Self.margin),
            stack.bottomAnchor.constraint(equalTo: contentLayoutGuide.bottomAnchor, constant: -Self.margin),
            stack.leadingAnchor.constraint(equalTo: contentLayoutGuide.leadingAnchor, constant: Self.margin),
            stack.trailingAnchor.constraint(equalTo: contentLayoutGuide.trailingAnchor, constant: -Self.margin),
            stack.widthAnchor.constraint(equalTo: frameLayoutGuide.widthAnchor, constant: -2 * Self.margin),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func clear() {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        contentOffset = .zero
    }

    func height(for width: CGFloat) -> CGFloat {
        stack.systemLayoutSizeFitting(CGSize(width: width - 2 * Self.margin, height: UIView.layoutFittingCompressedSize.height),
                                      withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height + 2 * Self.margin
    }

    func text(_ value: String, font: UIFont, color: UIColor = .label, identifier: String? = nil) {
        stack.addArrangedSubview(label(value, font, color, identifier))
    }

    func field(_ name: String, _ value: String) {
        guard !value.isEmpty else { return }
        let pair = UIStackView(arrangedSubviews: [label(name, .preferredFont(forTextStyle: .caption1), .secondaryLabel, nil),
                                                  label(value, .mono(.callout), .label, nil)])
        pair.axis = .vertical
        stack.addArrangedSubview(pair)
    }

    private func label(_ value: String, _ font: UIFont, _ color: UIColor, _ identifier: String?) -> UILabel {
        let made = UILabel()
        made.text = value
        made.font = font
        made.textColor = color
        made.numberOfLines = 0
        made.setContentCompressionResistancePriority(.required, for: .vertical)
        made.lineBreakMode = .byCharWrapping
        made.adjustsFontForContentSizeCategory = true
        made.accessibilityIdentifier = identifier
        return made
    }
}

extension UIFont {
    static func mono(_ style: TextStyle) -> UIFont {
        let size = UIFontDescriptor.preferredFontDescriptor(withTextStyle: style, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)).pointSize
        return UIFontMetrics(forTextStyle: style).scaledFont(for: .monospacedSystemFont(ofSize: size, weight: .regular))
    }
}

import RFBKit
import UIKit

/// Invisible responder that brings up the iOS keyboard and forwards what is typed.
final class KeyInputView: UIView, UIKeyInput {
    var onText: ((String) -> Void)?
    var onBackspace: (() -> Void)?
    /// Hardware key presses. Return true when handled, so UIKit does not also insert text.
    var onPresses: ((Set<UIPress>, _ isDown: Bool) -> Bool)?
    var onResign: (() -> Void)?
    var accessory: UIView?
    /// UIKit restores focus to any view that accepts it, for example after a menu closes.
    /// Only accept it when the user asked for the keyboard.
    var wantsKeyboard = false

    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var inlinePredictionType: UITextInlinePredictionType = .no
    var keyboardType: UIKeyboardType = .default
    var keyboardAppearance: UIKeyboardAppearance = .dark
    var returnKeyType: UIReturnKeyType = .default

    override var canBecomeFirstResponder: Bool { wantsKeyboard }
    override var inputAccessoryView: UIView? { accessory }

    @discardableResult
    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            onResign?()
        }
        return resigned
    }

    var hasText: Bool { true }

    func insertText(_ text: String) {
        onText?(text)
    }

    func deleteBackward() {
        onBackspace?()
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if onPresses?(presses, true) != true {
            super.pressesBegan(presses, with: event)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if onPresses?(presses, false) != true {
            super.pressesEnded(presses, with: event)
        }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if onPresses?(presses, false) != true {
            super.pressesCancelled(presses, with: event)
        }
    }
}

/// Keys a phone keyboard lacks, shown above it: modifiers, Esc, Tab, arrows and F1 to F12.
final class ExtraKeysBar: UIInputView {
    var onKey: ((UInt32) -> Void)?
    var onModifier: ((ModifierKey) -> Void)?
    var onDismiss: (() -> Void)?

    private var modifierButtons: [ModifierKey: UIButton] = [:]

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 56), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        backgroundColor = .clear
        build()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: 56)
    }

    func setLatched(_ latched: Set<ModifierKey>) {
        for (modifier, button) in modifierButtons {
            let isOn = latched.contains(modifier)
            button.configuration = Self.configuration(prominent: isOn)
            button.configuration?.attributedTitle = Self.title(Self.symbol(for: modifier))
            button.accessibilityTraits = isOn ? [.button, .selected] : .button
        }
    }

    private func build() {
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = true
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 8
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        let dismiss = makeButton(image: "keyboard.chevron.compact.down", label: String(localized: "Hide Keyboard")) { [weak self] in
            self?.onDismiss?()
        }
        dismiss.translatesAutoresizingMaskIntoConstraints = false
        addSubview(dismiss)
        addSubview(scroll)

        for modifier in [ModifierKey.control, .option, .command, .shift] {
            let button = makeButton(title: Self.symbol(for: modifier), label: Self.accessibilityName(for: modifier)) { [weak self] in
                self?.onModifier?(modifier)
            }
            modifierButtons[modifier] = button
            stack.addArrangedSubview(button)
        }
        stack.addArrangedSubview(makeButton(title: "esc", label: String(localized: "Escape")) { [weak self] in self?.onKey?(KeySym.escape) })
        stack.addArrangedSubview(makeButton(title: "tab", label: String(localized: "Tab")) { [weak self] in self?.onKey?(KeySym.tab) })
        let arrows: [(String, UInt32, String)] = [
            ("arrow.left", KeySym.left, String(localized: "Left Arrow")),
            ("arrow.up", KeySym.up, String(localized: "Up Arrow")),
            ("arrow.down", KeySym.down, String(localized: "Down Arrow")),
            ("arrow.right", KeySym.right, String(localized: "Right Arrow")),
        ]
        for (symbol, keysym, label) in arrows {
            stack.addArrangedSubview(makeButton(image: symbol, label: label) { [weak self] in self?.onKey?(keysym) })
        }
        stack.addArrangedSubview(makeButton(image: "delete.right", label: String(localized: "Forward Delete")) { [weak self] in self?.onKey?(KeySym.delete) })
        let navigation: [(String, UInt32)] = [("home", KeySym.home), ("end", KeySym.end), ("pgup", KeySym.pageUp), ("pgdn", KeySym.pageDown)]
        for (title, keysym) in navigation {
            stack.addArrangedSubview(makeButton(title: title, label: title) { [weak self] in self?.onKey?(keysym) })
        }
        for number in 1...12 {
            stack.addArrangedSubview(makeButton(title: "F\(number)", label: "F\(number)") { [weak self] in
                self?.onKey?(KeySym.function(number))
            })
        }

        NSLayoutConstraint.activate([
            dismiss.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 10),
            dismiss.centerYAnchor.constraint(equalTo: centerYAnchor),
            scroll.leadingAnchor.constraint(equalTo: dismiss.trailingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -10),
            stack.centerYAnchor.constraint(equalTo: scroll.frameLayoutGuide.centerYAnchor),
            stack.heightAnchor.constraint(equalToConstant: 40),
        ])
    }

    private func makeButton(title: String? = nil, image: String? = nil, label: String, action: @escaping () -> Void) -> UIButton {
        var configuration = Self.configuration(prominent: false)
        if let title {
            configuration.attributedTitle = Self.title(title)
        }
        if let image {
            configuration.image = UIImage(systemName: image, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium))
        }
        let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in
            UIDevice.current.playInputClick()
            action()
        })
        button.accessibilityLabel = label
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.heightAnchor.constraint(equalToConstant: 40).isActive = true
        return button
    }

    private static func configuration(prominent: Bool) -> UIButton.Configuration {
        var configuration: UIButton.Configuration = prominent ? .prominentGlass() : .glass()
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
        configuration.cornerStyle = .capsule
        return configuration
    }

    private static func title(_ text: String) -> AttributedString {
        var title = AttributedString(text)
        title.font = UIFont.systemFont(ofSize: 15, weight: .medium)
        return title
    }

    private static func symbol(for modifier: ModifierKey) -> String {
        switch modifier {
        case .control: "⌃"
        case .option: "⌥"
        case .command: "⌘"
        case .shift: "⇧"
        }
    }

    private static func accessibilityName(for modifier: ModifierKey) -> String {
        switch modifier {
        case .control: String(localized: "Control")
        case .option: String(localized: "Option")
        case .command: String(localized: "Command")
        case .shift: String(localized: "Shift")
        }
    }
}

/// Maps hardware keyboard keys to X11 keysyms.
enum HardwareKeyMap {
    static func keysym(for key: UIKey, flavor: ServerFlavor) -> UInt32? {
        switch key.keyCode {
        case .keyboardLeftShift: return KeySym.shiftLeft
        case .keyboardRightShift: return KeySym.shiftRight
        case .keyboardLeftControl: return KeySym.controlLeft
        case .keyboardRightControl: return KeySym.controlRight
        case .keyboardLeftAlt: return ModifierKey.option.keysym(for: flavor)
        case .keyboardRightAlt: return ModifierKey.option.keysym(for: flavor, right: true)
        case .keyboardLeftGUI: return ModifierKey.command.keysym(for: flavor)
        case .keyboardRightGUI: return ModifierKey.command.keysym(for: flavor, right: true)
        case .keyboardCapsLock: return KeySym.capsLock
        case .keyboardReturnOrEnter, .keypadEnter: return KeySym.returnKey
        case .keyboardEscape: return KeySym.escape
        case .keyboardDeleteOrBackspace: return KeySym.backspace
        case .keyboardDeleteForward: return KeySym.delete
        case .keyboardTab: return KeySym.tab
        case .keyboardSpacebar: return KeySym.space
        case .keyboardLeftArrow: return KeySym.left
        case .keyboardRightArrow: return KeySym.right
        case .keyboardUpArrow: return KeySym.up
        case .keyboardDownArrow: return KeySym.down
        case .keyboardHome: return KeySym.home
        case .keyboardEnd: return KeySym.end
        case .keyboardPageUp: return KeySym.pageUp
        case .keyboardPageDown: return KeySym.pageDown
        case .keyboardInsert: return KeySym.insert
        default:
            let raw = key.keyCode.rawValue
            if (UIKeyboardHIDUsage.keyboardF1.rawValue...UIKeyboardHIDUsage.keyboardF12.rawValue).contains(raw) {
                return KeySym.function(raw - UIKeyboardHIDUsage.keyboardF1.rawValue + 1)
            }
            // With Command, Control or Option held, send the plain key and let the server combine them.
            let shortcutModifiers: UIKeyModifierFlags = [.command, .control, .alternate]
            let text = key.modifierFlags.isDisjoint(with: shortcutModifiers) ? key.characters : key.charactersIgnoringModifiers
            return text.unicodeScalars.first.map(KeySym.forCharacter)
        }
    }
}

import PinyinCore
import UIKit

/// How a translation sounds and the languages it can go to, in the place of the keys: the language
/// chip on the bar opens it, and a tap picks one and closes it.
final class LanguagePanelView: UIView {
    var onPick: ((TranslateLanguage) -> Void)?

    var onStyle: ((TranslateStyle) -> Void)?

    private let styleTitle = UILabel()
    private var styleButtons: [UIButton] = []
    private let title = UILabel()
    private var buttons: [UIButton] = []
    /// A phone on its side has the width for more, and little height for rows.
    private var columns: Int { bounds.width > 600 ? 7 : 4 }
    private static let inset: CGFloat = 8
    private static let gap: CGFloat = 6
    private static let titleHeight: CGFloat = 24
    private static let styleTitleWidth: CGFloat = 36

    override init(frame: CGRect) {
        super.init(frame: frame)
        for (label, text) in [(styleTitle, "风格"), (title, "翻译成")] {
            label.text = text
            label.font = .systemFont(ofSize: 13)
            label.textColor = .secondaryLabel
            addSubview(label)
        }
        for (index, style) in TranslateStyle.allCases.enumerated() {
            let button = UIButton(type: .system)
            button.tag = index
            button.setTitle(style.chineseName, for: .normal)
            button.accessibilityLabel = "翻译风格，\(style.chineseName)"
            button.layer.cornerRadius = 8
            button.addTarget(self, action: #selector(styleTapped), for: .touchUpInside)
            styleButtons.append(button)
            addSubview(button)
        }
        for (index, language) in TranslateLanguage.all.enumerated() {
            let button = UIButton(type: .system)
            button.tag = index
            button.setTitle(language.chineseName, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 16)
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.titleLabel?.minimumScaleFactor = 0.8
            button.layer.cornerRadius = 8
            button.addTarget(self, action: #selector(tapped), for: .touchUpInside)
            buttons.append(button)
            addSubview(button)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("no storyboards") }

    /// Marks [selected] and [style] as the ones in use.
    func show(selected: TranslateLanguage, style: TranslateStyle) {
        for (button, language) in zip(buttons, TranslateLanguage.all) { mark(button, language == selected) }
        for (button, each) in zip(styleButtons, TranslateStyle.allCases) { mark(button, each == style) }
    }

    private func mark(_ button: UIButton, _ picked: Bool) {
        button.backgroundColor = picked ? Palette.solid : KeyboardKeysView.letterKey
        button.setTitleColor(picked ? Palette.onSolid : .label, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 16, weight: picked ? .semibold : .regular)
        button.accessibilityTraits = picked ? [.button, .selected] : .button
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset = Self.inset, gap = Self.gap, columns = columns
        let rows = (buttons.count + columns - 1) / columns
        let width = (bounds.width - 2 * inset - CGFloat(columns - 1) * gap) / CGFloat(columns)
        // One more row than the languages have, for the styles.
        let height = min(46, (bounds.height - gap - Self.titleHeight - inset - CGFloat(rows - 1) * gap) / CGFloat(rows + 1))
        styleTitle.frame = CGRect(x: inset + 4, y: gap, width: Self.styleTitleWidth, height: height)
        let styles = CGFloat(styleButtons.count), stylesX = inset + Self.styleTitleWidth
        let styleWidth = (bounds.width - inset - stylesX - (styles - 1) * gap) / styles
        for (index, button) in styleButtons.enumerated() {
            button.frame = CGRect(x: stylesX + CGFloat(index) * (styleWidth + gap), y: gap, width: styleWidth, height: height)
        }
        let top = gap + height + Self.titleHeight
        title.frame = CGRect(x: inset + 4, y: gap + height, width: bounds.width - 2 * inset, height: Self.titleHeight)
        for (index, button) in buttons.enumerated() {
            let row = index / columns, column = index % columns
            button.frame = CGRect(x: inset + CGFloat(column) * (width + gap),
                                  y: top + CGFloat(row) * (height + gap),
                                  width: width, height: height)
        }
    }

    @objc private func styleTapped(_ sender: UIButton) {
        onStyle?(TranslateStyle.allCases[sender.tag])
    }

    @objc private func tapped(_ sender: UIButton) {
        onPick?(TranslateLanguage.all[sender.tag])
    }
}

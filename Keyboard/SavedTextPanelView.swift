import PinyinCore
import UIKit

/// What was copied, the user's phrases, or how the AI tools work, in the place of the keys. The
/// bar's icon that opened it closes it. A tap types an entry; a long press offers to delete it, or
/// to keep a copy as a phrase. The help cards only read.
final class SavedTextPanelView: UIView {
    enum Tab { case clipboard, phrases, help }

    var onPick: ((String) -> Void)?
    var onDelete: ((Tab, Int) -> Void)?
    var onKeep: ((Int) -> Void)?
    var onClear: (() -> Void)?
    /// Help's button: translate what is on the clipboard now.
    var onRead: (() -> Void)?

    /// Short enough to read over a chat: what to do, then what happens. Reading comes first, the
    /// one people forget how to reach.
    private static let help: [(symbol: String, title: String, body: String)] = [
        ("doc.on.doc", "翻译复制的外文",
         "在聊天里长按对方的外文消息，点「拷贝」，回到输入框，点「翻译刚复制的外文」。译文只给你看，不会打进输入框。按钮关掉了，也可以点下面的按钮翻译。"),
        ("hand.raised", "不想每次都确认粘贴",
         "打开 ZnKeyboard App，点「输入与手感」，再点最下面的「不再询问粘贴」，照图把「从其他 App 粘贴」改成「允许」。"),
        ("translate", "翻译",
         "打好中文，点「翻译」，看过译文点「替换」。点「翻译」旁边的语言可以换成别的语言；选中一段文字就只翻译这段。"),
        ("wand.and.stars", "润色",
         "打字太急、句子不顺时，点「润色」，会改好错字、漏字、语序和标点，不翻译，也不改变你的语气。看过结果点「替换」；选中一段文字就只润色这段。"),
        ("number", "输入数字",
         "在全键盘上长按第一排字母，就能输入角上的数字：长按 Q 是 1，长按 P 是 0。"),
        ("face.smiling", "标点和表情",
         "全键盘空格两边是逗号和句号，拼音没选完也能直接点。长按逗号是问号，长按句号是感叹号；长按「123」打开表情。"),
        ("square.grid.3x3", "切换九宫格",
         "长按「中」键再松手，就换成九宫格。在九宫格里长按「中/英」键，换回全键盘。"),
        ("character.textbox", "九宫格选拼音",
         "打字时，左边一栏列出可能的拼音，点一下选定，上下滑看更多。「分隔」用来分开 xi'an 这样的拼音，长按它可以打标点；「重输」清空正在打的拼音。"),
    ]

    private static let inset: CGFloat = 8
    private static let rowGap: CGFloat = 6
    /// A row's tag is its index, and viewWithTag finds the row itself first, so these stay clear
    /// of any index: with tag 1, the second row was taken for its own label and crashed.
    private static let labelTag = -1
    private static let actionsTag = -2

    /// Last in the clipboard list, so the panel needs no header.
    private let clear = UIButton(type: .system)
    private static let clearHeight: CGFloat = 40
    /// In help, right under the card that explains it.
    private let read = UIButton(type: .system)
    private let list = CandidateScroller()
    private let empty = UILabel()
    private var rows: [UIView] = []
    private var items: [String] = []
    private var tab = Tab.clipboard
    private var opened: Int?
    private var note: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        clear.setTitle("清空剪贴板", for: .normal)
        clear.titleLabel?.font = .systemFont(ofSize: 15)
        clear.tintColor = .systemRed
        clear.addTarget(self, action: #selector(clearTapped), for: .touchUpInside)
        read.setTitle("翻译剪贴板里的外文", for: .normal)
        read.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
        read.setTitleColor(Palette.accent, for: .normal)
        read.backgroundColor = Palette.accentTint
        read.layer.cornerRadius = 9
        read.addTarget(self, action: #selector(readTapped), for: .touchUpInside)
        list.alwaysBounceVertical = true
        list.showsVerticalScrollIndicator = false
        list.delaysContentTouches = false
        empty.numberOfLines = 0
        empty.textAlignment = .center
        empty.font = .systemFont(ofSize: 14)
        empty.textColor = .secondaryLabel
        list.addSubview(clear)
        list.addSubview(read)
        for view in [list, empty] as [UIView] { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("no storyboards") }

    /// [note] replaces the empty-list hint, as when reading the clipboard needs full access.
    func show(_ tab: Tab, _ items: [String], note: String? = nil) {
        if tab != self.tab || items != self.items { opened = nil }
        self.tab = tab
        self.items = items
        self.note = note
        clear.isHidden = tab != .clipboard || items.isEmpty
        read.isHidden = tab != .help
        rebuild()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        list.frame = bounds
        empty.frame = list.frame.insetBy(dx: 24, dy: 16)
        placeRows()
    }

    private func rebuild() {
        rows.forEach { $0.removeFromSuperview() }
        rows = tab == .help
            ? Self.help.map { helpCard($0.symbol, $0.title, $0.body) }
            : items.enumerated().map { index, text in row(index, text) }
        rows.forEach(list.addSubview)
        empty.isHidden = tab == .help || !items.isEmpty
        empty.text = note ?? (tab == .clipboard
            ? "还没有记录。复制文字后打开这里，就会保存下来。"
            : "还没有常用语。可以在 ZnKeyboard App 的「常用语」里添加，或在剪贴板里长按一条，存为常用语。")
        list.contentOffset = .zero
        setNeedsLayout()
    }

    private func row(_ index: Int, _ text: String) -> UIView {
        let row = UIView()
        row.backgroundColor = KeyboardKeysView.letterKey
        row.layer.cornerRadius = 9
        let label = UILabel()
        label.text = text.replacingOccurrences(of: "\n", with: " ")
        label.font = .systemFont(ofSize: 16)
        label.numberOfLines = 2
        label.tag = Self.labelTag
        row.addSubview(label)
        row.tag = index
        row.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(rowTapped)))
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(rowHeld))
        hold.minimumPressDuration = 0.4
        row.addGestureRecognizer(hold)
        if opened == index {
            let actions = UIStackView()
            actions.axis = .horizontal
            actions.spacing = 6
            actions.tag = Self.actionsTag
            if tab == .clipboard { actions.addArrangedSubview(action("存为常用语", #selector(keepTapped))) }
            actions.addArrangedSubview(action("删除", #selector(deleteTapped), destructive: true))
            row.addSubview(actions)
        }
        return row
    }

    /// One tool: its icon and name on the first line, how to use it below, all of it shown.
    private func helpCard(_ symbol: String, _ title: String, _ body: String) -> UIView {
        let card = UIView()
        card.backgroundColor = KeyboardKeysView.letterKey
        card.layer.cornerRadius = 9
        let text = NSMutableAttributedString()
        let heading = UIFont.systemFont(ofSize: 15, weight: .semibold)
        if let image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(font: heading))?
            .withTintColor(Palette.accent, renderingMode: .alwaysOriginal) {
            text.append(NSAttributedString(attachment: NSTextAttachment(image: image)))
            text.append(NSAttributedString(string: " "))
        }
        text.append(NSAttributedString(string: title + "\n", attributes: [.font: heading, .foregroundColor: UIColor.label]))
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        paragraph.paragraphSpacingBefore = 4
        text.append(NSAttributedString(string: body, attributes: [
            .font: UIFont.systemFont(ofSize: 14), .foregroundColor: UIColor.secondaryLabel, .paragraphStyle: paragraph,
        ]))
        let label = UILabel()
        label.attributedText = text
        label.numberOfLines = 0
        label.tag = Self.labelTag
        card.addSubview(label)
        return card
    }

    private func action(_ title: String, _ selector: Selector, destructive: Bool = false) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        button.setTitleColor(destructive ? .white : Palette.accent, for: .normal)
        button.backgroundColor = destructive ? .systemRed : Palette.accentTint
        button.layer.cornerRadius = 7
        button.contentEdgeInsets = UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        button.addTarget(self, action: selector, for: .touchUpInside)
        return button
    }

    private func placeRows() {
        let width = bounds.width - 2 * Self.inset
        guard width > 0 else { return }
        var y: CGFloat = 4
        for row in rows {
            let actions = row.viewWithTag(Self.actionsTag)
            let actionsWidth = (actions as? UIStackView).map { Self.width(of: $0) + 8 } ?? 0
            let label = row.viewWithTag(Self.labelTag) as! UILabel
            let textWidth = width - 24 - actionsWidth
            let fitted = label.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height
            // Saved texts show two lines; help shows all of itself.
            let textHeight = tab == .help ? ceil(fitted) : min(fitted, 44)
            let height = max(textHeight + 20, 46)
            row.frame = CGRect(x: Self.inset, y: y, width: width, height: height)
            label.frame = CGRect(x: 12, y: (height - textHeight) / 2, width: textWidth, height: textHeight)
            actions?.frame = CGRect(x: width - actionsWidth, y: (height - 32) / 2, width: actionsWidth - 8, height: 32)
            y += height + Self.rowGap
            if !read.isHidden, row === rows.first {
                read.frame = CGRect(x: Self.inset, y: y, width: width, height: Self.clearHeight)
                y += Self.clearHeight + Self.rowGap * 2
            }
        }
        if !clear.isHidden {
            clear.frame = CGRect(x: Self.inset, y: y, width: width, height: Self.clearHeight)
            y += Self.clearHeight
        }
        list.contentSize = CGSize(width: bounds.width, height: y + 4)
    }

    /// A stack's buttons side by side; its fitting size alone comes out zero before layout.
    private static func width(of stack: UIStackView) -> CGFloat {
        let views = stack.arrangedSubviews
        return views.reduce(0) { $0 + $1.intrinsicContentSize.width } + stack.spacing * CGFloat(max(views.count - 1, 0))
    }

    @objc private func rowTapped(_ tap: UITapGestureRecognizer) {
        guard let index = tap.view?.tag else { return }
        if opened != nil {
            opened = nil
            rebuild()
            return
        }
        if let text = items[safe: index] { onPick?(text) }
    }

    @objc private func rowHeld(_ hold: UILongPressGestureRecognizer) {
        guard hold.state == .began, let index = hold.view?.tag else { return }
        opened = index
        rebuild()
    }

    @objc private func keepTapped() { if let index = opened { opened = nil; onKeep?(index) } }
    @objc private func deleteTapped() { if let index = opened { opened = nil; onDelete?(tab, index) } }
    @objc private func clearTapped() { onClear?() }
    @objc private func readTapped() { onRead?() }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

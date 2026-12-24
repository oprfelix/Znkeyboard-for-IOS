import PinyinCore
import UIKit

/// All the candidates, opened from the bar's arrow, in the place of the keys.
final class CandidateGridView: CandidateScroller {
    var onPress: ((Int) -> ((Bool) -> Void)?)?
    private weak var pressed: UIButton?
    private var completePress: ((Bool) -> Void)?

    override var isHidden: Bool {
        didSet { if isHidden && !oldValue { cancelCandidateInteraction() } }
    }

    private final class CandidateButton: UIButton {
        var activateCandidate: (() -> Bool)?

        override func accessibilityActivate() -> Bool {
            activateCandidate?() ?? false
        }
    }

    private static let rowHeight: CGFloat = 46
    private static let inset: CGFloat = 8
    private static let cellPadding: CGFloat = 24
    private static let font = UIFont.systemFont(ofSize: 21, weight: .medium)

    private var buttons: [UIButton] = []
    private var items: [String] = []
    /// The width the cells were last laid out for; nil when they have to be laid out again.
    private var placedWidth: CGFloat?

    override init(frame: CGRect) {
        super.init(frame: frame)
        showsVerticalScrollIndicator = false
        alwaysBounceVertical = true
        delaysContentTouches = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("no storyboards") }

    func show(_ items: [String]) {
        let changed = items != self.items
        // Opening it or new candidates start at the top; the same ones stay where they were.
        if isHidden || changed { contentOffset = .zero }
        if changed {
            self.items = items
            placedWidth = nil
        }
        placeIfNeeded()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        placeIfNeeded()
    }

    /// Scrolling lays the view out on every frame; the cells only move for new items or a new width.
    private func placeIfNeeded() {
        if placedWidth != bounds.width { place() }
    }

    /// Fills each row, then stretches its cells to the full width.
    private func place() {
        let width = bounds.width - 2 * Self.inset
        guard width > 0 else { return }
        placedWidth = bounds.width
        while buttons.count < items.count {
            let button = CandidateButton(type: .custom)
            button.tag = buttons.count
            button.titleLabel?.font = Self.font
            button.titleLabel?.lineBreakMode = .byTruncatingTail
            button.setTitleColor(button.tag == 0 ? Palette.accent : .label, for: .normal)
            button.setTitleColor(.secondaryLabel, for: .highlighted)
            button.activateCandidate = { [weak self, weak button] in
                guard let self, let button, let complete = self.onPress?(button.tag) else { return false }
                complete(true)
                return true
            }
            button.addTarget(self, action: #selector(began), for: .touchDown)
            button.addTarget(self, action: #selector(tapped), for: .touchUpInside)
            button.addTarget(self, action: #selector(cancelled), for: [.touchCancel, .touchUpOutside])
            buttons.append(button)
            addSubview(button)
        }
        var y: CGFloat = 0
        var row: [(button: UIButton, width: CGFloat)] = []
        var used: CGFloat = 0
        func finishRow(fill: Bool) {
            let extra = fill ? (width - used) / CGFloat(max(row.count, 1)) : 0
            var x = Self.inset
            for cell in row {
                cell.button.frame = CGRect(x: x, y: y, width: cell.width + extra, height: Self.rowHeight)
                x += cell.width + extra
            }
            y += Self.rowHeight
            row = []
            used = 0
        }
        for (index, text) in items.enumerated() {
            let button = buttons[index]
            if button.title(for: .normal) != text { button.setTitle(text, for: .normal) }
            button.isHidden = false
            let measured = ceil((text as NSString).size(withAttributes: [.font: Self.font]).width) + Self.cellPadding
            let cell = min(measured, width)
            if used + cell > width { finishRow(fill: true) }
            row.append((button, cell))
            used += cell
        }
        if !row.isEmpty { finishRow(fill: false) }
        for button in buttons[items.count...] { button.isHidden = true }
        contentSize = CGSize(width: bounds.width, height: y)
    }

    @objc private func began(_ sender: UIButton) {
        let previous = completePress
        pressed = sender
        completePress = onPress?(sender.tag)
        previous?(false)
    }

    @objc private func tapped(_ sender: UIButton) {
        guard sender === pressed else { return }
        finishPress(picked: true)
    }

    @objc private func cancelled(_ sender: UIButton) {
        if sender === pressed { cancelCandidateInteraction() }
    }

    func cancelCandidateInteraction() { finishPress(picked: false) }

    private func finishPress(picked: Bool) {
        let completion = completePress
        pressed = nil
        completePress = nil
        completion?(picked)
    }
}

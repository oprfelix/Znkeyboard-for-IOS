import PinyinCore
import UIKit

/// The tall key left of the 9-key letters: what the digits could spell while composing, and marks
/// or the pages of symbols otherwise.
final class SideColumnView: UIView {
    var onTap: ((Int) -> Void)?
    /// The key as drawn. The view itself reaches to the keyboard's edge, so a touch beside it counts.
    var keyInsets = UIEdgeInsets.zero { didSet { if keyInsets != oldValue { setNeedsLayout() } } }
    /// A part of a row at the bottom shows that there are more.
    var rowsShown: CGFloat = 4.5 { didSet { if rowsShown != oldValue { setNeedsLayout() } } }

    private let key = UIView()
    private let scroller = CandidateScroller()
    private var labels: [UILabel] = []
    private var shown: [String] = []
    private var selected: Int?
    private var rowHeight: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        // In a keyboard extension a touch on a fully clear area never arrives.
        backgroundColor = UIColor(white: 0.5, alpha: 0.01)
        key.backgroundColor = KeyboardKeysView.letterKey
        key.layer.cornerRadius = KeyboardKeysView.cornerRadius
        key.clipsToBounds = true
        key.isUserInteractionEnabled = false
        addSubview(key)
        scroller.showsVerticalScrollIndicator = false
        scroller.delaysContentTouches = false
        scroller.scrollsToTop = false
        scroller.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        addSubview(scroller)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("no storyboards") }

    func show(_ items: [String], selected: Int?) {
        if items == shown, selected == self.selected { return }
        let changed = items != shown
        shown = items
        self.selected = selected
        place()
        if changed { scroller.contentOffset = .zero }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        key.frame = bounds.inset(by: keyInsets)
        scroller.frame = CGRect(x: 0, y: key.frame.minY, width: bounds.width, height: key.frame.height)
        rowHeight = key.frame.height / rowsShown
        place()
    }

    private func place() {
        for (index, item) in shown.enumerated() {
            let label = label(at: index)
            label.text = item
            let row = CGRect(x: key.frame.minX, y: CGFloat(index) * rowHeight, width: key.frame.width, height: rowHeight)
            label.frame = row.insetBy(dx: 3, dy: 3)
            label.backgroundColor = index == selected ? Palette.solid : .clear
            label.textColor = index == selected ? Palette.onSolid : .label
            label.accessibilityTraits = index == selected ? [.button, .selected] : .button
            label.isHidden = false
        }
        for label in labels.dropFirst(shown.count) { label.isHidden = true }
        scroller.contentSize = CGSize(width: bounds.width, height: CGFloat(shown.count) * rowHeight)
        scroller.isScrollEnabled = scroller.contentSize.height > scroller.bounds.height
    }

    private func label(at index: Int) -> UILabel {
        if index < labels.count { return labels[index] }
        let label = UILabel()
        label.font = .systemFont(ofSize: 17)
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        label.layer.cornerRadius = KeyboardKeysView.cornerRadius - 3
        label.layer.masksToBounds = true
        label.isAccessibilityElement = true
        labels.append(label)
        scroller.addSubview(label)
        return label
    }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        guard rowHeight > 0 else { return }
        let index = Int(tap.location(in: scroller).y / rowHeight)
        if shown.indices.contains(index) { onTap?(index) }
    }
}

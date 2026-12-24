import AudioToolbox
import PinyinCore
import QuartzCore
import UIKit

/// The keys, drawn as plain views; a touch goes to the nearest key, so there are no dead gaps.
final class KeyboardKeysView: UIView {
    enum Key {
        case text(String), literal(String), space, backspace, returnKey, language, nextKeyboard
        case digit(Character), punctuation, separator, clear, emoji, deleteLine
        /// An English 9-key key: taps in a row step through its letters.
        case letters(String)
    }

    private enum Action {
        case key(Key), shift, symbols, moreSymbols, globe, grid(GridPage)
    }

    /// The 9-key keyboard's own pages, so nothing falls back to the 26 keys.
    private enum GridPage {
        case main, numbers, marks(Int)
    }

    private final class KeyCell: UILabel {
        var action: Action = .key(.space)
        var icon: UIImageView?
        var corner: UILabel?
        var cornerAtTop = false

        override func layoutSubviews() {
            super.layoutSubviews()
            icon?.center = CGPoint(x: bounds.midX, y: bounds.midY)
            if let corner {
                corner.sizeToFit()
                corner.frame.origin = cornerAtTop
                    ? CGPoint(x: bounds.maxX - corner.bounds.width - 4, y: 2)
                    : CGPoint(x: bounds.maxX - corner.bounds.width - 8, y: bounds.maxY - corner.bounds.height - 4)
            }
        }

        var isLetterOrSpace: Bool {
            switch action {
            case .key(.text), .key(.literal), .key(.space), .key(.digit), .key(.letters): return true
            default: return false
            }
        }

        var isSpace: Bool {
            if case .key(.space) = action { return true }
            return false
        }
    }

    /// A key of the 9-key keyboard, placed by column and row.
    private typealias GridKey = (cell: KeyCell, column: Int, row: Int, height: Int)

    private typealias Press = (touch: UITouch, cell: KeyCell, diagnosticID: UInt64?, beganAt: TimeInterval)

    // A row of letters is a little taller than the system keyboard's 54, with narrower gaps, for
    // bigger keys.
    // On its side a phone has little height, so every row is lower there.
    private var rowPitch: CGFloat { compact ? 40 : 58 }
    private var rowGap: CGFloat { compact ? 6 : 9 }
    private static let hitOverhang: CGFloat = 4
    private static let fastDisplaySeconds: CFTimeInterval = 3
    /// After typing stops the display is held at 60 Hz for this long before it is let go.
    private static let steadyDisplaySeconds: CFTimeInterval = 60
    private static let topInset: CGFloat = 4
    private static let bottomInset: CGFloat = 2
    private static let gap: CGFloat = 5
    private static let sideMargin: CGFloat = 4
    static let cornerRadius: CGFloat = 9
    private static let caretHold: TimeInterval = 0.35
    private static let layoutHold: TimeInterval = 0.45
    /// Longer than a slow press of a letter, which must stay a letter.
    private static let digitHold: TimeInterval = 0.5
    private static let heldMarks: [String: Character] = ["，": "？", "。": "！", ",": "?", ".": "!"]
    private static let deleteLineSlide: CGFloat = 30
    private static let caretStep: CGFloat = 9
    /// A word per this much sliding: words are fewer than characters, and each is a step to feel.
    private static let wordStep: CGFloat = 28
    private static let caretDim: CGFloat = 0.4
    private static let gridMarks = ["，。？！、：；…～“”—", "（）《》【】@#¥%&*", "+-=/\\|_<>[]{", "}^$€£.,?!:;'"]
    /// The pages of [gridMarks], as named at their left.
    private static let markPages = ["中文", "括号", "运算", "英文"]
    private static let sideMarks = "，。？！、：；…".map(String.init)
    private static let englishSideMarks = ",.?!'-:;".map(String.init)
    /// Widths of the 9-key columns: the letters get what the keys beside them don't need.
    private static let gridColumns: [CGFloat] = [15, 23, 23, 23, 16]
    /// Height the 9 keys have over the 26, whose rows are as tall with narrower keys.
    private static let gridExtraHeight: CGFloat = 30
    private static let keyHold: TimeInterval = 0.45
    private static let gridSideMargin: CGFloat = 8
    private static let gridRowGap: CGFloat = 7
    // In widths of a letter key, measured on the system keyboard.
    private static let sideKey: CGFloat = 1.35
    private static let bottomKey: CGFloat = 1.3
    private static let returnKey: CGFloat = 1.9
    /// 拼音 or ABC under the symbols, as wide as the two keys it stands for.
    private static let backKey: CGFloat = 2.8
    // With the globe in the row too, the others give way so that the space bar stays a bar.
    private static let tightBottomKey: CGFloat = 1.1
    private static let tightReturnKey: CGFloat = 1.5
    private static let fills: CGFloat = 0
    private static let symbolKey: CGFloat = 1.22
    private static let wideSymbolKey: CGFloat = 1.47
    /// Every key alike, as on the system keyboard, but for return, which carries the accent.
    static let letterKey = Palette.key
    /// A key held down, the label unchanged.
    static let pressedKey = Palette.keyPressed

    private static func fill(of cell: KeyCell, pressed: Bool) -> UIColor {
        if case .key(.returnKey) = cell.action { return pressed ? Palette.solidPressed : Palette.solid }
        return pressed ? pressedKey : letterKey
    }

    var onKey: ((Key) -> Void)?
    /// How long a touch took to handle on the main thread, in ms, for the 性能诊断 page.
    var onKeyTime: ((Double) -> Void)?
    #if DEBUG || ZN_INTERNAL_PERFORMANCE
    var onStage3Timing: ((Stage3Timing.Metric, Double) -> Void)? {
        didSet { updateDiagnosticWindowState() }
    }
    var onStage3Timeline: ((String, TimeInterval) -> Void)? {
        didSet { updateDiagnosticWindowState() }
    }
    #endif
    /// How long the system held each touch before the keyboard got it, in milliseconds.
    var onDeliveryTime: ((Double) -> Void)?
    /// Over the globe key: iOS follows its touches itself, a tap for the next keyboard and a hold
    /// for the list of them.
    let globeButton = UIButton(type: .custom)
    /// Haptics need full access; without it the generator does nothing.
    var haptics: UIImpactFeedbackGenerator?
    var showsGlobe = true { didSet { if showsGlobe != oldValue { rebuild() } } }
    /// A phone on its side.
    var compact = false { didSet { if compact != oldValue { rebuild() } } }
    var showsPopup = true
    /// Chinese is typed on the 9-key layout.
    var nineKey = false {
        didSet {
            guard nineKey != oldValue else { return }
            gridPage = .main
            symbols = false
            moreSymbols = false
            rebuild()
        }
    }
    /// Moves the caret by this many characters, for a held space bar.
    var onMoveCaret: ((Int) -> Void)?
    /// Space held while a sentence is being typed points at its words: begin (true if there are
    /// words to point at), steps left or right, and the finger lifting on the one to change.
    var onBeginPointing: (() -> Bool)?
    var onMovePointer: ((Int) -> Void)?
    var onEndPointing: (() -> Void)?
    /// A layout chosen by holding the language key: true for 9 keys.
    var onChooseLayout: ((Bool) -> Void)?
    /// Shift was tapped to turn Caps Lock off.
    var onCapsLockReleased: (() -> Void)?
    /// A letter typed: its text, how the touch fitted each key, and the learner's record of it.
    var onLetter: ((String, [Float]?, TypingLearner.Sample?) -> Void)?
    var typing: AdaptiveTyping?
    var playsSound = false
    /// How many rows of keys there are now.
    var preferredHeight: CGFloat {
        4 * rowPitch + Self.topInset + Self.bottomInset - rowGap + (nineKey && !compact ? Self.gridExtraHeight : 0)
    }

    private let popup = UILabel()
    private var cells: [KeyCell] = []
    private var rows: [[(cell: KeyCell, weight: CGFloat)]] = []
    private var shiftState = ShiftStateMachine()
    private var shifted: Bool { shiftState.mode != .off }
    private var symbols = false
    private var moreSymbols = false
    private var chinese = true
    private var repeatTimer: Timer?
    private var presses: [Press] = []
    private var fastUntil: CFTimeInterval = 0
    private var displayLink: CADisplayLink?
    private var letterCells = [KeyCell?](repeating: nil, count: 26)
    private var geometry: KeyGeometry?
    private var grid: [GridKey] = []
    /// 分隔 while composing, marks otherwise; held while composing, it is marks too.
    private weak var separatorCell: KeyCell?
    /// 重输 while composing, emoji otherwise.
    private weak var clearCell: KeyCell?
    private let sideColumn = SideColumnView()
    private var spellings: [String] = []
    /// The point has a key of its own unless the globe took that place.
    private var numberMarks: [String] { (showsGlobe ? ".-+*/:%,=" : "-+*/:%,=").map(String.init) }
    private var spellingIndex: Int?
    var onSpelling: ((Int) -> Void)?
    private var holdTimer: Timer?
    private var heldKeyDone = false
    private weak var spaceCell: KeyCell?
    private weak var returnCell: KeyCell?
    private var composing = false
    private var choosingMark = false
    private var gridPage = GridPage.main
    private var showsGrid: Bool { nineKey }
    private var spaceTouch: UITouch?
    private var spaceTimer: Timer?
    private var deleteTouch: UITouch?
    private var deleteStartY: CGFloat = 0
    private var deletesLine = false
    private var layoutTouch: UITouch?
    private var layoutTimer: Timer?
    private let layoutMenu = UIStackView()
    private var characterTimer: Timer?
    /// The key just typed is being held: put this in its place.
    var onHeldCharacter: ((Character) -> Void)?
    /// Tells a new user that holding the language key changes the layout.
    private var layoutHint: LayoutHintView?
    /// The menu of layouts opened: the user knows of it now.
    var onLayoutMenu: (() -> Void)?
    private var layoutChoice: Bool?
    private var movingCaret = false
    private var pointingWords = false
    private var caretX: CGFloat = 0
#if DEBUG || ZN_INTERNAL_PERFORMANCE
    /// Only populated while the existing opt-in diagnostics callbacks are installed.
    // 0...13 retain the original Build 44 fields; 14...17 are P0 touch lifecycle metrics.
    private var diagnosticTotals = Array(repeating: 0, count: 18)
    private var diagnosticBins = Array(repeating: 0, count: 16)
    private var diagnosticTouches: [ObjectIdentifier: DiagnosticTouch] = [:]
    private var diagnosticTouchIDs: [UInt64: ObjectIdentifier] = [:]
    private var activeDiagnosticTouchIDs: Set<ObjectIdentifier> = []
    private var nextDiagnosticID: UInt64 = 0
    private var lastDiagnosticGeometrySignature: Int?
    private var diagnosticWindowActive = false

    private struct DiagnosticTouch {
        let id: UInt64
        var phase: String
        let bin: Int
        var pressed: Bool = false
        var pressedAtLeastOnce: Bool = false
        var letterAction: Bool = false
        var hit: Bool = false
        var resolved: Bool = false
        var callbackReturned: Bool = false
        var actionHandlerMissing: Bool = false
        var phaseAtCancel: String? = nil
        var contextAtCancel: String? = nil
    }

    private func updateDiagnosticWindowState() {
        let enabled = onStage3Timing != nil || onStage3Timeline != nil
        guard enabled != diagnosticWindowActive else { return }
        diagnosticWindowActive = enabled
        guard enabled else { return }
        // Start a fresh counter window when opt-in diagnostics turn on. UIKit touch work is
        // main-thread confined, so this reset and the touch counters need no lock.
        diagnosticTotals = Array(repeating: 0, count: 18)
        diagnosticBins = Array(repeating: 0, count: 16)
        diagnosticTouches.removeAll(keepingCapacity: true)
        diagnosticTouchIDs.removeAll(keepingCapacity: true)
        activeDiagnosticTouchIDs.removeAll(keepingCapacity: true)
        lastDiagnosticGeometrySignature = nil
    }
#endif

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        // In a keyboard extension a touch on a fully clear area never arrives, so the gaps between
        // the keys were dead; this can't be seen.
        backgroundColor = UIColor(white: 0.5, alpha: 0.01)
        popup.textAlignment = .center
        popup.font = .systemFont(ofSize: 30)
        popup.layer.cornerRadius = 8
        popup.layer.masksToBounds = true
        popup.isHidden = true
        addSubview(popup)
        globeButton.accessibilityLabel = "切换键盘"
        globeButton.addTarget(self, action: #selector(globeDown), for: .touchDown)
        globeButton.addTarget(self, action: #selector(globeUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        addSubview(globeButton)
        sideColumn.onTap = { [weak self] in self?.pickedFromSide($0) }
        addSubview(sideColumn)
        rebuild()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("no storyboards") }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if previous?.userInterfaceStyle != traitCollection.userInterfaceStyle { rebuild() }
    }

    /// Sentence capitalization is one-shot and never overrides a manual Caps Lock.
    func setAutomaticShift(_ value: Bool) {
        let previous = shiftState.mode
        shiftState.setAutomaticShift(value)
        if shiftState.mode != previous {
            rebuild()
        }
    }

    func setChinese(_ value: Bool) {
        typing?.chinese = value
        if chinese != value {
            chinese = value
            shiftState.reset()
            gridPage = .main
            rebuild()
        }
    }

    /// While composing, some keys of the 9-key layout do something else.
    func setComposing(_ value: Bool, choosingMark: Bool, spellings: [String], spellingIndex: Int?) {
        self.spellings = spellings
        self.spellingIndex = spellingIndex
        defer { if showsGrid { updateSideColumn() } }
        guard composing != value || self.choosingMark != choosingMark else { return }
        composing = value
        self.choosingMark = choosingMark
        updateGridKeys()
    }

    private func updateGridKeys() {
        if let separatorCell {
            separatorCell.text = composing ? "分隔" : "，。?！"
            separatorCell.action = .key(composing ? .separator : .punctuation)
            separatorCell.corner?.isHidden = !composing
        }
        if let clearCell {
            clearCell.text = composing ? "重输" : nil
            clearCell.action = .key(composing ? .clear : .emoji)
            clearCell.icon?.isHidden = composing
        }
        let pending = composing || choosingMark
        spaceCell?.text = pending ? "选定" : (chinese ? "空格" : "space")
        returnCell?.text = pending ? "确认" : nil
        returnCell?.icon?.isHidden = pending
    }

    private func letters(_ text: String) -> [(String, Action, CGFloat)] {
        text.map { character in
            let shown = shifted ? String(character).uppercased() : String(character)
            return (shown, .key(.text(shown)), 1)
        }
    }

    private func rebuild() {
#if DEBUG || ZN_INTERNAL_PERFORMANCE
        if diagnosticWindowActive, !diagnosticTouches.isEmpty {
            diagnosticTotals[10] += 1
        }
        if diagnosticWindowActive, !presses.isEmpty {
            diagnosticTotals[17] += 1
        }
#endif
        cells.forEach { $0.removeFromSuperview() }
        cells = []
        grid = []
        rows = []
        sideColumn.isHidden = !showsGrid
        if showsGrid {
            buildGrid()
            updateSideColumn()
            setNeedsLayout()
            return
        }
        var layout: [[(String, Action, CGFloat)]]
        if symbols {
            layout = symbolRows()
        } else {
            layout = []
            layout += [
                letters("qwertyuiop"),
                letters("asdfghjkl"),
                [("", .shift, Self.sideKey)] + letters("zxcvbnm") + [("", .key(.backspace), Self.sideKey)],
            ]
        }
        let side = showsGlobe && !symbols ? Self.tightBottomKey : Self.bottomKey
        let enter = showsGlobe && !symbols ? Self.tightReturnKey : Self.returnKey
        var bottom: [(String, Action, CGFloat)] = symbols
            ? [(chinese ? "拼音" : "ABC", .symbols, Self.backKey)]
            : [("123", .symbols, side), (chinese ? "中" : "英", .key(.language), side)]
        if showsGlobe { bottom.append(("", .globe, side)) }
        let space: (String, Action, CGFloat) = (chinese ? "" : "space", .key(.space), Self.fills)
        bottom += symbols ? [space] : keys(chinese ? "，" : ",") + [space] + keys(chinese ? "。" : ".")
        bottom.append(("", .key(.returnKey), enter))
        layout.append(bottom)
        letterCells = [KeyCell?](repeating: nil, count: 26)
        geometry = nil
        rows = layout.map { row in
            row.map { title, action, weight in
                let cell = makeCell(title, action)
                if !symbols, let letter = Self.letterIndex(cell) { letterCells[letter] = cell }
                if case .key(.space) = action, chinese {
                    let corner = UILabel()
                    corner.text = "拼"
                    corner.font = .systemFont(ofSize: 13)
                    corner.textColor = .secondaryLabel
                    cell.addSubview(corner)
                    cell.corner = corner
                }
                if let hint = heldCharacter(of: cell).map({ String($0) }) ?? (opensEmoji(cell) ? "☺\u{FE0E}" : nil) {
                    let corner = UILabel()
                    corner.text = hint
                    corner.font = .systemFont(ofSize: 10, weight: .medium)
                    corner.textColor = .secondaryLabel
                    cell.addSubview(corner)
                    cell.corner = corner
                    cell.cornerAtTop = true
                }
                return (cell, weight)
            }
        }
        setNeedsLayout()
    }

    private func makeCell(_ title: String, _ action: Action) -> KeyCell {
        let cell = KeyCell()
        cell.text = title
        cell.textAlignment = .center
        cell.font = font(for: title, action)
        if case .key(.returnKey) = action { cell.textColor = Palette.onSolid } else { cell.textColor = .label }
        cell.isUserInteractionEnabled = false
        cell.layer.cornerRadius = Self.cornerRadius
        cell.action = action
        cell.layer.backgroundColor = Self.fill(of: cell, pressed: false).resolvedColor(with: traitCollection).cgColor
        if let symbol = symbol(for: action) {
            let icon = UIImageView(image: UIImage(systemName: symbol, withConfiguration: Self.iconConfiguration))
            icon.tintColor = cell.textColor
            cell.addSubview(icon)
            cell.icon = icon
        }
        addSubview(cell)
        cells.append(cell)
        return cell
    }

    /// Three wide columns of letters, with the pinyin to pick from beside them.
    private func buildGrid() {
        letterCells = [KeyCell?](repeating: nil, count: 26)
        geometry = nil
        @discardableResult
        func add(_ title: String, _ action: Action, _ column: Int, _ row: Int, height: Int = 1) -> KeyCell {
            let cell = makeCell(title, action)
            grid.append((cell, column, row, height))
            return cell
        }
        func mark(_ text: String, _ column: Int, _ row: Int) {
            add(text, .key(.literal(text)), column, row)
        }
        let back = chinese ? "拼音" : "ABC"
        // The language in use comes first.
        let language = chinese ? "中/英" : "英/中"
        // A phone with a home button has no system globe, so this corner must switch keyboards;
        // the symbols are then on the page of numbers.
        func addCorner() {
            if showsGlobe { add("", .globe, 0, 3) } else { add("符", .grid(.marks(0)), 0, 3) }
        }
        separatorCell = nil
        clearCell = nil
        spaceCell = nil
        add("", .key(.backspace), 4, 0)
        switch gridPage {
        case .main:
            let first = add(chinese ? "，。?！" : ". , ? !", .key(.punctuation), 1, 0)
            if chinese {
                let corner = UILabel()
                corner.text = "，。"
                corner.font = .systemFont(ofSize: 11)
                corner.textColor = .secondaryLabel
                first.addSubview(corner)
                first.corner = corner
                first.cornerAtTop = true
                separatorCell = first
            }
            for (index, letters) in ["abc", "def", "ghi", "jkl", "mno", "pqrs", "tuv", "wxyz"].enumerated() {
                let upper = letters.uppercased()
                let shown = (chinese || shifted ? upper : letters).map(String.init).joined(separator: " ")
                let action: Action = chinese ? .key(.digit(Character(String(index + 2)))) : .key(.letters(shifted ? upper : letters))
                add(shown, action, (index + 1) % 3 + 1, (index + 1) / 3)
            }
            if chinese { clearCell = add("", .key(.emoji), 4, 1) } else { add("", .shift, 4, 1) }
            addCorner()
            add("123", .grid(.numbers), 1, 3)
            spaceCell = add("", .key(.space), 2, 3)
            add(language, .key(.language), 3, 3)
        case .numbers:
            for (index, digit) in "123456789".enumerated() { mark(String(digit), index % 3 + 1, index / 3) }
            if showsGlobe { add("符", .grid(.marks(0)), 4, 1) } else { mark(".", 4, 1) }
            addCorner()
            add(back, .grid(.main), 1, 3)
            mark("0", 2, 3)
            spaceCell = add("", .key(.space), 3, 3)
        case let .marks(page):
            for (index, text) in Self.gridMarks[page].enumerated() { mark(String(text), index % 3 + 1, index / 3) }
            add("", .key(.emoji), 4, 1)
            add(back, .grid(.main), 0, 3)
        }
        returnCell = add("", .key(.returnKey), 4, 2, height: 2)
        updateGridKeys()
    }

    /// What the tall key at the left holds now, and what a tap on it does.
    private func updateSideColumn() {
        // Five marks fit whole, as half a mark looks like nothing; pinyin cut short shows there is more.
        var marks = false
        if case .main = gridPage { marks = !composing }
        sideColumn.rowsShown = compact ? 3.5 : marks ? 5 : 4.5
        switch gridPage {
        case .main where composing: sideColumn.show(spellings, selected: spellingIndex)
        case .main: sideColumn.show(chinese ? Self.sideMarks : Self.englishSideMarks, selected: nil)
        case .numbers: sideColumn.show(numberMarks, selected: nil)
        case let .marks(page): sideColumn.show(Self.markPages, selected: page)
        }
    }

    private func pickedFromSide(_ index: Int) {
        hideLayoutHint()
        keepDisplayFast()
        flushSpace()
        haptics?.impactOccurred()
        haptics?.prepare()
        if playsSound { AudioServicesPlaySystemSound(1104) }
        switch gridPage {
        case .main where composing: onSpelling?(index)
        case .main: onKey?(.literal((chinese ? Self.sideMarks : Self.englishSideMarks)[index]))
        case .numbers: onKey?(.literal(numberMarks[index]))
        case .marks:
            gridPage = .marks(index)
            rebuild()
        }
    }

    private func placeGrid() {
        let width = bounds.width - 2 * Self.gridSideMargin - 4 * Self.gap
        let widths = Self.gridColumns.map { $0 / Self.gridColumns.reduce(0, +) * width }
        let lefts = widths.indices.map { Self.gridSideMargin + widths[..<$0].reduce(0, +) + CGFloat($0) * Self.gap }
        let pitchY = (bounds.height - Self.topInset - Self.bottomInset + Self.gridRowGap) / 4
        for key in grid {
            key.cell.frame = CGRect(
                x: lefts[key.column],
                y: Self.topInset + CGFloat(key.row) * pitchY,
                width: widths[key.column],
                height: CGFloat(key.height) * pitchY - Self.gridRowGap
            )
        }
        // Up to the edges and halfway into the gaps, as for every other key.
        sideColumn.keyInsets = UIEdgeInsets(top: Self.topInset, left: Self.gridSideMargin, bottom: Self.gridRowGap / 2, right: Self.gap / 2)
        sideColumn.frame = CGRect(x: 0, y: 0, width: lefts[1] - Self.gap / 2, height: Self.topInset + 3 * pitchY - Self.gridRowGap / 2)
    }

    private func keys(_ text: String, weight: CGFloat = 1) -> [(String, Action, CGFloat)] {
        text.map { (String($0), .key(.text(String($0))), weight) }
    }

    /// Laid out as on the system keyboard, whose Chinese and English pages differ.
    private func symbolRows() -> [[(String, Action, CGFloat)]] {
        let backspace: (String, Action, CGFloat) = ("", .key(.backspace), Self.sideKey)
        if moreSymbols {
            return [
                keys("【】{}#%^*+="),
                keys(chinese ? "_—\\|~《》$&·" : "_\\|~<>€£¥•"),
                [("123", .moreSymbols, Self.sideKey)] + keys("…，?!'\"", weight: Self.symbolKey) + [backspace],
            ]
        }
        guard chinese else {
            return [
                keys("1234567890"),
                keys("-/:;()$&@\""),
                [("#+=", .moreSymbols, Self.sideKey), (".", .key(.literal(".")), Self.wideSymbolKey)]
                    + keys(",?!'", weight: Self.wideSymbolKey) + [backspace],
            ]
        }
        return [
            keys("1234567890"),
            keys("-/:;()¥@“”"),
            [("#+=", .moreSymbols, Self.sideKey)] + keys("。，、?!", weight: Self.symbolKey)
                + [(".", .key(.literal(".")), Self.symbolKey), backspace],
        ]
    }

    private static let iconConfiguration = UIImage.SymbolConfiguration(pointSize: 20, weight: .regular)

    private func symbol(for action: Action) -> String? {
        switch action {
        case .shift:
            switch shiftState.mode {
            case .off: return "shift"
            case .oneShot: return "shift.fill"
            case .locked: return "capslock.fill"
            }
        case .key(.backspace): return "delete.left"
        case .key(.returnKey): return "return"
        case .globe: return "globe"
        case .key(.emoji): return "face.smiling"
        default: return nil
        }
    }

    private func font(for title: String, _ action: Action) -> UIFont {
        if case .moreSymbols = action, title.count == 3, title != "123" { return .systemFont(ofSize: 15) }
        switch action {
        case .key(.text), .key(.literal): break
        case .key(.digit), .key(.letters): return .systemFont(ofSize: 17)
        default: return .systemFont(ofSize: showsGrid ? 16 : 18)
        }
        if symbols { return .systemFont(ofSize: compact ? 21 : 23) }
        return .systemFont(ofSize: compact ? 23 : 27)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        defer {
            placeGlobeButton()
            placeLayoutHint()
        }
        if showsGrid {
            placeGrid()
#if DEBUG || ZN_INTERNAL_PERFORMANCE
            recordDiagnosticGeometry()
#endif
            return
        }
        let rowHeight = (bounds.height - Self.topInset - Self.bottomInset + rowGap) / CGFloat(max(rows.count, 1))
        var y = Self.topInset
        let unit = (bounds.width - 2 * Self.sideMargin - 9 * Self.gap) / 10
        for (r, row) in rows.enumerated() {
            place(row, y: y, height: rowHeight - rowGap, unit: unit, isBottom: r == rows.count - 1)
            y += rowHeight
        }
        updateGeometry(pitchX: unit + Self.gap, pitchY: rowHeight)
#if DEBUG || ZN_INTERNAL_PERFORMANCE
        recordDiagnosticGeometry()
#endif
    }

    /// The bottom row fills the width around the space bar; another row with wider keys at its
    /// ends pins them to the sides; the rest is centred.
    private func place(_ row: [(cell: KeyCell, weight: CGFloat)], y: CGFloat, height: CGFloat, unit: CGFloat, isBottom: Bool) {
        func put(_ cell: KeyCell, _ x: CGFloat, _ width: CGFloat) {
            cell.frame = CGRect(x: x, y: y, width: width, height: height)
        }
        let span = bounds.width - 2 * Self.sideMargin
        let gaps = CGFloat(row.count - 1) * Self.gap
        var x = Self.sideMargin
        if isBottom {
            let fixed = row.reduce(CGFloat(0)) { $0 + $1.weight * unit }
            for (cell, weight) in row {
                let width = weight == Self.fills ? span - fixed - gaps : weight * unit
                put(cell, x, width)
                x += width + Self.gap
            }
            return
        }
        var middle = row[...]
        if let first = row.first, let last = row.last, first.weight == Self.sideKey {
            put(first.cell, x, first.weight * unit)
            put(last.cell, bounds.width - Self.sideMargin - last.weight * unit, last.weight * unit)
            middle = row[1..<(row.count - 1)]
        }
        let width = middle.reduce(CGFloat(0)) { $0 + $1.weight * unit } + CGFloat(middle.count - 1) * Self.gap
        x = (bounds.width - width) / 2
        for (cell, weight) in middle {
            put(cell, x, weight * unit)
            x += weight * unit + Self.gap
        }
    }

    /// Only a letter key, so symbols and "space" don't count.
    private static func letterIndex(_ cell: KeyCell) -> Int? {
        guard case .key(.text) = cell.action, let scalar = cell.text?.lowercased().utf8.first,
              cell.text?.count == 1, scalar >= 97, scalar <= 122 else { return nil }
        return Int(scalar) - 97
    }

    private func updateGeometry(pitchX: CGFloat, pitchY: CGFloat) {
        var centersX = [Float](repeating: 0, count: 26)
        var centersY = [Float](repeating: 0, count: 26)
        for (letter, cell) in letterCells.enumerated() {
            guard let cell else {
                geometry = nil
                return
            }
            centersX[letter] = Float(cell.frame.midX)
            centersY[letter] = Float(cell.frame.midY)
        }
        geometry = KeyGeometry(centersX: centersX, centersY: centersY, pitchX: Float(pitchX), pitchY: Float(pitchY))
    }

    /// The key a touch on [cell] meant, and what the pinyin and the learner need to know of it.
    private func resolve(_ cell: KeyCell, _ point: CGPoint) -> (cell: KeyCell, tap: [Float]?, sample: TypingLearner.Sample?) {
        guard let typing, let geometry, let geometric = Self.letterIndex(cell) else { return (cell, nil, nil) }
        let x = Float(point.x), y = Float(point.y)
        #if DEBUG || ZN_INTERNAL_PERFORMANCE
        let costsStarted = onStage3Timing == nil ? 0 : CACurrentMediaTime()
        #endif
        let tap = typing.decoder.letterCosts(x: x, y: y, keys: geometry, usePersonalizedModel: typing.adaptiveEnabled)
        #if DEBUG || ZN_INTERNAL_PERFORMANCE
        if let onStage3Timing { onStage3Timing(.touchCosts, (CACurrentMediaTime() - costsStarted) * 1000) }
        #endif
        guard typing.adaptiveEnabled else { return (cell, tap, nil) }
        // Near a key's centre it is that key (the decoder's anchor); towards its edge or between
        // keys, where a broad fingertip lands as often as not, the key is weighed against its
        // neighbours with where this hand tends to land and what the letters before suggest.
        #if DEBUG || ZN_INTERNAL_PERFORMANCE
        let decodeStarted = onStage3Timing == nil ? 0 : CACurrentMediaTime()
        #endif
        let letter = typing.decoder.decode(x: x, y: y, geometricLetter: geometric, keys: geometry, previous2: typing.learner.previous2, previous1: typing.learner.previous1, useLanguageModel: true)
        #if DEBUG || ZN_INTERNAL_PERFORMANCE
        if let onStage3Timing { onStage3Timing(.touchDecode, (CACurrentMediaTime() - decodeStarted) * 1000) }
        #endif
        return (letterCells[letter] ?? cell, tap, TypingLearner.Sample(letter: letter, x: x, y: y, keys: geometry))
    }

    private func cell(at point: CGPoint) -> KeyCell? {
        cells.min { distance($0, point) < distance($1, point) }
    }

    private func distance(_ cell: KeyCell, _ point: CGPoint) -> CGFloat {
        let dx = max(cell.frame.minX - point.x, 0, point.x - cell.frame.maxX)
        let dy = max(cell.frame.minY - point.y, 0, point.y - cell.frame.maxY)
        return dx * dx + dy * dy
    }

    /// ProMotion rests at as little as 10 Hz on a still screen, and a touch waits for its next
    /// frame: the first key after a pause came up to a tenth of a second late. A running link
    /// holds the display at full speed while typing, then at 60 Hz through a pause to think or
    /// read (a key then waits a frame of 16 ms at most), and lets go only after a long rest.
    private func keepDisplayFast() {
        fastUntil = CACurrentMediaTime() + Self.fastDisplaySeconds
        guard let link = displayLink else { return }
        if displayIsSteady {
            displayIsSteady = false
            link.preferredFrameRateRange = Self.fastRate
        }
        link.isPaused = false
    }

    @objc private func displayTick() {
        let now = CACurrentMediaTime()
        guard now > fastUntil, let link = displayLink else { return }
        if now > fastUntil + Self.steadyDisplaySeconds {
            link.isPaused = true
        } else if !displayIsSteady {
            displayIsSteady = true
            link.preferredFrameRateRange = Self.steadyRate
        }
    }

    private var displayIsSteady = false
    private static let fastRate = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
    private static let steadyRate = CAFrameRateRange(minimum: 48, maximum: 60, preferred: 60)

    override func didMoveToWindow() {
        super.didMoveToWindow()
        displayLink?.invalidate()
        displayLink = nil
        guard window != nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(displayTick))
        displayIsSteady = false
        link.preferredFrameRateRange = Self.fastRate
        link.add(to: .main, forMode: .common)
        displayLink = link
        keepDisplayFast()
    }

    private func beginSpace(_ touch: UITouch) {
        spaceTouch = touch
        spaceTimer?.invalidate()
        guard !choosingMark else { return }
        spaceTimer = Timer.scheduledTimer(withTimeInterval: Self.caretHold, repeats: false) { [weak self] _ in
            guard let self else { return }
            if self.composing { self.beginPointing(touch) } else { self.beginMovingCaret(touch) }
        }
    }

    /// While composing, a held space walks over the sentence's words instead of the caret.
    private func beginPointing(_ touch: UITouch) {
        guard spaceTouch === touch, onBeginPointing?() == true else { return }
        pointingWords = true
        caretX = touch.location(in: self).x
        haptics?.impactOccurred()
        haptics?.prepare()
        dimKeys(true)
    }

    private func beginMovingCaret(_ touch: UITouch) {
        guard spaceTouch === touch else { return }
        movingCaret = true
        caretX = touch.location(in: self).x
        haptics?.impactOccurred()
        haptics?.prepare()
        dimKeys(true)
    }

    /// All but the space bar, while it moves something.
    private func dimKeys(_ dim: Bool) {
        cells.forEach { if !$0.isSpace { $0.alpha = dim ? Self.caretDim : 1 } }
        sideColumn.alpha = dim ? Self.caretDim : 1
    }

    private func endSpace() {
        spaceTimer?.invalidate()
        spaceTimer = nil
        spaceTouch = nil
        if pointingWords {
            pointingWords = false
            dimKeys(false)
            onEndPointing?()
            return
        }
        guard movingCaret else { return }
        movingCaret = false
        dimKeys(false)
    }

    /// A key pressed while space is still down: the space came first, so it goes in first.
    private func flushSpace() {
        guard let touch = spaceTouch, !movingCaret, !pointingWords, let at = presses.firstIndex(where: { $0.touch === touch }) else { return }
        let press = presses.remove(at: at)
        endSpace()
        setPressed(press.cell, false, diagnosticID: press.diagnosticID)
        type(press.cell, nil, nil, diagnosticID: press.diagnosticID)
    }

    // MARK: Holding a letter of the top row types its digit, and a mark beside space another mark

    /// 1 to 0 for q to p, ？ and ！ for the comma and the full stop; nil for any other key.
    private func heldCharacter(of cell: KeyCell) -> Character? {
        guard !symbols, !showsGrid, case let .key(.text(text)) = cell.action else { return nil }
        if let mark = Self.heldMarks[text] { return mark }
        guard let at = Array("qwertyuiop").firstIndex(where: { String($0) == text.lowercased() }) else { return nil }
        return Array("1234567890")[at]
    }

    private func beginCharacterHold(_ cell: KeyCell) {
        guard let digit = heldCharacter(of: cell) else { return }
        characterTimer = Timer.scheduledTimer(withTimeInterval: Self.digitHold, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.characterTimer = nil
            self.haptics?.impactOccurred()
            self.haptics?.prepare()
            if !self.popup.isHidden { self.popup.text = String(digit) }
            self.onHeldCharacter?(digit)
        }
    }

    /// Another key, or the finger lifting: the letter stays.
    private func endCharacterHold() {
        characterTimer?.invalidate()
        characterTimer = nil
    }

    /// The pinyin has the marks' place while composing, so 分隔 held ends the word with a mark.
    private func beginPunctuationHold() {
        beginKeyHold(.punctuation) { [weak self] in self?.composing == true }
    }

    /// 123 held on the full keyboard opens the emoji, which have no key there.
    private func opensEmoji(_ cell: KeyCell) -> Bool {
        if case .symbols = cell.action { return !symbols && !showsGrid }
        return false
    }

    /// Does [key] once the finger has stayed; lifting it then does nothing more.
    private func beginKeyHold(_ key: Key, while valid: @escaping () -> Bool = { true }) {
        heldKeyDone = false
        holdTimer?.invalidate()
        holdTimer = Timer.scheduledTimer(withTimeInterval: Self.keyHold, repeats: false) { [weak self] _ in
            guard let self, valid() else { return }
            self.heldKeyDone = true
            self.haptics?.impactOccurred()
            self.haptics?.prepare()
            self.onKey?(key)
        }
    }

    // MARK: Holding the language key picks the layout

    private func beginLanguageHold(_ touch: UITouch, _ cell: KeyCell) {
        layoutTouch = touch
        layoutTimer?.invalidate()
        layoutTimer = Timer.scheduledTimer(withTimeInterval: Self.layoutHold, repeats: false) { [weak self] _ in
            self?.showLayoutMenu(over: cell, touch)
        }
    }

    private func showLayoutMenu(over cell: KeyCell, _ touch: UITouch) {
        guard layoutTouch === touch else { return }
        onLayoutMenu?()
        haptics?.impactOccurred()
        haptics?.prepare()
        layoutMenu.arrangedSubviews.forEach { $0.removeFromSuperview() }
        layoutMenu.axis = .horizontal
        layoutMenu.distribution = .fillEqually
        layoutMenu.spacing = 4
        layoutMenu.layoutMargins = UIEdgeInsets(top: 4, left: 4, bottom: 4, right: 4)
        layoutMenu.isLayoutMarginsRelativeArrangement = true
        layoutMenu.backgroundColor = Self.letterKey
        layoutMenu.layer.cornerRadius = Self.cornerRadius + 2
        layoutMenu.layer.shadowColor = UIColor.black.cgColor
        layoutMenu.layer.shadowOpacity = 0.25
        layoutMenu.layer.shadowRadius = 6
        layoutMenu.layer.shadowOffset = CGSize(width: 0, height: 2)
        // The other layout comes first, under the finger: holding and letting go changes to it.
        for title in nineKey ? ["全键盘", "九宫格"] : ["九宫格", "全键盘"] {
            let label = UILabel()
            label.text = title
            label.textAlignment = .center
            label.font = .systemFont(ofSize: 16)
            label.layer.cornerRadius = Self.cornerRadius
            label.layer.masksToBounds = true
            layoutMenu.addArrangedSubview(label)
        }
        let width: CGFloat = 176, height: CGFloat = 48
        let x = min(max(cell.frame.minX, 4), bounds.width - width - 4)
        layoutMenu.frame = CGRect(x: x, y: max(cell.frame.minY - height - 6, 0), width: width, height: height)
        layoutMenu.isHidden = false
        addSubview(layoutMenu)
        bringSubviewToFront(layoutMenu)
        popup.isHidden = true
        moveLayoutChoice(touch)
    }

    private func moveLayoutChoice(_ touch: UITouch) {
        guard !layoutMenu.isHidden, layoutMenu.superview != nil else { return }
        let x = touch.location(in: self).x
        let first = x < layoutMenu.frame.midX
        let choice = first != nineKey
        guard layoutChoice != choice || layoutChoice == nil else { return }
        layoutChoice = choice
        for (index, view) in layoutMenu.arrangedSubviews.enumerated() {
            guard let label = view as? UILabel else { continue }
            let picked = (index == 0) == first
            label.backgroundColor = picked ? Palette.solid : .clear
            label.textColor = picked ? Palette.onSolid : .label
        }
    }

    /// Shows the hint over the language key until the next touch, or for a few seconds.
    func showLayoutHint() {
        hideLayoutHint()
        let hint = LayoutHintView(text: nineKey ? "长按切换全键盘" : "长按切换九宫格")
        layoutHint = hint
        addSubview(hint)
        placeLayoutHint()
        UIAccessibility.post(notification: .announcement, argument: hint.text)
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self, weak hint] in
            guard let self, let hint, self.layoutHint === hint else { return }
            self.hideLayoutHint()
        }
    }

    func hideLayoutHint() {
        layoutHint?.removeFromSuperview()
        layoutHint = nil
    }

    private func placeGlobeButton() {
        guard let cell = globeCell else {
            globeButton.isHidden = true
            return
        }
        globeButton.isHidden = false
        globeButton.frame = cell.frame
        bringSubviewToFront(globeButton)
    }

    private var globeCell: KeyCell? {
        cells.first { if case .globe = $0.action { return true } else { return false } }
    }

    @objc private func globeDown() {
        hideLayoutHint()
        flushSpace()
        haptics?.impactOccurred()
        if let globeCell { setPressed(globeCell, true) }
    }

    @objc private func globeUp() {
        if let globeCell { setPressed(globeCell, false) }
    }

    private func placeLayoutHint() {
        guard let hint = layoutHint else { return }
        guard let cell = cells.first(where: { if case .key(.language) = $0.action { return true } else { return false } }) else {
            hint.isHidden = true
            return
        }
        hint.isHidden = false
        hint.point(at: cell.frame, within: bounds)
        bringSubviewToFront(hint)
    }

    /// The layout picked, or nil when the key was only tapped.
    private func endLanguageHold() -> Bool? {
        layoutTimer?.invalidate()
        layoutTimer = nil
        layoutTouch = nil
        let shown = layoutMenu.superview != nil && !layoutMenu.isHidden
        let choice = layoutChoice
        layoutChoice = nil
        layoutMenu.isHidden = true
        layoutMenu.removeFromSuperview()
        return shown ? (choice ?? nineKey) : nil
    }

    /// Sliding up from the delete key, after holding it or not, deletes the line instead.
    private func moveDelete(_ touch: UITouch) {
        guard let press = presses.first(where: { $0.touch === touch }) else { return }
        let up = deleteStartY - touch.location(in: self).y > Self.deleteLineSlide
        guard up != deletesLine else { return }
        deletesLine = up
        if up {
            repeatTimer?.invalidate()
            haptics?.impactOccurred()
            haptics?.prepare()
            popup.text = "删除整行"
            popup.font = .systemFont(ofSize: 17)
            popup.backgroundColor = Self.letterKey
            let width: CGFloat = 96
            popup.frame = CGRect(x: min(press.cell.frame.maxX - width, bounds.width - width - 4), y: press.cell.frame.minY - press.cell.frame.height - 8, width: width, height: press.cell.frame.height)
            popup.isHidden = false
            bringSubviewToFront(popup)
        } else {
            popup.isHidden = true
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let touch = deleteTouch, touches.contains(touch) { moveDelete(touch) }
        if let touch = layoutTouch, touches.contains(touch) { moveLayoutChoice(touch) }
        if pointingWords, let touch = spaceTouch, touches.contains(touch) {
            let steps = Int((touch.location(in: self).x - caretX) / Self.wordStep)
            guard steps != 0 else { return }
            caretX += CGFloat(steps) * Self.wordStep
            haptics?.impactOccurred(intensity: 0.5)
            onMovePointer?(steps)
            return
        }
        guard movingCaret, let touch = spaceTouch, touches.contains(touch) else { return }
        let steps = Int((touch.location(in: self).x - caretX) / Self.caretStep)
        guard steps != 0 else { return }
        caretX += CGFloat(steps) * Self.caretStep
        onMoveCaret?(steps)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        hideLayoutHint()
        endCharacterHold()
        // UITouch.timestamp is seconds since system startup; use that same monotonic clock here.
        let began = ProcessInfo.processInfo.systemUptime
        defer {
            let ended = ProcessInfo.processInfo.systemUptime
            onKeyTime?((ended - began) * 1000)
            #if DEBUG || ZN_INTERNAL_PERFORMANCE
            if onStage3Timing != nil { onStage3Timeline?("touchesBegan.end", ended) }
            #endif
        }
        #if DEBUG || ZN_INTERNAL_PERFORMANCE
        if onStage3Timing != nil { onStage3Timeline?("touchesBegan", began) }
        noteDiagnosticTouchesBeganEntry()
        #endif
        for touch in touches {
            let delivery = max(0, began - touch.timestamp)
            onDeliveryTime?(delivery * 1000)
            #if DEBUG || ZN_INTERNAL_PERFORMANCE
            if let onStage3Timing { onStage3Timing(.touchDelivery, delivery * 1000) }
            #endif
        }
        keepDisplayFast()
        flushSpace()
        for touch in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
#if DEBUG || ZN_INTERNAL_PERFORMANCE
            let diagnosticID = beginDiagnosticTouch(touch)
#else
            let diagnosticID: UInt64? = nil
#endif
            #if DEBUG || ZN_INTERNAL_PERFORMANCE
            let layoutStarted = onStage3Timing == nil ? 0 : CACurrentMediaTime()
            #endif
            layoutIfNeeded()
            #if DEBUG || ZN_INTERNAL_PERFORMANCE
            if let onStage3Timing { onStage3Timing(.layout, (CACurrentMediaTime() - layoutStarted) * 1000) }
            #endif
            let point = touch.location(in: self)
            #if DEBUG || ZN_INTERNAL_PERFORMANCE
            let hitStarted = onStage3Timing == nil ? 0 : CACurrentMediaTime()
            #endif
            guard let nearest = cell(at: point) else {
                #if DEBUG || ZN_INTERNAL_PERFORMANCE
                noteDiagnosticHit(touch, diagnosticID: diagnosticID, hit: false)
                if let onStage3Timing { onStage3Timing(.hitAndSelection, (CACurrentMediaTime() - hitStarted) * 1000) }
                #endif
                continue
            }
#if DEBUG || ZN_INTERNAL_PERFORMANCE
            noteDiagnosticHit(touch, diagnosticID: diagnosticID, hit: true)
#endif
            let (cell, tap, sample) = resolve(nearest, point)
#if DEBUG || ZN_INTERNAL_PERFORMANCE
            noteDiagnosticResolve(touch, diagnosticID: diagnosticID)
#endif
            #if DEBUG || ZN_INTERNAL_PERFORMANCE
            if let onStage3Timing { onStage3Timing(.hitAndSelection, (CACurrentMediaTime() - hitStarted) * 1000) }
            #endif
            presses.append((touch, cell, diagnosticID, touch.timestamp))
            setPressed(cell, true, diagnosticID: diagnosticID)
            #if DEBUG || ZN_INTERNAL_PERFORMANCE
            if let onStage3Timing {
                let pressedAt = ProcessInfo.processInfo.systemUptime
                onStage3Timing(.touchToPressed, max(0, pressedAt - began) * 1000)
                onStage3Timeline?("setPressed", pressedAt)
            }
            #endif
            haptics?.impactOccurred()
            haptics?.prepare()
            if playsSound { AudioServicesPlaySystemSound(1104) }
            showPopup(over: cell)
            // The pressed key and its bubble go to the screen now, before the letter's work
            // (candidates, the field), so a touch shows at once however long that takes.
            #if DEBUG || ZN_INTERNAL_PERFORMANCE
            let flushStarted = onStage3Timing == nil ? 0 : CACurrentMediaTime()
            #endif
            CATransaction.flush()
            #if DEBUG || ZN_INTERNAL_PERFORMANCE
            if let onStage3Timing { onStage3Timing(.transactionFlush, (CACurrentMediaTime() - flushStarted) * 1000) }
            #endif
            // The key is settled as the finger lands, so the letter need not wait for it to lift.
            // Space waits: held down, it moves the caret instead.
            if case .key(.language) = cell.action { beginLanguageHold(touch, cell) }
            if case .key(.separator) = cell.action { beginPunctuationHold() }
            if opensEmoji(cell) { beginKeyHold(.emoji) }
            if cell.isSpace {
                beginSpace(touch)
            } else if cell.isLetterOrSpace {
                type(cell, tap, sample, diagnosticID: diagnosticID)
                endCharacterHold()
                beginCharacterHold(cell)
            }
            if case .key(.backspace) = cell.action {
                deleteTouch = touch
                deleteStartY = point.y
                deletesLine = false
                onKey?(.backspace)
                repeatTimer?.invalidate()
                repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
                    self?.repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { _ in self?.onKey?(.backspace) }
                }
            }
        }
    }

    /// A symbol or a space goes back to the letters; digits stay, as they often come in a run.
    private func endsSymbols(_ key: Key) -> Bool {
        switch key {
        case let .text(text): return !text.allSatisfy(\.isNumber)
        case .literal, .space: return true
        default: return false
        }
    }

    private func type(_ cell: KeyCell, _ tap: [Float]?, _ sample: TypingLearner.Sample?, diagnosticID: UInt64? = nil) {
        guard case let .key(key) = cell.action else { return }
        if case let .text(text) = key {
#if DEBUG || ZN_INTERNAL_PERFORMANCE
            let isLetter = !text.isEmpty && text.allSatisfy(\.isLetter)
#endif
            if let onLetter {
#if DEBUG || ZN_INTERNAL_PERFORMANCE
                if isLetter { noteDiagnosticLetterAction(diagnosticID) }
#endif
                onLetter(text, tap, sample)
#if DEBUG || ZN_INTERNAL_PERFORMANCE
                if isLetter { noteDiagnosticLetterCallbackReturned(diagnosticID) }
#endif
            } else {
#if DEBUG || ZN_INTERNAL_PERFORMANCE
                noteDiagnosticMissingHandler(diagnosticID)
#endif
            }
        } else if case .letters = key {
#if DEBUG || ZN_INTERNAL_PERFORMANCE
            noteDiagnosticLetterAction(diagnosticID)
#endif
            if let onKey {
                onKey(key)
#if DEBUG || ZN_INTERNAL_PERFORMANCE
                noteDiagnosticLetterCallbackReturned(diagnosticID)
#endif
            } else {
#if DEBUG || ZN_INTERNAL_PERFORMANCE
                noteDiagnosticMissingHandler(diagnosticID)
#endif
            }
        } else {
            onKey?(key)
        }
        var typedLetter = false
        if case .text = key { typedLetter = true }
        if case .letters = key { typedLetter = true }
        if typedLetter, shiftState.consumeLetter() {
            rebuild()
        }
        if symbols, endsSymbols(key) {
            symbols = false
            moreSymbols = false
            rebuild()
        }
    }

    /// The key is the one the finger came down on, so rolling off it does not change it.
    private func release(_ press: Press, _ event: UIEvent?) {
        let cell = press.cell
        setPressed(cell, false, diagnosticID: press.diagnosticID)
        if cell.isSpace, press.touch === spaceTouch {
            let moved = movingCaret || pointingWords
            endSpace()
            if !moved { type(cell, nil, nil) }
            return
        }
        switch cell.action {
        case .key(.backspace):
            repeatTimer?.invalidate()
            if press.touch === deleteTouch {
                deleteTouch = nil
                popup.font = .systemFont(ofSize: 30)
                if deletesLine {
                    deletesLine = false
                    onKey?(.deleteLine)
                }
            }
        case .key(.text), .key(.literal), .key(.space), .key(.digit), .key(.letters):
            break
        case .key(.language):
            if press.touch === layoutTouch, let nine = endLanguageHold() {
                if nine != nineKey { onChooseLayout?(nine) }
                return
            }
            gridPage = .main
            onKey?(.language)
        case let .grid(page):
            gridPage = page
            rebuild()
        case .key(.separator), .key(.punctuation):
            holdTimer?.invalidate()
            // Held, it has done its work already, and became the marks key under the finger.
            if heldKeyDone {
                heldKeyDone = false
            } else if case let .key(key) = cell.action {
                onKey?(key)
            }
        case let .key(key):
            onKey?(key)
        case .shift:
            let wasLocked = shiftState.mode == .locked
            shiftState.shiftTapped(beganAt: press.beganAt, endedAt: ProcessInfo.processInfo.systemUptime)
            if wasLocked { onCapsLockReleased?() }
            rebuild()
        case .symbols:
            holdTimer?.invalidate()
            if heldKeyDone {
                heldKeyDone = false
                return
            }
            symbols.toggle()
            moreSymbols = false
            rebuild()
        case .moreSymbols:
            if showsGrid { symbols = true }
            moreSymbols.toggle()
            rebuild()
        case .globe:
            // Only a touch beside the key comes here; one on it goes to globeButton.
            onKey?(.nextKeyboard)
        }
    }

    private func setPressed(_ cell: KeyCell, _ pressed: Bool, diagnosticID: UInt64? = nil) {
        cell.layer.backgroundColor = Self.fill(of: cell, pressed: pressed).resolvedColor(with: traitCollection).cgColor
#if DEBUG || ZN_INTERNAL_PERFORMANCE
        noteDiagnosticPressed(diagnosticID, pressed: pressed)
#endif
    }

    private func showPopup(over cell: KeyCell) {
        guard showsPopup, !showsGrid, cell.icon == nil, cell.isLetterOrSpace, let text = cell.text, !text.isEmpty, text != "space" else { return }
        popup.text = text
        popup.backgroundColor = Self.letterKey
        popup.frame = CGRect(x: cell.frame.minX - 4, y: cell.frame.minY - cell.frame.height - 8, width: cell.frame.width + 8, height: cell.frame.height + 4)
        popup.isHidden = false
        bringSubviewToFront(popup)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        #if DEBUG || ZN_INTERNAL_PERFORMANCE
        let endedStarted = onStage3Timing == nil ? 0 : CACurrentMediaTime()
        #endif
        finish(touches, event)
        #if DEBUG || ZN_INTERNAL_PERFORMANCE
        touches.forEach { endDiagnosticTouch($0, cancelled: false) }
        if let onStage3Timing { onStage3Timing(.touchEnd, (CACurrentMediaTime() - endedStarted) * 1000) }
        #endif
    }

    /// iOS cancels a touch when a system gesture claims it; the key was still pressed.
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        #if DEBUG || ZN_INTERNAL_PERFORMANCE
        touches.forEach { noteDiagnosticCancellationStarted($0) }
        let cancelledStarted = onStage3Timing == nil ? 0 : CACurrentMediaTime()
        #endif
        finishCancelledShiftTouches(touches)
        finish(touches, event)
        #if DEBUG || ZN_INTERNAL_PERFORMANCE
        touches.forEach { endDiagnosticTouch($0, cancelled: true) }
        if let onStage3Timing { onStage3Timing(.touchEnd, (CACurrentMediaTime() - cancelledStarted) * 1000) }
        #endif
    }

    private func finish(_ touches: Set<UITouch>, _ event: UIEvent?) {
        endCharacterHold()
        let done = presses.filter { touches.contains($0.touch) }
        presses.removeAll { touches.contains($0.touch) }
        done.forEach { release($0, event) }
        if presses.isEmpty { popup.isHidden = true }
    }

    /// Shift is the only key whose action waits for release. A cancelled Shift must therefore be
    /// removed here before the shared finish/release path, which still handles all other keys.
    private func finishCancelledShiftTouches(_ touches: Set<UITouch>) {
        let cancelled = presses.filter { press in
            guard touches.contains(press.touch) else { return false }
            if case .shift = press.cell.action { return true }
            return false
        }
        guard !cancelled.isEmpty else { return }
        presses.removeAll { press in cancelled.contains { $0.touch === press.touch } }
        cancelled.forEach {
            shiftState.shiftCancelled()
            setPressed($0.cell, false, diagnosticID: $0.diagnosticID)
        }
        if presses.isEmpty { popup.isHidden = true }
    }

    /// A little above the top row counts as the top row, not as the candidate above it.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        point.y >= -Self.hitOverhang && point.y < bounds.height && point.x >= 0 && point.x < bounds.width
    }

#if DEBUG || ZN_INTERNAL_PERFORMANCE
    private func beginDiagnosticTouch(_ touch: UITouch) -> UInt64? {
        guard diagnosticWindowActive else { return nil }
        let key = ObjectIdentifier(touch)
        // A duplicate began callback must not inflate the active count or overlap count.
        if activeDiagnosticTouchIDs.contains(key) {
            return diagnosticTouches[key]?.id
        }
        if !activeDiagnosticTouchIDs.isEmpty { diagnosticTotals[16] += 1 }
        activeDiagnosticTouchIDs.insert(key)
        diagnosticTotals[14] = activeDiagnosticTouchIDs.count
        diagnosticTotals[15] = max(diagnosticTotals[15], diagnosticTotals[14])
        nextDiagnosticID &+= 1
        let id = nextDiagnosticID
        let bin = diagnosticBin(for: touch.location(in: self))
        if diagnosticTouches.count >= 16,
           let oldest = diagnosticTouches.min(by: { $0.value.id < $1.value.id })?.key {
            if let removed = diagnosticTouches.removeValue(forKey: oldest) { diagnosticTouchIDs.removeValue(forKey: removed.id) }
            diagnosticTotals[12] += 1
        }
        diagnosticTotals[0] += 1
        diagnosticBins[bin] += 1
        diagnosticTouches[key] = DiagnosticTouch(id: id, phase: "began", bin: bin)
        diagnosticTouchIDs[id] = key
        return id
    }

    private func noteDiagnosticTouchesBeganEntry() {
        guard onStage3Timeline != nil || onStage3Timing != nil else { return }
        diagnosticTotals[11] += 1
    }

    private func noteDiagnosticHit(_ touch: UITouch, diagnosticID: UInt64?, hit: Bool) {
        guard diagnosticID != nil else { return }
        diagnosticTotals[hit ? 1 : 2] += 1
        guard var state = diagnosticTouches[ObjectIdentifier(touch)] else { return }
        state.phase = hit ? "hit" : "miss"
        state.hit = hit
        diagnosticTouches[ObjectIdentifier(touch)] = state
    }

    private func noteDiagnosticResolve(_ touch: UITouch, diagnosticID: UInt64?) {
        guard diagnosticID != nil else { return }
        diagnosticTotals[3] += 1
        guard var state = diagnosticTouches[ObjectIdentifier(touch)] else { return }
        state.phase = "resolved"
        state.resolved = true
        diagnosticTouches[ObjectIdentifier(touch)] = state
    }

    private func noteDiagnosticPressed(_ id: UInt64?, pressed: Bool) {
        guard let id else { return }
        diagnosticTotals[pressed ? 4 : 5] += 1
        if let key = diagnosticTouchIDs[id], var state = diagnosticTouches[key] {
            state.phase = pressed ? "pressed" : "released"
            state.pressed = pressed
            state.pressedAtLeastOnce = state.pressedAtLeastOnce || pressed
            diagnosticTouches[key] = state
        }
    }

    private func noteDiagnosticLetterAction(_ id: UInt64?) {
        guard let id else { return }
        diagnosticTotals[6] += 1
        if let key = diagnosticTouchIDs[id], var state = diagnosticTouches[key] {
            state.phase = "letterAction"
            state.letterAction = true
            diagnosticTouches[key] = state
        }
    }

    private func noteDiagnosticLetterCallbackReturned(_ id: UInt64?) {
        guard let id else { return }
        diagnosticTotals[7] += 1
        if let key = diagnosticTouchIDs[id], var state = diagnosticTouches[key] {
            state.phase = "letterCallbackReturned"
            state.callbackReturned = true
            diagnosticTouches[key] = state
        }
    }

    private func noteDiagnosticMissingHandler(_ id: UInt64?) {
        guard id != nil else { return }
        diagnosticTotals[13] += 1
        if let id, let key = diagnosticTouchIDs[id], var state = diagnosticTouches[key] {
            state.actionHandlerMissing = true
            diagnosticTouches[key] = state
        }
    }

    private func endDiagnosticTouch(_ touch: UITouch, cancelled: Bool) {
        let key = ObjectIdentifier(touch)
        // Only a touch observed in this diagnostic window can be released. This makes duplicate
        // end/cancel delivery idempotent and prevents the current count from becoming negative.
        guard activeDiagnosticTouchIDs.remove(key) != nil else { return }
        diagnosticTotals[14] = activeDiagnosticTouchIDs.count
        let state = diagnosticTouches.removeValue(forKey: key)
        if let state { diagnosticTouchIDs.removeValue(forKey: state.id) }
        diagnosticTotals[cancelled ? 9 : 8] += 1
        guard let state else {
            recordDiagnosticTotals()
            return
        }
        let result = cancelled ? "cancel" : "ended"
        let context = "space=\(spaceTouch === touch) delete=\(deleteTouch === touch) layout=\(layoutTouch === touch) movingCaret=\(movingCaret) pointingWords=\(pointingWords) deletesLine=\(deletesLine)"
        let phase = state.phaseAtCancel ?? state.phase
        let cancelContext = state.contextAtCancel ?? context
        recordDiagnostic("touch.\(state.id).\(result) phase=\(phase) finalPhase=\(state.phase) hit=\(state.hit) resolved=\(state.resolved) pressed=\(state.pressedAtLeastOnce) letterAction=\(state.letterAction) callbackReturned=\(state.callbackReturned) handlerMissing=\(state.actionHandlerMissing) bin=\(state.bin) context=\(cancelContext) cancelReason=UIKitUnavailable")
        recordDiagnosticTotals()
    }

    private func noteDiagnosticCancellationStarted(_ touch: UITouch) {
        guard var state = diagnosticTouches[ObjectIdentifier(touch)] else { return }
        state.phaseAtCancel = state.phase
        state.contextAtCancel = "space=\(spaceTouch === touch) delete=\(deleteTouch === touch) layout=\(layoutTouch === touch) movingCaret=\(movingCaret) pointingWords=\(pointingWords) deletesLine=\(deletesLine)"
        diagnosticTouches[ObjectIdentifier(touch)] = state
    }

    /// Four rows by three columns, plus four outside-edge bins. Raw coordinates are discarded.
    private func diagnosticBin(for point: CGPoint) -> Int {
        if point.x < 0 { return 12 }
        if point.x >= bounds.width { return 13 }
        if point.y < 0 { return 14 }
        if point.y >= bounds.height { return 15 }
        let column = min(2, max(0, Int(point.x / max(bounds.width, 1) * 3)))
        let row = min(3, max(0, Int(point.y / max(bounds.height, 1) * 4)))
        return row * 3 + column
    }

    private func recordDiagnostic(_ event: String) {
        onStage3Timeline?(event, ProcessInfo.processInfo.systemUptime)
    }

    private func recordDiagnosticTotals() {
        let bins = diagnosticBins.enumerated().map { "\($0.offset):\($0.element)" }.joined(separator: ",")
        let invariants = "beginHitMiss=\(diagnosticTotals[0] == diagnosticTotals[1] + diagnosticTotals[2]) hitResolve=\(diagnosticTotals[1] == diagnosticTotals[3]) hitPressed=\(diagnosticTotals[1] == diagnosticTotals[4]) letterCallback=\(diagnosticTotals[6] == diagnosticTotals[7] + diagnosticTotals[13]) endRange=\(diagnosticTotals[8] + diagnosticTotals[9] <= diagnosticTotals[0])"
        let lifecycleInvariant = diagnosticTotals[14] == activeDiagnosticTouchIDs.count
            && diagnosticTotals[14] >= 0
            && diagnosticTotals[15] >= diagnosticTotals[14]
        recordDiagnostic("diag.totals scope=Stage3OptInWindow beganTouches=\(diagnosticTotals[0]) hit=\(diagnosticTotals[1]) miss=\(diagnosticTotals[2]) resolve=\(diagnosticTotals[3]) pressedOn=\(diagnosticTotals[4]) pressedOff=\(diagnosticTotals[5]) letterAction=\(diagnosticTotals[6]) letterCallbackReturned=\(diagnosticTotals[7]) endedTouches=\(diagnosticTotals[8]) cancelledTouches=\(diagnosticTotals[9]) rebuildDuringTouch=\(diagnosticTotals[10]) beganCalls=\(diagnosticTotals[11]) traceEvicted=\(diagnosticTotals[12]) actionHandlerMissing=\(diagnosticTotals[13]) activeTouchesCurrent=\(diagnosticTotals[14]) activeTouchesPeak=\(diagnosticTotals[15]) overlapTouchBeganCount=\(diagnosticTotals[16]) rebuildWhilePressedCount=\(diagnosticTotals[17]) invariants=\(invariants),activeLifecycle=\(lifecycleInvariant) bins=\(bins)")
    }

    /// Read-only, de-duplicated geometry and visible sibling overlay report.
    private func recordDiagnosticGeometry() {
        guard onStage3Timeline != nil || onStage3Timing != nil else { return }
        var hasher = Hasher()
        func add(_ rect: CGRect) {
            hasher.combine(Double(rect.minX).bitPattern)
            hasher.combine(Double(rect.minY).bitPattern)
            hasher.combine(Double(rect.width).bitPattern)
            hasher.combine(Double(rect.height).bitPattern)
        }
        add(frame)
        add(bounds)
        hasher.combine(isUserInteractionEnabled)
        hasher.combine(isHidden)
        hasher.combine(Double(alpha).bitPattern)
        hasher.combine(cells.count)
        for cell in cells { add(cell.frame) }
        for sibling in superview?.subviews ?? [] where sibling !== self && !sibling.isHidden && sibling.alpha > 0 && sibling.frame.intersects(frame) {
            add(sibling.frame)
            hasher.combine(sibling.isUserInteractionEnabled)
            hasher.combine(Double(sibling.alpha).bitPattern)
        }
        let signature = hasher.finalize()
        guard signature != lastDiagnosticGeometrySignature else { return }
        lastDiagnosticGeometrySignature = signature

        let rect = { (r: CGRect) in "\(r.minX.rounded()),\(r.minY.rounded()),\(r.width.rounded()),\(r.height.rounded())" }
        let rowRanges: String
        if !grid.isEmpty {
            let gridRows = Set(grid.map { $0.row }).sorted()
            rowRanges = gridRows.map { row in
                let items = grid.filter { $0.row == row }
                let minY = items.map { $0.cell.frame.minY }.min() ?? 0
                let maxY = items.map { $0.cell.frame.maxY }.max() ?? 0
                let minX = items.map { $0.cell.frame.minX }.min() ?? 0
                let maxX = items.map { $0.cell.frame.maxX }.max() ?? 0
                return "r\(row)=\(minX.rounded())...\(maxX.rounded())/\(minY.rounded())...\(maxY.rounded())"
            }.joined(separator: ";")
        } else {
            rowRanges = rows.enumerated().map { index, row in
                let minY = row.map { $0.cell.frame.minY }.min() ?? 0
                let maxY = row.map { $0.cell.frame.maxY }.max() ?? 0
                let minX = row.map { $0.cell.frame.minX }.min() ?? 0
                let maxX = row.map { $0.cell.frame.maxX }.max() ?? 0
                return "r\(index)=\(minX.rounded())...\(maxX.rounded())/\(minY.rounded())...\(maxY.rounded())"
            }.joined(separator: ";")
        }
        let selfIndex = superview?.subviews.firstIndex(of: self) ?? -1
        let overlays = (superview?.subviews ?? []).enumerated().compactMap { index, view -> String? in
            guard view !== self, !view.isHidden, view.alpha > 0, view.frame.intersects(frame) else { return nil }
            return "\(index):\(Swift.type(of: view))#\(view.isUserInteractionEnabled ? 1 : 0):alpha=\(view.alpha):above=\(index > selfIndex)=\(rect(view.frame))"
        }.joined(separator: ";")
        let outOfBounds = cells.filter { !$0.frame.intersects(bounds) || !bounds.contains($0.frame) }.count
        let cellFrames = cells.map { rect($0.frame) }.joined(separator: ";")
        let snapshot = "frame=\(rect(frame)) bounds=\(rect(bounds)) hitRegion=0..<\(bounds.width.rounded())/y:-\(Self.hitOverhang)...\(bounds.height.rounded()) interaction=\(isUserInteractionEnabled) hidden=\(isHidden) alpha=\(alpha) rows=\(rowRanges) cells=\(cells.count)[\(cellFrames)] outOfBounds=\(outOfBounds) visibleSiblings=\(overlays)"
        var overlapCount = 0
        if cells.count > 1 {
            for i in 0..<(cells.count - 1) {
                for j in (i + 1)..<cells.count where cells[i].frame.intersects(cells[j].frame) { overlapCount += 1 }
            }
        }
        recordDiagnostic("geometry \(snapshot) cellOverlaps=\(overlapCount)")
    }
#endif
}

#if DEBUG || ZN_INTERNAL_PERFORMANCE
/// Opt-in, text-free Stage 3 timings. Only the main thread writes; reporting sorts a value snapshot off it.
final class Stage3Timing {
    enum Metric: String, CaseIterable {
        case touchBegin, touchEnd, touchDelivery, touchToPressed, layout, transactionFlush
        case hitAndSelection, touchCosts, touchDecode, touchLearn, candidateRefresh, candidatePlacement
    }

    struct Entry: Sendable {
        let name: String
        let count: Int
        let maximum: Double
        let samples: [Double]
    }

    struct Snapshot: Sendable {
        let window: String
        let entries: [Entry]
        let timeline: [TimelineEntry]
    }

    struct TimelineEntry: Sendable {
        let event: String
        let uptime: TimeInterval
    }

    private struct Series {
        var samples: [Double] = []
        var count = 0
        var cursor = 0
        var maximum = 0.0

        mutating func add(_ milliseconds: Double) {
            count += 1
            maximum = max(maximum, milliseconds)
            if samples.count < 256 { samples.append(milliseconds) }
            else { samples[cursor] = milliseconds; cursor = (cursor + 1) % 256 }
        }
    }

    private let window = UUID().uuidString
    private var series: [Metric: Series] = [:]
    private struct TimelineMark {
        let event: String
        let uptime: TimeInterval
    }
    private var timeline: [TimelineMark] = []
    private var nextTimelineIndex = 0
    private let maxTimelineMarks = 512

    func add(_ metric: Metric, milliseconds: Double) {
        guard milliseconds.isFinite, milliseconds >= 0 else { return }
        series[metric, default: Series()].add(milliseconds)
    }

    func mark(_ event: String, at uptime: TimeInterval) {
        guard uptime.isFinite, uptime >= 0 else { return }
        let mark = TimelineMark(event: event, uptime: uptime)
        if timeline.count < maxTimelineMarks {
            timeline.append(mark)
        } else {
            timeline[nextTimelineIndex] = mark
            nextTimelineIndex = (nextTimelineIndex + 1) % maxTimelineMarks
        }
    }

    func snapshot() -> Snapshot {
        Snapshot(window: window, entries: Metric.allCases.compactMap { metric in
            guard let value = series[metric] else { return nil }
            return Entry(name: metric.rawValue, count: value.count, maximum: value.maximum, samples: value.samples)
        }, timeline: timeline.map { TimelineEntry(event: $0.event, uptime: $0.uptime) })
    }

    static func report(_ snapshot: Snapshot) -> String {
        let lines = snapshot.entries.map { entry in
            let sorted = entry.samples.sorted()
            func percentile(_ fraction: Double) -> Double {
                sorted[max(0, Int(ceil(fraction * Double(sorted.count))) - 1)]
            }
            return "\(entry.name) n=\(entry.count) retained=\(sorted.count) P50=\(percentile(0.5)) P95=\(percentile(0.95)) P99=\(percentile(0.99)) max=\(entry.maximum) ms"
        }
        let marks = snapshot.timeline.sorted { $0.uptime < $1.uptime }.map {
            "timeline uptime=\($0.uptime) event=\($0.event)"
        }
        return (["window=\(snapshot.window) cumulative counts/max; percentiles=latest256",
                 "timeline clock=systemUptime retained=\(marks.count)"] + lines + marks).joined(separator: "\n")
    }
}
#endif

/// A solid bubble with a tail pointing down at a key. Touches go through it to the keys.
private final class LayoutHintView: UIView {
    private let label = UILabel()
    private let bubble = UIView()
    private let tail = UIView()
    var text: String? { label.text }

    init(text: String) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        label.text = text
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.textColor = Palette.onSolid
        label.textAlignment = .center
        tail.backgroundColor = Palette.solid
        bubble.backgroundColor = Palette.solid
        bubble.layer.cornerRadius = 9
        addSubview(tail)
        addSubview(bubble)
        bubble.addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("no storyboards") }

    func point(at key: CGRect, within bounds: CGRect) {
        let width = ceil(label.intrinsicContentSize.width) + 24, height: CGFloat = 34
        let x = min(max(key.midX - width / 2, 6), bounds.width - width - 6)
        frame = CGRect(x: x, y: key.minY - height - 8, width: width, height: height)
        bubble.frame = self.bounds
        label.frame = bubble.bounds
        tail.transform = .identity
        tail.frame = CGRect(x: key.midX - x - 6, y: height - 8, width: 12, height: 12)
        tail.transform = CGAffineTransform(rotationAngle: .pi / 4)
    }
}

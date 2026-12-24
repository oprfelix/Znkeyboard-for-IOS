import Foundation

/// The text field the keyboard types into; the extension's UITextDocumentProxy behind it.
public protocol TextTarget: AnyObject {
    var textBeforeCaret: String? { get }
    /// The letters being composed, shown in the field and replaced by the next commit.
    func setMarkedText(_ text: String)
    /// Replaces any marked text.
    func commitText(_ text: String)
    /// [text] is picked for the first letters and the rest are still being composed.
    func pickText(_ text: String)
    func deleteBackward()
}

/// What the keyboard is doing, apart from any view: every key press goes in here and the bar is
/// drawn from what comes out. The rules follow ZnKeyboardInputMethodService.kt.
public final class KeyboardSession {
    public enum Language { case chinese, english }

    /// The word being changed: [part] is -1 while choosing which.
    struct Fix {
        var part: Int
        var options: [Word]
    }

    public static let hintDuration: TimeInterval = 2.5
    private static let maxPredictions = 16
    private static let doubleSpaceWindow: TimeInterval = 0.7
    private static let contextCharacters = 16
    private static let maxSpellings = 12
    private static let punctuationOffer = ["，", "。", "？", "！", "、", "：", "；", "…", "“", "”", "（", "）"]
    private static let englishPunctuationOffer = [",", ".", "?", "!", "'", "\"", ":", ";", "-", "(", ")", "@"]
    private static let emojiOffer = "😀😂🤣😊😍🥰😘😎🤔😅😭😢😡👍👎👌🙏👏🤝💪❤️🎉🔥✨✅❌⭐️💯🌹🎁📦📮💰💵📈📉☎️📱💻📧📅⏰✈️🚢🚚🏠🏭🌏🇨🇳🇺🇸🍵☕️🍚🍺".map(String.init)
    private static let punctuation: [Character: String] = [
        ",": "，", ".": "。", "?": "？", "!": "！", ":": "：", ";": "；", "(": "（", ")": "）",
    ]

    private let decoderState: DecodingState
    private let lexicon: PinyinLexicon
    private let english: EnglishWords?
    public let learner: PinyinLearner
    private weak var target: TextTarget?

    public private(set) var language: Language = .chinese
    public private(set) var composing = ""
    public private(set) var candidates: [PinyinEngine.Candidate] = []
    public private(set) var predictions: [PinyinLearner.Prediction] = []
    public private(set) var expanded = false
    /// Where letters go while editing the pinyin of a long sentence; nil when not editing it.
    public private(set) var editCaret: Int?
    /// A short note for the bar, shown instead of the pinyin until [clearHint].
    public private(set) var hint: String?
    /// Two quick spaces type a full stop.
    public var doubleSpacePeriod = true
    /// Called whenever anything the bar shows has changed.
    public var onChange: (() -> Void)?
    /// Chinese is typed as digits on 9 keys.
    public var nineKey = false {
        didSet { if nineKey != oldValue { commitRaw() } }
    }
    /// What the digits could spell, for the row above the candidates.
    public private(set) var spellings: [String] = []
    /// The spelling now locked, while the row can still change it.
    public private(set) var spellingIndex: Int?
    private var spellingBase: String?
    private var nineKeyDisplay = ""
    /// What the row lists instead of candidates, and whether it stays open for more picks.
    private var offer: [String]?
    private var offerStays = false
    /// The mark shown in the field and marked in the row, until something settles it.
    public private(set) var offerSelection: Int?
    /// How many marks taps on the marks key step through: ，。？！
    private static let markTaps = 4

    private var lastSpace: Date?
    private var fix: Fix?
    /// The word a held space points at while choosing which word to change.
    private var pointedPart: Int?
    private var fixedSentence: PinyinEngine.Candidate?
    private var fieldContext: SentenceDecoder.Context?
    private var englishRun = false
    private var englishWordJustCommitted = false
    private var englishWordsInARow = 0
    private var composingAfterLatin = false
    private let touchLearner: TypingLearner?

    /// One reading of the letters, handed to [decoding].
    private struct Job: Sendable {
        let id: Int
        let created: UInt64
        let inputBegan: UInt64
        let text: String
        let before: (text: String, id: Int)?
        let taps: SentenceDecoder.Taps
        let nineKey: Bool
    }

    private var taps = PinyinTapBuffer()
    private let decoding: DispatchQueue?
    private var nextJob = 0
    private var latestJob: Job?
    private var inputTimingStart: UInt64?
    public func beginInputTiming() { inputTimingStart = RerankPerformance.now() }
    public func endInputTiming() { inputTimingStart = nil }
    private var lifecycle = UUID()
    @_spi(Testing) public var beforeBaseDecode: (@Sendable () -> Void)?
    /// Shared gate keeps obsolete jobs from preparing extra AI hypotheses during settle.
    private let scoreGate = ScoreGate()
    /// AI 整句排序 is on: candidates show in the decoder's order at once, then in the model's
    /// once typing pauses.
    private var model: ModelExecutionCoordinator?
    private var modelBinding: UUID?
    private var attached = true
    private var recoveryTimingStart: UInt64?
    private var rankTimer: Timer?
    private var rankRevision = UUID()
    private var appliedRevision: UUID?
    private var frozenResult: RankResult?
    @_spi(Testing) public var hasDeferredRerank: Bool { frozenResult != nil }
    private var candidateInteractions = Set<UUID>()
    private var presentationID = UUID()
    private var presentedJob: Int?

    public struct SelectionSnapshot {
        fileprivate let interaction: UUID
        fileprivate let presentation: UUID
        fileprivate let binding: UUID?
        fileprivate let job: Int
        fileprivate let index: Int
        fileprivate let candidate: PinyinEngine.Candidate?
    }

    private struct RankResult {
        let binding: UUID
        let revision: UUID
        let jobID: Int
        let text: String
        let whole: Bool
        let candidates: [PinyinEngine.Candidate]
    }
    /// How long the engine took per reading, for the app's 性能诊断 page.
    private let decodeTimes = DecodeTimes()
    public let performance: RerankPerformance
#if DEBUG || ZN_INTERNAL_PERFORMANCE
    /// Optional text-free timeline callback, configured only when internal diagnostics are enabled.
    public var onDiagnosticTimeline: ((String, TimeInterval) -> Void)?
#endif
    /// How long typing must pause before AI 整句排序 runs.
    private static let rankPause: TimeInterval = 0.1
    /// The newest letters whose candidates are not in yet.
    private var waiting: Job?
    private var running: Int?

    /// All one reading of the composition gives the keyboard.
    private struct Reading: Sendable {
        var found: [PinyinEngine.Candidate]
        var started: UInt64 = 0
        var completed: UInt64 = 0
        var rerank: PinyinEngine.RerankInput?
        var whole = false
        var display = ""
        var spellings: [String] = []
    }

    /// The background decode queue owns this state while a read is in flight.
    /// The session borrows it only after settle has synchronized that queue, or in synchronous mode.
    private final class DecodingState: @unchecked Sendable {
        let engine: PinyinEngine
        let lexicon: PinyinLexicon
        let performance: RerankPerformance
        var decoded: (id: Int, reading: Reading)?

        init(_ lexicon: PinyinLexicon, performance: RerankPerformance) {
            self.lexicon = lexicon
            self.performance = performance
            engine = PinyinEngine(lexicon: lexicon)
        }

        func read(_ job: Job, allowsRerank: Bool = false) -> Reading {
            let before = job.before.map { SentenceDecoder.Context(text: $0.text, id: $0.id) }
#if DEBUG || ZN_INTERNAL_PERFORMANCE
            let phasePerformance = SharedSettings.stage3DiagnosticsEnabled ? performance : nil
#else
            let phasePerformance: RerankPerformance? = nil
#endif
            guard job.nineKey else {
                let prepared = engine.prepareCandidates(job.text, before: before, taps: job.taps,
                                                        allowsRerank: allowsRerank, phasePerformance: phasePerformance)
                return Reading(found: prepared.base, rerank: prepared.rerank, whole: prepared.whole)
            }
            let found = engine.nineKeyCandidates(job.text, before: before, phasePerformance: phasePerformance)
            let displayStarted = phasePerformance.map { _ in RerankPerformance.now() }
            let display = NineKey.display(job.text, lexicon, top: found.first)
            if let phasePerformance, let displayStarted { phasePerformance.recordDecodePhase(.nineKeyDisplay, from: displayStarted) }
            let spellingsStarted = phasePerformance.map { _ in RerankPerformance.now() }
            let spellings = Array(NineKey.spellings(job.text, lexicon).prefix(KeyboardSession.maxSpellings))
            if let phasePerformance, let spellingsStarted { phasePerformance.recordDecodePhase(.nineKeySpellings, from: spellingsStarted) }
            return Reading(
                found: found,
                display: display,
                spellings: spellings
            )
        }

    }

    /// Carries only a weak reference. It is established by the owner, never reassigned, and
    /// dereferenced only on the main actor. Workers cannot inspect or mutate the session.
    private final class SessionDelivery: @unchecked Sendable {
        private weak var value: KeyboardSession?
        init(_ session: KeyboardSession) { value = session }
        @MainActor var session: KeyboardSession? { value }
    }

    /// With [decodesInBackground] typing never waits for the engine: letters show at once and the
    /// candidates follow. The engine, lexicon and learner are then touched by the main thread only
    /// after [settle], so they never run on two threads at a time.
    public init(lexicon: PinyinLexicon, learner: PinyinLearner, english: EnglishWords?, target: TextTarget, decodesInBackground: Bool = false, touchLearner: TypingLearner? = nil) {
        let performance = RerankPerformance()
        self.performance = performance
        self.touchLearner = touchLearner
        self.lexicon = lexicon
        self.learner = learner
        self.english = english
        self.target = target
        decoderState = DecodingState(lexicon, performance: performance)
        decoding = decodesInBackground ? DispatchQueue(label: "pinyin.decode", qos: .userInteractive) : nil
    }

    // MARK: What the bar shows

    public var isComposing: Bool { !composing.isEmpty }
    public var isChoosingWord: Bool { fix != nil }

    /// The small line above the candidates.
    public var label: String {
        if let hint { return hint }
        if nineKey, language == .chinese { return "" }
        if editCaret != nil { return candidates.first?.text ?? "" }
        if let fix {
            if pointedItem != nil { return "左右滑动选词，松手修改" }
            guard fix.part >= 0, let part = parts[safe: fix.part] else { return "点要改的词" }
            return "把「\(part.text)」换成"
        }
        return candidates.first?.spelling?.replacingOccurrences(of: " ", with: "'") ?? composing
    }

    /// What the bar says over the candidates: a hint, the word being changed, or the sentence whose
    /// pinyin is edited. Never the pinyin being typed: that shows in the text.
    public var notice: String {
        hint != nil || fix != nil || editCaret != nil ? label : ""
    }

    private var parts: [Word] { candidates.first?.parts ?? [] }

    /// What the row of candidates lists now.
    public var items: [String] {
        if let offer { return offer }
        if let fix { return fix.part < 0 ? parts.map(\.text) : fix.options.map(\.text) }
        return composing.isEmpty ? predictions.map(\.text) : candidates.map(\.text)
    }

    /// The word a held space points at, highlighted in the row of the sentence's words.
    public var pointedItem: Int? { fix?.part == -1 ? pointedPart : nil }

    /// The 改词 button: shown for a sentence of two or more words, or to leave choosing.
    public var canFix: Bool { !nineKey && (fix != nil || (parts.count >= 2 && editCaret == nil)) }

    // MARK: Keys

    /// [tap] is how the touch fitted each letter key, and [sample] its record for the learner.
    public func type(_ character: Character, tap: [Float]? = nil, sample: TypingLearner.Sample? = nil) {
        lastSpace = nil
        closeOffer()
        guard language == .chinese else {
            target?.commitText(String(character))
            return
        }
        let wasEnglishRun = englishRun
        if !character.isLetter || !character.isASCII { englishRun = false }
        if character.isASCII, character.isUppercase {
            if isComposing { commitWholeTop() }
            englishRun = true
            learner.breakChain()
            predictions = []
            target?.commitText(String(character))
            changed()
            return
        }
        if character.isASCII, character.isLetter {
            if wasEnglishRun, !isComposing {
                target?.commitText(String(character))
                return
            }
            if isComposing, let at = editCaret {
                editCaret = at + 1
                update(insert(character, at: at))
            } else {
                update(composing + String(character), tap: tap, sample: sample)
            }
            return
        }
        if character == "'", isComposing {
            if !composing.hasSuffix("'") { update(composing + "'") }
            return
        }
        if isComposing {
            settle(source: .characterCommit)
            if let digit = character.wholeNumberValue, digit >= 1, digit <= candidates.count, editCaret == nil {
                select(digit - 1, byHand: true)
                return
            }
            commitWholeTop()
        }
        learner.breakChain()
        predictions = []
        target?.commitText(punctuationFor(character) ?? String(character))
        changed()
    }

    /// A digit key of the 9-key keyboard.
    public func typeDigit(_ digit: Character) {
        lastSpace = nil
        closeOffer()
        englishRun = false
        leaveSpelling()
        update(composing + String(digit))
    }

    /// Drops what is being composed without typing it, as before deleting a whole line.
    public func discardComposition() {
        settle(source: .commit)
        closeOffer(keep: false)
        guard isComposing else { return }
        learner.onCompositionAbandoned()
        update("")
    }

    /// The 9-key keyboard's ^^ key: 分隔 inside a composition.
    public func separator() {
        leaveSpelling()
        if isComposing {
            if !composing.hasSuffix("'") { update(composing + "'") }
        } else {
            typeLiteral("^_^")
        }
    }

    /// Locks spelling [index]; with nothing left to spell, another one can still replace it.
    public func chooseSpelling(_ index: Int) {
        settle(source: .spelling)
        guard let spelling = spellings[safe: index] else { return }
        let base = spellingBase ?? composing
        let locked = NineKey.lock(base, spelling)
        guard locked != base else { return }
        let finished = NineKey.isSpelled(locked)
        spellingBase = finished ? base : nil
        spellingIndex = finished ? index : nil
        update(locked)
    }

    /// The 选拼音 key: the next spelling.
    public func nextSpelling() {
        settle(source: .spelling)
        if spellings.isEmpty { return }
        chooseSpelling(((spellingIndex ?? -1) + 1) % spellings.count)
    }

    /// The marks key: lists them in the row of candidates.
    public func offerPunctuation() {
        if let selected = offerSelection, let marks = offer {
            select(mark: (selected + 1) % Self.markTaps, in: marks)
            return
        }
        if isComposing { commitWholeTop() }
        closeOffer()
        offerStays = false
        predictions = []
        select(mark: 0, in: language == .chinese ? Self.punctuationOffer : Self.englishPunctuationOffer)
    }

    private func select(mark index: Int, in marks: [String]) {
        offer = marks
        offerSelection = index
        target?.setMarkedText(marks[index])
        changed()
    }

    /// Puts in the mark waiting in the field, as when the keyboard goes away.
    public func settleOffer() {
        guard offerSelection != nil else { return }
        closeOffer()
        changed()
    }

    /// The emoji key: a sheet of them, open until closed. iOS gives keyboards no way to its own.
    public func offerEmoji() {
        if isComposing { commitWholeTop() }
        closeOffer()
        offer = Self.emojiOffer
        offerStays = true
        expanded = true
        predictions = []
        changed()
    }

    /// [keep] false takes a waiting mark back out of the field instead.
    private func closeOffer(keep: Bool = true) {
        if offer != nil { expanded = false }
        if let selected = offerSelection, let mark = offer?[safe: selected] {
            offerSelection = nil
            if keep {
                target?.commitText(mark)
                learner.breakChain()
            } else {
                target?.setMarkedText("")
            }
        }
        offer = nil
        offerStays = false
    }

    private func leaveSpelling() {
        spellingBase = nil
        spellingIndex = nil
    }

    /// [text] as it is, with no Chinese punctuation put in its place.
    public func typeLiteral(_ text: String) {
        lastSpace = nil
        closeOffer()
        englishRun = false
        if isComposing { commitWholeTop() }
        learner.breakChain()
        predictions = []
        target?.commitText(text)
        changed()
    }

    public func space() {
        settle(source: .space)
        if offerSelection != nil {
            closeOffer()
            changed()
            return
        }
        closeOffer()
        englishRun = false
        if editCaret != nil {
            editCaret = nil
            changed()
        } else if isComposing {
            if candidates.isEmpty { commitRaw() } else { select(0, byHand: false) }
        } else {
            learner.breakChain()
            predictions = []
            let now = Date()
            if doubleSpacePeriod, let last = lastSpace, now.timeIntervalSince(last) < Self.doubleSpaceWindow,
               let before = target?.textBeforeCaret, before.hasSuffix(" "),
               let mark = before.dropLast().last, !mark.isWhitespace, !mark.isPunctuation {
                target?.deleteBackward()
                target?.commitText(language == .chinese ? "。" : ". ")
                lastSpace = nil
            } else {
                target?.commitText(" ")
                lastSpace = now
            }
            changed()
        }
    }

    public func backspace() {
        if offerSelection != nil {
            closeOffer(keep: false)
            changed()
            return
        }
        closeOffer()
        guard isComposing else {
            settle(source: .backspace)
            englishRun = false
            learner.breakChain()
            predictions = []
            target?.deleteBackward()
            changed()
            return
        }
        if let at = editCaret {
            if at > 0 {
                editCaret = at - 1
                update(remove(at: at - 1))
            }
            return
        }
        if nineKey {
            leaveSpelling()
            update(NineKey.backspace(composing))
        } else {
            update(String(composing.dropLast()))
        }
    }

    /// Return: the typed letters go in as they are; otherwise the host app's newline or send.
    public func returnKey() -> Bool {
        settle(source: .returnKey)
        if offerSelection != nil {
            closeOffer()
            changed()
            return true
        }
        closeOffer()
        englishRun = false
        guard isComposing else { return false }
        commitRaw()
        return true
    }

    public func toggleLanguage() {
        settle(source: .language)
        closeOffer()
        commitRaw()
        englishRun = false
        learner.breakChain()
        predictions = []
        language = language == .chinese ? .english : .chinese
        changed()
    }

    /// The caret moved or the field changed by something other than this keyboard.
    public func fieldChanged() {
        settle(source: .fieldChange)
        learner.breakChain()
        predictions = []
        englishRun = false
        changed()
    }

    // MARK: Candidates

    public func beginCandidateInteraction(at index: Int) -> SelectionSnapshot? {
        guard attached, items.indices.contains(index) else { return nil }
        let candidate = isComposing && offer == nil && fix == nil ? candidates[safe: index] : nil
        if candidate != nil, presentedJob != nextJob { return nil }
        let interaction = beginCandidateScroll()
        return SelectionSnapshot(interaction: interaction, presentation: presentationID, binding: modelBinding,
                                 job: nextJob, index: index, candidate: candidate)
    }

    public func endCandidateInteraction(_ snapshot: SelectionSnapshot) {
        endCandidateScroll(snapshot.interaction)
    }

    public func beginCandidateScroll() -> UUID {
        let interaction = UUID()
        candidateInteractions.insert(interaction)
        return interaction
    }

    public func endCandidateScroll(_ interaction: UUID) {
        guard candidateInteractions.remove(interaction) != nil else { return }
        applyFrozenRerank()
    }

    public func tapCandidate(_ snapshot: SelectionSnapshot) {
        guard candidateInteractions.contains(snapshot.interaction) else { return }
        defer { endCandidateInteraction(snapshot) }
        guard attached, snapshot.binding == modelBinding, snapshot.job == nextJob else { return }
        if let candidate = snapshot.candidate {
            guard offer == nil, fix == nil, isComposing, presentedJob == snapshot.job else { return }
            settle(source: .candidate)
            guard attached, snapshot.binding == modelBinding, snapshot.job == nextJob,
                  presentedJob == snapshot.job, offer == nil, fix == nil, isComposing else { return }
            guard let selected = Self.resolveCandidate(candidate, at: snapshot.index,
                                                       samePresentation: snapshot.presentation == presentationID,
                                                       in: candidates) else {
                changed()
                return
            }
            select(selected, byHand: true)
        } else if snapshot.presentation == presentationID {
            tapItem(snapshot.index)
        }
    }

    @_spi(Testing) public static func resolveCandidate(
        _ candidate: PinyinEngine.Candidate, at index: Int, samePresentation: Bool,
        in current: [PinyinEngine.Candidate]
    ) -> PinyinEngine.Candidate? {
        if samePresentation, current[safe: index] == candidate { return candidate }
        return current.lazy.filter { $0 == candidate }.prefix(2).count == 1 ? candidate : nil
    }

    /// A tap on the row at [index], whatever it lists now.
    public func tapItem(_ index: Int) {
        settle(source: .candidate)
        if let offer {
            guard let mark = offer[safe: index] else { return }
            if !offerStays {
                offerSelection = index
                self.offer = offer
                closeOffer()
                predictions = []
                changed()
            } else {
                target?.commitText(mark)
            }
        } else if let current = fix {
            pickFix(current, index)
        } else if isComposing {
            select(index, byHand: true)
        } else if let prediction = predictions[safe: index] {
            target?.commitText(prediction.text)
            expanded = false
            learner.onPredictionPicked(prediction)
            predictions = learner.predictions(limit: Self.maxPredictions)
            changed()
        }
    }

    /// A long press forgets what was learned about this candidate; dictionary words stay.
    public func longPressItem(_ index: Int) {
        settle(source: .longPress)
        guard fix == nil else { return }
        if isComposing, let word = candidates[safe: index], word.id == PinyinEngine.englishId {
            if english?.forget(word.text) == true {
                showHint("已删除学习记录：\(word.text)")
                update(composing)
            } else {
                showHint("这个词没有学习记录，不用删除。")
            }
            return
        }
        let texts: [String]
        if isComposing {
            guard let candidate = candidates[safe: index] else { return }
            texts = (candidate.parts?.map(\.text) ?? [candidate.text]).filter(lexicon.isLearned)
        } else {
            texts = predictions[safe: index].map { [$0.text] } ?? []
        }
        if texts.isEmpty {
            showHint("这个词没有学习记录，不用删除。")
            return
        }
        texts.forEach(learner.forget)
        showHint("已删除学习记录：\(texts.joined(separator: "、"))")
        if isComposing { update(composing) } else { predictions = learner.predictions(limit: Self.maxPredictions); changed() }
    }

    public func toggleExpanded() {
        settle(source: .expand, revokingRerank: waiting != nil || offer != nil || fix != nil)
        if offerStays {
            closeOffer()
            changed()
            return
        }
        expanded.toggle()
        changed()
        applyFrozenRerank()
    }

    /// The 改词 button, which also reads 取消 and 完成.
    public func tapFix() {
        settle(source: .fix)
        if editCaret != nil {
            editCaret = nil
        } else if fix == nil {
            fix = Fix(part: -1, options: [])
            expanded = false
        } else {
            fix = nil
        }
        changed()
    }

    /// Space held over a sentence: its words are listed, the last (where typing is) pointed at.
    /// False when there is no sentence of two or more words to point into.
    public func beginPointing() -> Bool {
        settle(source: .pointing)
        guard !nineKey, isComposing, fix == nil, editCaret == nil, parts.count >= 2 else { return false }
        fix = Fix(part: -1, options: [])
        pointedPart = parts.count - 1
        expanded = false
        changed()
        return true
    }

    public func movePointer(_ steps: Int) {
        guard let at = pointedItem else { return }
        let next = min(max(at + steps, 0), parts.count - 1)
        guard next != at else { return }
        pointedPart = next
        changed()
    }

    /// The finger lifted: the pointed word's replacements are listed, as a tap on it would.
    public func endPointing() {
        guard let at = pointedItem, let current = fix else { return }
        pointedPart = nil
        pickFix(current, at)
    }

    public func editPinyin() {
        settle(source: .edit)
        guard isComposing else { return }
        fix = nil
        expanded = false
        editCaret = composing.utf8.count
        changed()
    }

    public func moveCaret(_ offset: Int) {
        guard editCaret != nil else { return }
        editCaret = min(max(offset, 0), composing.utf8.count)
        changed()
    }

    public func clearHint() {
        hint = nil
        changed()
    }

    // MARK: Inside

    private func pickFix(_ current: Fix, _ index: Int) {
        guard let sentence = candidates.first else { return }
        if current.part < 0 {
            guard let part = parts[safe: index] else { return }
            let options = decoderState.engine.alternatives(part)
            if options.isEmpty {
                showHint("这个词没有其他读法相同的词。")
                return
            }
            fix = Fix(part: index, options: options)
        } else {
            guard let word = current.options[safe: index] else { return }
            let fixed = decoderState.engine.withPart(sentence, current.part, word)
            candidates = [fixed] + candidates.dropFirst().filter { $0.text != fixed.text }
            fixedSentence = fixed
            fix = nil
        }
        changed()
    }

    private func showHint(_ text: String) {
        hint = text
        changed()
    }

    private func insert(_ character: Character, at offset: Int) -> String {
        var letters = Array(composing)
        letters.insert(character, at: offset)
        return String(letters)
    }

    private func remove(at offset: Int) -> String {
        var letters = Array(composing)
        letters.remove(at: offset)
        return String(letters)
    }

    private func update(_ text: String, tap: [Float]? = nil, sample: TypingLearner.Sample? = nil) {
        let inputBegan = inputTimingStart ?? RerankPerformance.now()
        recoveryTimingStart = nil
        invalidateRerank()
        taps.follow(composing, text, tap: tap, token: sample)
        fix = nil
        fixedSentence = nil
        expanded = false
        if composing.isEmpty || text.isEmpty { editCaret = nil }
        if composing.isEmpty || text.isEmpty { settle(source: .commit) }
        if composing.isEmpty {
            let before = target?.textBeforeCaret ?? ""
            fieldContext = lexicon.contextBefore(String(before.suffix(Self.contextCharacters)))
            composingAfterLatin = englishWordJustCommitted || (before.last.map { $0.isASCII && ($0.isLetter || $0.isNumber) } ?? false)
        }
        composing = text
        if text.isEmpty {
            candidates = []
            spellings = []
            leaveSpelling()
            target?.setMarkedText("")
        } else {
            // 9-key digits show as the pinyin they spell, once that is worked out.
            if !nineKey { target?.setMarkedText(text) }
            predictions = []
            nextJob += 1
            scoreGate.set(latest: nextJob)
            let before = (learner.context ?? fieldContext).map { (text: $0.text, id: $0.id) }
            let job = Job(id: nextJob, created: RerankPerformance.now(), inputBegan: inputBegan, text: text, before: before, taps: taps.snapshot, nineKey: nineKey)
            latestJob = job
            if decoding == nil {
                let began = RerankPerformance.now()
                let reading = decoderState.read(job)
                performance.record(.synchronousBaseCompute, from: began)
                applyBase(reading, job: job)
                return
            }
            waiting = job
            if running == nil { start(job) }
            return
        }
        predictions = []
        changed()
    }

    /// The shared model remains owned by the coordinator, never by the decode queue.
    public func bindModel(_ coordinator: ModelExecutionCoordinator, binding: UUID) {
        invalidateRerank()
        model = coordinator
        modelBinding = binding
    }

    /// A detached value snapshot, taken after basic decoding is settled.
    public func learningSnapshot() -> Data {
        settle(source: .snapshot)
        return learner.data.encode()
    }

    public func attach(target: TextTarget, onChange: @escaping () -> Void) {
        attached = true
        self.target = target
        self.onChange = onChange
        if !composing.isEmpty, presentedJob != nextJob, let job = latestJob {
            recoveryTimingStart = RerankPerformance.now()
            waiting = job
            if running == nil { start(job) }
        }
    }

    public func detach() {
        invalidateRerank()
        attached = false
        recoveryTimingStart = nil
        lifecycle = UUID()
        target = nil
        onChange = nil
        modelBinding = nil
        model = nil
        waiting = nil
        candidateInteractions.removeAll()
        presentationID = UUID()
    }

    public func invalidateRerank() {
        rankTimer?.invalidate()
        rankTimer = nil
        rankRevision = UUID()
        frozenResult = nil
        if let modelBinding { model?.invalidate(modelBinding) }
    }

    private func start(_ job: Job) {
        running = job.id
        let revision = rankRevision
        let queueOrigin = recoveryTimingStart ?? job.created
        let lifetime = lifecycle
        let beforeDecode = beforeBaseDecode
        let allowsRerank = modelBinding.map { model?.isReady($0) == true } ?? false
        let receiver = SessionDelivery(self)
        decoding?.async { [decoderState, scoreGate, decodeTimes, performance] in
            beforeDecode?()
            let started = RerankPerformance.now()
            var reading = decoderState.read(job, allowsRerank: allowsRerank && scoreGate.allows(job.id))
            reading.started = started
            reading.completed = RerankPerformance.now()
            performance.record(.baseQueue, from: queueOrigin, to: started)
            performance.record(.baseCompute, from: started, to: reading.completed)
            decodeTimes.add(Double(reading.completed - started) / 1_000_000)
            let completedReading = reading
            decoderState.decoded = (job.id, completedReading)
            DispatchQueue.main.async { receiver.session?.finished(job.id, lifetime: lifetime, revision: revision, completedReading) }
        }
    }

    @MainActor private func rankLater(_ job: Job, revision: UUID, input: PinyinEngine.RerankInput) {
        guard let binding = modelBinding, let model,
              isCurrentRerank(binding: binding, revision: revision, jobID: job.id, text: job.text) else { return }
        let id = job.id
        let text = job.text
        rankTimer?.invalidate()
        let receiver = SessionDelivery(self)
        let debounceStarted = RerankPerformance.now()
        let timer = Timer(timeInterval: Self.rankPause, repeats: false) { [weak model] _ in
            MainActor.assumeIsolated {
                guard let session = receiver.session, let model,
                      session.isCurrentRerank(binding: binding, revision: revision, jobID: id, text: text) else { return }
                session.rankTimer = nil
                model.performance.record(.debounce, from: debounceStarted)
                model.submit(binding: binding, texts: input.hypotheses.map { $0.candidate.text },
                             assemble: { PinyinEngine.rebuildCandidates(input, scores: $0) },
                             deliver: { candidates in
                    receiver.session?.applyRerank(RankResult(binding: binding, revision: revision, jobID: id,
                                                 text: text, whole: input.assembly.whole, candidates: candidates))
                })
            }
        }
        rankTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func isCurrentRerank(binding: UUID, revision: UUID, jobID: Int, text: String) -> Bool {
        attached && modelBinding == binding && model?.isReady(binding) == true &&
            rankRevision == revision && appliedRevision != revision && nextJob == jobID &&
            running == nil && waiting == nil && composing == text && !composing.isEmpty &&
            !nineKey && fix == nil && fixedSentence == nil && offer == nil && scoreGate.allows(jobID)
    }

    private func applyRerank(_ result: RankResult) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard isCurrentRerank(binding: result.binding, revision: result.revision, jobID: result.jobID, text: result.text) else {
            model?.performance.increment(.staleDiscarded)
            return
        }
        guard !expanded, candidateInteractions.isEmpty else {
            frozenResult = result
            return
        }
        appliedRevision = result.revision
        let merged = english?.merge(composing, result.candidates, whole: result.whole) ?? result.candidates
        guard candidates != merged else { return }
        candidates = merged
        changed()
    }

    private func applyFrozenRerank() {
        guard !expanded, candidateInteractions.isEmpty, let result = frozenResult else { return }
        frozenResult = nil
        applyRerank(result)
    }

    /// Per-reading engine times since the last call: (readings, total ms, slowest ms).
    public func takeDecodeTimes() -> (count: Int, millis: Double, max: Double) { decodeTimes.take() }
    /// Thread-safe cache counts; the cache storage itself remains decoder-owner confined.
    public var cacheCounts: PinyinLexicon.CacheCounts { lexicon.cacheCounts }

    @MainActor private func finished(_ id: Int, lifetime: UUID, revision: UUID, _ reading: Reading) {
        guard running == id else { return }
        running = nil
        decoderState.decoded = nil
        guard attached, let job = waiting else {
            performance.increment(.staleBaseDecode)
            return
        }
        guard lifetime == lifecycle else {
            performance.increment(.staleBaseDecode)
            start(job)
            return
        }
        if job.id == id {
            waiting = nil
            performance.record(.baseDelivery, from: reading.completed)
            applyBase(reading, job: job)
            if let input = reading.rerank { rankLater(job, revision: revision, input: input) }
        } else {
            performance.increment(.staleBaseDecode)
            start(job)
        }
    }

    /// Called only where changed() actually requests presentation. settle prepares candidates
    /// for a synchronous caller and records its separate readiness metric instead.
    private func applyBase(_ reading: Reading, job: Job) {
#if DEBUG || ZN_INTERNAL_PERFORMANCE
        let timeline = onDiagnosticTimeline
        timeline?("baseApply.begin", ProcessInfo.processInfo.systemUptime)
        defer { timeline?("baseApply.end", ProcessInfo.processInfo.systemUptime) }
#endif
        let received = RerankPerformance.now()
        let requestsPresentation = attached && onChange != nil
        show(reading, jobID: job.id)
        changed()
        if requestsPresentation {
            let applied = RerankPerformance.now()
            performance.record(.baseApply, from: received, to: applied)
            if let recoveryTimingStart {
                performance.record(.recoveryToBaseApplication, from: recoveryTimingStart, to: applied)
            } else {
                performance.record(.inputToBaseApplication, from: job.inputBegan, to: applied)
            }
        }
        recoveryTimingStart = nil
    }

    private func show(_ reading: Reading, jobID: Int) {
        presentedJob = jobID
        presentationID = UUID()
        guard nineKey else {
            candidates = english?.merge(composing, reading.found, whole: reading.whole) ?? reading.found
            return
        }
        candidates = reading.found
        nineKeyDisplay = reading.display
        if spellingBase == nil { spellings = reading.spellings }
        target?.setMarkedText(reading.display)
    }

    /// Waits for the engine and brings the candidates up to the letters typed, so what follows
    /// sees the right ones and has the engine, lexicon and learner to itself.
    public func settle() { settle(source: .external) }

    private func settle(source: RerankPerformance.SettleSource, revokingRerank: Bool = true) {
        let began = RerankPerformance.now()
        defer { performance.record(.settle, from: began) }
        performance.recordSettle(source: source)
        if revokingRerank { invalidateRerank() }
        // A commit is waiting: the model's reordering isn't worth the wait.
        scoreGate.set(settling: true)
        defer { scoreGate.set(settling: false) }
        if running != nil {
            let waitStarted = RerankPerformance.now()
            decoding?.sync {}
            performance.record(.settleWait, from: waitStarted)
        }
        running = nil
        let done = decoderState.decoded
        decoderState.decoded = nil
        guard let job = waiting else {
            if done != nil { performance.increment(.staleBaseDecode) }
            return
        }
        waiting = nil
        if let done, done.id == job.id {
            show(done.reading, jobID: job.id)
        } else {
            if done != nil { performance.increment(.staleBaseDecode) }
            let computeStarted = RerankPerformance.now()
            let reading = decoderState.read(job)
            performance.record(.settleCompute, from: computeStarted)
            show(reading, jobID: job.id)
        }
        if attached {
            if let recoveryTimingStart {
                performance.record(.recoveryToSettledCandidates, from: recoveryTimingStart)
            } else {
                performance.record(.inputToSettledCandidates, from: job.inputBegan)
            }
        }
        recoveryTimingStart = nil
    }

    private func select(_ index: Int, byHand: Bool) {
        settle(source: .candidate)
        guard let candidate = candidates[safe: index] else { return }
        select(candidate, byHand: byHand)
    }

    private func select(_ candidate: PinyinEngine.Candidate, byHand: Bool) {
        let learnedByHand = byHand || candidate.text == fixedSentence?.text
        fix = nil
        editCaret = nil
        expanded = false
        let letters = Array(composing)
        // A reading that took a tap as another key teaches the touch model that key (wl → wo).
        if !nineKey, let spelling = candidate.spelling {
            for (at, letter) in PinyinTapBuffer.substitutions(String(letters.prefix(candidate.consumed)), spelling) {
                if let sample = taps.token(at: at) { touchLearner?.correct(sample, Int(letter) - 97) }
            }
        }
        leaveSpelling()
        var rest = letters.dropFirst(min(candidate.consumed, letters.count))
        while rest.first == "'" { rest = rest.dropFirst() }
        let isEnglish = candidate.id == PinyinEngine.englishId
        let picked = isEnglish && composingAfterLatin ? " \(candidate.text)" : candidate.text
        if rest.isEmpty { target?.commitText(picked) } else { target?.pickText(picked) }
        englishWordJustCommitted = isEnglish
        englishWordsInARow = isEnglish ? englishWordsInARow + 1 : 0
        if isEnglish {
            learner.breakChain()
            if learnedByHand { english?.picked(candidate.text) }
        } else if let parts = candidate.parts {
            for part in parts { learner.onPick(part.text, part.syllables, byHand: learnedByHand, id: part.id) }
        } else {
            learner.onPick(candidate.text, candidate.syllables, byHand: learnedByHand, id: candidate.id)
        }
        if rest.isEmpty {
            learner.onCompositionDone()
            taps.follow(composing, "", tap: nil, token: nil)
            composing = ""
            candidates = []
            spellings = []
            predictions = learner.predictions(limit: Self.maxPredictions)
            changed()
        } else {
            update(String(rest))
        }
    }

    private func commitWholeTop() {
        var guardCount = composing.count
        while isComposing, guardCount > 0 {
            guardCount -= 1
            settle(source: .commit)
            if candidates.isEmpty {
                commitRaw()
                return
            }
            select(0, byHand: false)
        }
    }

    private func commitRaw() {
        settle(source: .commit)
        guard isComposing else { return }
        target?.commitText((nineKey ? nineKeyDisplay : composing).replacingOccurrences(of: "'", with: ""))
        learner.onCompositionAbandoned()
        taps.follow(composing, "", tap: nil, token: nil)
        composing = ""
        candidates = []
        spellings = []
        leaveSpelling()
        predictions = []
        fix = nil
        editCaret = nil
        expanded = false
        changed()
    }

    private func punctuationFor(_ character: Character) -> String? {
        englishWordJustCommitted = false
        let inEnglishPhrase = englishWordsInARow >= 2
        englishWordsInARow = 0
        if inEnglishPhrase { return nil }
        if character == ".", target?.textBeforeCaret?.last?.isNumber == true { return nil }
        return Self.punctuation[character]
    }

    private func changed() {
        presentationID = UUID()
        onChange?()
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// Whether the decoding queue may run the sentence model for a job: only the newest one, and not
/// while the main thread is waiting for the engine.
private final class ScoreGate: @unchecked Sendable {
    private let lock = NSLock()
    private var latest = 0
    private var settling = false

    func set(latest id: Int) { lock.lock(); latest = id; lock.unlock() }
    func set(settling value: Bool) { lock.lock(); settling = value; lock.unlock() }
    func allows(_ id: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return id == latest && !settling }
}

/// Engine times added on the decoding queue and taken on the main thread.
private final class DecodeTimes: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var millis = 0.0
    private var slowest = 0.0

    func add(_ ms: Double) { lock.lock(); count += 1; millis += ms; slowest = max(slowest, ms); lock.unlock() }

    func take() -> (count: Int, millis: Double, max: Double) {
        lock.lock(); defer { count = 0; millis = 0; slowest = 0; lock.unlock() }
        return (count, millis, slowest)
    }
}

import PinyinCore
import UIKit

/// The keyboard extension: a thin view over KeyboardSession.
final class KeyboardViewController: UIInputViewController, TextTarget, MarkableField {
    private let keys = KeyboardKeysView()
    private let grid = CandidateGridView()
    private let saved = SavedTextPanelView()
    /// Which saved texts cover the keys, if any.
    private var savedTab: SavedTextPanelView.Tab?
    /// The translate languages cover the keys.
    private let languages = LanguagePanelView()
    private var choosingLanguage = false
    private let typing = AdaptiveTyping()
    private var afterConsent: (() -> Void)?
    /// What the card's button does when it isn't consent or 替换: try again, or bring the original back.
    private var cardStep: (() -> Void)?
    /// Takes the offer to bring the original back away again.
    private var restoreExpiry: DispatchWorkItem?
    private let bar = CandidateBarView()
    private var session: KeyboardSession?
    private var heightConstraint: NSLayoutConstraint?
    /// How composed and finished text goes into the field.
    private lazy var writer = MarkedTextWriter(field: self) { work in
        DispatchQueue.main.async { MainActor.assumeIsolated(work) }
    }
    /// The layout can be picked in the app while the keyboard is on screen.
    private var layoutSignal: LayoutSignal?
    private var engineRules = FuzzyRules.all
    private var expectedBefore: String?
    private let card = ReadingCardView()
    private var cardHeight: NSLayoutConstraint!
    /// Something new was copied; it is only read when the offer is tapped, since reading makes
    /// iOS ask for permission.
    private var hasNewCopy = false
    private var pasteboardTimer: Timer?
    /// What a translation will replace: [original] as it was sent, either the selection or (when
    /// [wholeField]) all the text the field showed around the caret; [text] the result once it is in.
    private var replacement: (original: String, wholeField: Bool, text: String)?
    private var request: Task<Void, Never>?
    private let client = AIClient()
    private static let barHeight: CGFloat = 43
    /// Without the system's own margin the bar would touch the top edge.
    private static let topMargin: CGFloat = CandidateBarView.systemLeavesTopMargin ? 0 : 8
    private static let multiTapWindow: CFTimeInterval = 0.8
    /// The field shows a few hundred characters before the caret; a long line takes more reads.
    private static let maxLineReads = 8
    private var barHeight: NSLayoutConstraint!
    private var keysHeight: CGFloat { keys.preferredHeight }
    private var displayableSpellings: [String] {
        guard keys.nineKey, session?.language == .chinese else { return [] }
        return session?.spellings ?? []
    }
    private var lastMultiTap: (letters: String, index: Int, upper: Bool, at: CFTimeInterval)?
    private var keyboardHeight: CGFloat { Self.topMargin + Self.barHeight + keysHeight }

    override func viewDidLoad() {
        super.viewDidLoad()
        perf.memoryAtOpen = Self.memoryFootprintMB()
        // A hot phone slows down; AI 整句排序 rests until it cools.
        NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.notePerfThermal()
            self?.syncSentenceScorer()
        }
        // The app being typed in leaving the screen is the last sure moment to write anything.
        for name in [Notification.Name.NSExtensionHostWillResignActive, .NSExtensionHostDidEnterBackground] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.session?.invalidateRerank()
                    self?.persistLearning()
                }
            }
        }
        guard let root = view else { return }
        root.isMultipleTouchEnabled = true
        for item in [card, bar, keys, grid] as [UIView] {
            item.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(item)
        }
        barHeight = bar.heightAnchor.constraint(equalToConstant: Self.barHeight)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: root.topAnchor, constant: Self.topMargin),
            card.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bar.topAnchor.constraint(equalTo: card.bottomAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            barHeight,
            keys.topAnchor.constraint(equalTo: bar.bottomAnchor),
            keys.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            keys.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            keys.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            grid.topAnchor.constraint(equalTo: keys.topAnchor),
            grid.leadingAnchor.constraint(equalTo: keys.leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: keys.trailingAnchor),
            grid.bottomAnchor.constraint(equalTo: keys.bottomAnchor),
        ])
        grid.isHidden = true
        saved.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(saved)
        NSLayoutConstraint.activate([
            saved.topAnchor.constraint(equalTo: keys.topAnchor),
            saved.leadingAnchor.constraint(equalTo: keys.leadingAnchor),
            saved.trailingAnchor.constraint(equalTo: keys.trailingAnchor),
            saved.bottomAnchor.constraint(equalTo: keys.bottomAnchor),
        ])
        saved.isHidden = true
        languages.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(languages)
        NSLayoutConstraint.activate([
            languages.topAnchor.constraint(equalTo: keys.topAnchor),
            languages.leadingAnchor.constraint(equalTo: keys.leadingAnchor),
            languages.trailingAnchor.constraint(equalTo: keys.trailingAnchor),
            languages.bottomAnchor.constraint(equalTo: keys.bottomAnchor),
        ])
        languages.isHidden = true
        languages.onPick = { [weak self] language in
            SharedSettings.translateLanguage = language
            if self?.hasFullAccess == true { LayoutSignal.post() }
            self?.choosingLanguage = false
            self?.render()
        }
        languages.onStyle = { [weak self] style in
            SharedSettings.translateStyle = style
            if self?.hasFullAccess == true { LayoutSignal.post() }
            self?.choosingLanguage = false
            self?.render()
        }
        bar.onLanguage = { [weak self] in
            guard let self else { return }
            choosingLanguage.toggle()
            if choosingLanguage { savedTab = nil }
            render()
        }
        saved.onPick = { [weak self] text in
            self?.closeSaved()
            self?.session?.typeLiteral(text)
        }
        saved.onDelete = { [weak self] tab, index in
            if tab == .clipboard { SavedTexts.clipboard.remove(at: index) } else { SavedTexts.phrases.remove(at: index) }
            self?.openSaved(tab)
        }
        saved.onKeep = { [weak self] index in
            if let text = SavedTexts.clipboard[safe: index] { SavedTexts.addPhrase(text) }
            self?.openSaved(.phrases)
        }
        saved.onClear = { [weak self] in
            SavedTexts.clipboard = []
            self?.openSaved(.clipboard)
        }
        bar.onClipboard = { [weak self] in self?.toggleSaved(.clipboard) }
        bar.onPhrases = { [weak self] in self?.toggleSaved(.phrases) }
        bar.onHelp = { [weak self] in self?.toggleSaved(.help) }
        saved.onRead = { [weak self] in self?.readFromBar() }
        grid.onPress = { [weak self] index in self?.candidatePress(at: index, trackField: false) }
        keys.onSpelling = { [weak self] index in self?.session?.chooseSpelling(index) }
        bar.onExpand = { [weak self] in self?.session?.toggleExpanded() }
        cardHeight = card.heightAnchor.constraint(equalToConstant: 0)
        cardHeight.isActive = true
        card.isHidden = true
        card.clipsToBounds = true
        card.onClose = { [weak self] in self?.closeCard() }
        card.onAction = { [weak self] in self?.cardAction() }
        bar.onTranslate = { [weak self] in self?.rewrite() }
        // As on Android: what is being typed goes in as the first candidate, then the field is translated.
        bar.onQuickTranslate = { [weak self] in
            guard let self, let session else { return }
            if session.isComposing { session.tapItem(0) }
            // The field reports the new text a moment after it goes in.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.rewrite() }
        }
        bar.onPolish = { [weak self] in self?.polish() }
        bar.onOffer = { [weak self] in self?.readCopied() }
        bar.onDismissOffer = { [weak self] in
            self?.hasNewCopy = false
            self?.render()
        }
        let height = root.heightAnchor.constraint(equalToConstant: keyboardHeight)
        height.priority = UILayoutPriority(999)
        height.isActive = true
        (view as? UIInputView)?.allowsSelfSizing = true
        heightConstraint = height
        keys.onKey = { [weak self] key in self?.pressed(key) }
        keys.onKeyTime = { [weak self] ms in self?.noteKeyTime(ms) }
        keys.onDeliveryTime = { [weak self] ms in self?.noteDelivery(ms) }
        keys.onLetter = { [weak self] text, tap, sample in self?.typed(text, tap, sample) }
        keys.onHeldCharacter = { [weak self] character in self?.replaceTyped(with: character) }
        layoutSignal = LayoutSignal { [weak self] in
            let nine = SharedSettings.nineKey
            if let self, self.keys.nineKey != nine { self.showLayout(nine) }
        }
        keys.typing = typing
        keys.onMoveCaret = { [weak self] steps in self?.moveCaret(steps) }
        keys.onBeginPointing = { [weak self] in self?.session?.beginPointing() ?? false }
        keys.onMovePointer = { [weak self] steps in self?.session?.movePointer(steps) }
        keys.onEndPointing = { [weak self] in self?.session?.endPointing() }
        keys.onCapsLockReleased = { [weak self] in self?.session?.capsLockReleased() }
        keys.onChooseLayout = { [weak self] nine in self?.chooseLayout(nine) }
        keys.onLayoutMenu = { UserDefaults.standard.set(Self.layoutHintLimit, forKey: Self.layoutHintKey) }
        typing.load()
        keys.globeButton.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        // A pick changes the field like a key does: noted, so the change is not taken for the
        // app's own and the 联想 that follow it are kept.
        bar.onPress = { [weak self] index in self?.candidatePress(at: index, trackField: true) }
        bar.onScrollStart = { [weak self] in
            guard let session = self?.session else { return nil }
            let interaction = session.beginCandidateScroll()
            return { [weak session] in session?.endCandidateScroll(interaction) }
        }
        bar.onFix = { [weak self] in self?.session?.tapFix() }
        loadEngine()
        render()
    }

    /// What the app may have changed since the keyboard was last on screen.
    private func applySettings() {
        if hasFullAccess { SharedSettings.keyboardHasFullAccess = true }
        var haptics: UIImpactFeedbackGenerator?
        if hasFullAccess, SharedSettings.hapticsEnabled {
            haptics = UIImpactFeedbackGenerator(style: .light)
            haptics?.prepare()
        }
        keys.haptics = haptics
        keys.playsSound = hasFullAccess && SharedSettings.keySoundEnabled
        keys.showsPopup = SharedSettings.keyPopupEnabled
        keys.nineKey = SharedSettings.nineKey
        session?.nineKey = SharedSettings.nineKey
        typing.adaptiveEnabled = SharedSettings.adaptiveTouch
        typing.learner.touchLearningEnabled = SharedSettings.adaptiveTouch
        #if DEBUG || ZN_INTERNAL_PERFORMANCE
        configureStage3Timing()
        #endif
        if engineRules != SharedSettings.fuzzyRules {
            saveLearning()
            loadEngine()
        }
        session?.doubleSpacePeriod = SharedSettings.doubleSpacePeriod
        syncSentenceScorer()
        heightConstraint?.constant = keyboardHeight
        updateShift()
    }

    #if DEBUG || ZN_INTERNAL_PERFORMANCE
    /// The containing app changes this opt-in setting; a reopened keyboard starts a new window.
    private var diagnosticMemoryTimer: Timer?

    private func configureStage3Timing() {
        let enabled = SharedSettings.stage3DiagnosticsEnabled
        guard enabled else {
            diagnosticMemoryTimer?.invalidate()
            diagnosticMemoryTimer = nil
            keys.onStage3Timing = nil
            keys.onStage3Timeline = nil
            bar.onDiagnosticRefresh = nil
            bar.onDiagnosticPlacement = nil
            typing.learner.onTouchLearnTime = nil
            session?.onDiagnosticTimeline = nil
            stage3Timing = nil
            return
        }
        if stage3Timing == nil { stage3Timing = Stage3Timing() }
        keys.onStage3Timing = { [weak self] metric, milliseconds in
            self?.stage3Timing?.add(metric, milliseconds: milliseconds)
        }
        keys.onStage3Timeline = { [weak self] event, uptime in
            self?.stage3Timing?.mark(event, at: uptime)
        }
        session?.onDiagnosticTimeline = { [weak self] event, uptime in
            self?.stage3Timing?.mark(event, at: uptime)
        }
        bar.onDiagnosticRefresh = { [weak self] milliseconds in
            self?.stage3Timing?.add(.candidateRefresh, milliseconds: milliseconds)
        }
        bar.onDiagnosticPlacement = { [weak self] milliseconds in
            self?.stage3Timing?.add(.candidatePlacement, milliseconds: milliseconds)
        }
        typing.learner.onTouchLearnTime = { [weak self] milliseconds in
            self?.stage3Timing?.add(.touchLearn, milliseconds: milliseconds)
        }
        if viewIfLoaded?.window != nil, diagnosticMemoryTimer == nil {
            let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
                self?.sampleDiagnosticMemory()
            }
            RunLoop.main.add(timer, forMode: .default)
            diagnosticMemoryTimer = timer
        }
    }

    private func sampleDiagnosticMemory() {
        guard SharedSettings.stage3DiagnosticsEnabled, let stage3Timing else {
            configureStage3Timing()
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let footprint = Self.memoryFootprintMB()
        perf.memoryPeak = max(perf.memoryPeak, footprint)
        stage3Timing.mark("memory.physFootprintMB=\(String(format: "%.1f", footprint))", at: now)
        if let counts = session?.cacheCounts {
            stage3Timing.mark("cache.entries fit=\(counts.fit) exact=\(counts.exact) nineKey=\(counts.nineKey)", at: now)
        }
    }
    #endif

    // MARK: AI 整句排序

    private nonisolated static let models = ModelExecutionCoordinator(measureFootprint: { KeyboardViewController.memoryFootprintMB() })
    private var modelBinding: UUID?

    deinit {
        if let binding = modelBinding { KeyboardViewController.models.unbind(binding) }
    }

    private func syncSentenceScorer() {
        guard let binding = modelBinding else { return }
        guard SharedSettings.aiRerank else {
            saveSentenceScorerStats()
            session?.invalidateRerank()
            Self.models.setModelDemand(.disabled, binding: binding)
            pausedForHeat = false
            return
        }
        if Self.phoneIsHot {
            if !pausedForHeat, Self.models.isReady(binding) { perf.thermalPauses += 1 }
            if !pausedForHeat { session?.invalidateRerank() }
            pausedForHeat = true
            Self.models.setModelDemand(.paused, binding: binding)
            return
        }
        pausedForHeat = false
        guard let modelPath = Bundle.main.path(forResource: "charlm", ofType: "bin"),
              let vocabPath = Bundle.main.path(forResource: "charlm_vocab", ofType: "txt") else {
            saveSentenceScorerStats()
            session?.invalidateRerank()
            Self.models.setModelDemand(.disabled, binding: binding)
            return
        }
        Self.models.setModelDemand(.enabled(modelPath: modelPath, vocabPath: vocabPath), binding: binding)
    }

    private func saveSentenceScorerStats() {
        let (calls, millis, loadedMemory) = Self.models.takeStats()
        perf.memoryScorer = max(perf.memoryScorer, loadedMemory)
        SharedSettings.addAIRerankStats(calls: calls, millis: millis)
    }

    private func attachSession(_ current: KeyboardSession) {
        current.attach(target: self) { [weak self, weak current] in
            guard let self, let current, self.session === current else { return }
            self.render()
            self.scheduleSave()
        }
    }

    private func bindSessionModel() {
        guard let session else { return }
        let binding = Self.models.bind()
        modelBinding = binding
        session.bindModel(Self.models, binding: binding)
    }

    private func candidatePress(at index: Int, trackField: Bool) -> ((Bool) -> Void)? {
        guard let session, let selection = session.beginCandidateInteraction(at: index) else { return nil }
        return { [weak self, weak session] picked in
            guard let session else { return }
            guard picked, let self, self.session === session else {
                session.endCandidateInteraction(selection)
                return
            }
            session.tapCandidate(selection)
            if trackField, !session.isComposing { self.expectedBefore = self.textDocumentProxy.documentContextBeforeInput }
        }
    }

    /// English sentences start with a capital.
    private func updateShift() {
        guard let session, session.language == .english, SharedSettings.autoCapitalize else { return }
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let trimmed = before.trimmingCharacters(in: .whitespaces)
        keys.setAutomaticShift(trimmed.isEmpty || (before.hasSuffix(" ") && ".?!".contains(trimmed.last!)))
    }

    private func loadEngine() {
        let memoryBefore = Self.memoryFootprintMB()
        defer { perf.memoryEngine = max(perf.memoryEngine, Self.memoryFootprintMB() - memoryBefore) }
        let bundle = Bundle.main
        guard let dictPath = bundle.path(forResource: "dict", ofType: "bin"),
              let modelPath = bundle.path(forResource: "lm", ofType: "bin"),
              let dictionary = MappedDictionary(path: dictPath) else { return }
        engineRules = SharedSettings.fuzzyRules
        let lexicon = PinyinLexicon(dictionary: dictionary, model: LanguageModel(path: modelPath), fuzzy: engineRules)
        let transferred = session?.learningSnapshot()
        emitInternalPerformance()
        let data = transferred.flatMap(PinyinUserData.decode)
            ?? (try? Data(contentsOf: Self.learnedFile)).flatMap(PinyinUserData.decode) ?? PinyinUserData()
        let learner = PinyinLearner(data: data, lexicon: lexicon)
        let english = bundle.path(forResource: "english", ofType: "txt").flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }.map(EnglishWords.init)
        let wasBound = modelBinding != nil
        session?.detach()
        bar.cancelCandidateInteraction()
        grid.cancelCandidateInteraction()
        let current = KeyboardSession(lexicon: lexicon, learner: learner, english: english, target: self, decodesInBackground: true, touchLearner: typing.learner)
        session = current
#if DEBUG || ZN_INTERNAL_PERFORMANCE
        configureStage3Timing()
#endif
        attachSession(current)
        savedClock = learner.data.clock
        if wasBound { bindSessionModel() }
    }

    private static var learnedFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("pinyin-user.txt")
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        keys.showsGlobe = needsInputModeSwitchKey
        // Each time it comes up it is a keyboard, not the panel left open last time.
        savedTab = nil
        choosingLanguage = false
        if let session { attachSession(session) }
        if modelBinding == nil { bindSessionModel() }
        applySettings()
        noticeCopied()
        render()
        pasteboardTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.noticeCopied() }
    }

    // Without these the system holds touches near the screen edges back to see if they are its
    // own gestures, which makes the bottom row and the outer keys lag or drop.
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        typing.setLandscape(view.bounds.width > view.bounds.height * 1.5 && view.bounds.width > 500)
        let screen = UIScreen.main.bounds.size
        let onItsSide = traitCollection.userInterfaceIdiom == .phone && screen.width > screen.height
        if keys.compact != onItsSide {
            keys.compact = onItsSide
            layoutCard()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        hintLayoutIfNew()
        view.window?.isMultipleTouchEnabled = true
        freeTouches()
#if DEBUG || ZN_INTERNAL_PERFORMANCE
        configureStage3Timing()
#endif
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // The system can add its recognizers after the keyboard appears.
        freeTouches()
    }

    /// The system wraps the keyboard in several views with gesture recognizers of their own; any
    /// that holds a touch back until it decides it isn't its gesture made light, quick taps arrive
    /// late or not at all, so only a firm press typed. Every one above the keyboard lets touches
    /// through at once, and the window's tap and pan recognizers (which ate quick taps) are off.
    private func freeTouches() {
        var ancestor = view.superview
        while let current = ancestor {
            for recognizer in current.gestureRecognizers ?? [] {
                recognizer.delaysTouchesBegan = false
                recognizer.delaysTouchesEnded = false
                recognizer.cancelsTouchesInView = false
                if current === view.window,
                   recognizer is UITapGestureRecognizer || recognizer is UIPanGestureRecognizer || String(describing: type(of: recognizer)).contains("DoubleTap") {
                    recognizer.isEnabled = false
                }
            }
            ancestor = current.superview
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        keys.hideLayoutHint()
        writer.leave()
        super.viewWillDisappear(animated)
#if DEBUG || ZN_INTERNAL_PERFORMANCE
        diagnosticMemoryTimer?.invalidate()
        diagnosticMemoryTimer = nil
#endif
        session?.invalidateRerank()
        bar.cancelCandidateInteraction()
        grid.cancelCandidateInteraction()
        pasteboardTimer?.invalidate()
        // A card left up would come back over another field, its 替换 aimed at text that isn't there.
        if !card.isHidden { closeCard() }
        session?.settleOffer()
        saveSentenceScorerStats()
        saveLearning()
        session?.detach()
        if let binding = modelBinding { Self.models.unbind(binding) }
        modelBinding = nil
    }

    private func saveLearning() {
        session?.settle()
        persistLearning()
    }

    /// iOS may end the keyboard without a viewWillDisappear (back to the home screen, the app
    /// suspended), so what was learned is written a few seconds after typing stops, not only then.
    private var saveTimer: Timer?
    private var savedClock = 0
    private static let saveDelay: TimeInterval = 3

    private func scheduleSave() {
        guard let clock = session?.learner.data.clock, clock != savedClock else { return }
        saveTimer?.invalidate()
        saveTimer = Timer.scheduledTimer(withTimeInterval: Self.saveDelay, repeats: false) { [weak self] _ in
            self?.persistLearning()
        }
    }

    /// Writes the picks and the touch model as they are, without waiting for a reading in progress.
    private func persistLearning() {
        saveTimer?.invalidate()
        saveTimer = nil
        flushPerf()
        typing.save(on: Self.saveQueue)
        guard let learner = session?.learner, learner.data.clock != savedClock else { return }
        // Encoded here, where the learner lives; written off the main thread, so a key pressed
        // just then doesn't wait for the file.
        let data = learner.data.encode()
        let file = Self.learnedFile
        Self.saveQueue.async {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
        savedClock = learner.data.clock
    }

    private static let saveQueue = DispatchQueue(label: "keyboard.save", qos: .utility)

    // MARK: 性能诊断

    private var perf = PerfReport()
    #if DEBUG || ZN_INTERNAL_PERFORMANCE
    private var stage3Timing: Stage3Timing?
    #endif
    private var pausedForHeat = false

    private static var phoneIsHot: Bool {
        ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
    }

    private func noteKeyTime(_ ms: Double) {
        #if DEBUG || ZN_INTERNAL_PERFORMANCE
        stage3Timing?.add(.touchBegin, milliseconds: ms)
        #endif
        perf.keys += 1
        perf.keyMillis += ms
        perf.keyMax = max(perf.keyMax, ms)
        if ms > 1000.0 / 60 { perf.slowKeys += 1 }
    }

    private func noteDelivery(_ ms: Double) {
        perf.deliveries += 1
        perf.deliveryMillis += ms
        perf.deliveryMax = max(perf.deliveryMax, ms)
        if ms > 50 { perf.slowDeliveries += 1 }
    }

    private func notePerfThermal() {
        perf.hottest = max(perf.hottest, ProcessInfo.processInfo.thermalState.rawValue)
    }

    /// ZN_INTERNAL_PERFORMANCE is an explicit compiler flag for internal Release builds.
    private func emitInternalPerformance() {
        #if DEBUG || ZN_INTERNAL_PERFORMANCE
        let baseTimings = session?.performance
        let modelTimings = Self.models.performance
        let stage3Snapshot = stage3Timing?.snapshot()
        Self.saveQueue.async {
            if let baseTimings { NSLog("ZnKeyboard base software timings\n%@", baseTimings.report()) }
            NSLog("ZnKeyboard AI software timings\n%@", modelTimings.report())
            if let stage3Snapshot {
                let report = (["ZnKeyboard Stage 3 touch timings", Stage3Timing.report(stage3Snapshot),
                               baseTimings?.report() ?? "", modelTimings.report()]).joined(separator: "\n")
                SharedSettings.appendStage3DiagnosticReport(report)
            }
        }
        #endif
    }

    /// Adds what was measured since the last time to the app's 性能诊断 page.
    private func flushPerf() {
        emitInternalPerformance()

        if let times = session?.takeDecodeTimes() {
            perf.decodes += times.count
            perf.decodeMillis += times.millis
            perf.decodeMax = max(perf.decodeMax, times.max)
        }
        notePerfThermal()
        perf.memoryPeak = max(perf.memoryPeak, Self.memoryFootprintMB())
        guard perf.keys > 0 || perf.decodes > 0 || perf.thermalPauses > 0 else { return }
        SharedSettings.addPerf(perf)
        // The load sizes stay with this keyboard: they are measured once, at load.
        let (open, engine, scorer) = (perf.memoryAtOpen, perf.memoryEngine, perf.memoryScorer)
        perf = PerfReport()
        (perf.memoryAtOpen, perf.memoryEngine, perf.memoryScorer) = (open, engine, scorer)
    }

    /// The memory iOS counts against the keyboard's limit, in megabytes.
    nonisolated private static func memoryFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        let proxy = textDocumentProxy
        writer.fieldChanged(isEmpty: !proxy.hasText && (proxy.documentContextBeforeInput ?? "").isEmpty)
        guard let session, !session.isComposing else { return }
        if textDocumentProxy.documentContextBeforeInput != expectedBefore {
            expectedBefore = textDocumentProxy.documentContextBeforeInput
            typing.learner.onContextChanged(expectedBefore)
            session.fieldChanged()
        }
        refreshTools()
    }

    override func selectionDidChange(_ textInput: UITextInput?) {
        super.selectionDidChange(textInput)
        refreshTools()
    }

    /// 翻译 greys out in an empty field and says 翻译选中 over a selection; only the tools change,
    /// so candidates on the bar are left alone.
    private func refreshTools() {
        guard let session, !session.isComposing, session.items.isEmpty else { return }
        render()
    }

    private func typed(_ text: String, _ tap: [Float]?, _ sample: TypingLearner.Sample?) {
        if restoreExpiry != nil { closeCard() }
        guard let session else { return }
        session.beginInputTiming()
        defer { session.endInputTiming() }
        hasNewCopy = false
        for character in text {
            typing.learner.onCommitted(character, sample)
            let wasComposing = session.composing
            session.type(character, tap: tap, sample: sample)
            // The first letter puts the bar in place of the tools at once; the candidates follow.
            if wasComposing.isEmpty, !session.composing.isEmpty { bar.beginComposing() }
        }
        afterKey(session)
    }

    private static let layoutHintLimit = 3
    /// In the keyboard's own defaults: without full access it can't write the shared ones, and the
    /// hint would never stop.
    private static let layoutHintKey = "layoutHintsShown"

    /// The first few times the keyboard opens, unless the layout menu has been used.
    private func hintLayoutIfNew() {
        let shown = UserDefaults.standard.integer(forKey: Self.layoutHintKey)
        guard shown < Self.layoutHintLimit else { return }
        UserDefaults.standard.set(shown + 1, forKey: Self.layoutHintKey)
        keys.showLayoutHint()
    }

    /// A letter of the top row or a mark held down: it went in as the finger landed, so it is taken
    /// back and its digit or other mark put in. A composition under way goes in first, as before any other mark.
    private func replaceTyped(with character: Character) {
        guard let session else { return }
        session.beginInputTiming()
        defer { session.endInputTiming() }
        typing.learner.onBackspace()
        session.backspace()
        typing.learner.onCommitted(character, nil)
        session.typeLiteral(String(character))
        afterKey(session)
    }

    /// The layout picked on the keyboard.
    private func chooseLayout(_ nine: Bool) {
        SharedSettings.nineKey = nine
        // Without full access the choice stays in the keyboard, and the app has nothing to read.
        if hasFullAccess { LayoutSignal.post() }
        showLayout(nine)
    }

    private func showLayout(_ nine: Bool) {
        keys.nineKey = nine
        session?.nineKey = nine
        heightConstraint?.constant = keyboardHeight
        render()
    }

    /// Whole characters, worked out from one reading of the field, as it updates late.
    private func moveCaret(_ steps: Int) {
        let proxy = textDocumentProxy
        let text = steps < 0
            ? String((proxy.documentContextBeforeInput ?? "").suffix(-steps))
            : String((proxy.documentContextAfterInput ?? "").prefix(steps))
        guard !text.isEmpty else { return }
        proxy.adjustTextPosition(byCharacterOffset: steps < 0 ? -text.utf16.count : text.utf16.count)
    }

    /// Taps in a row on an English 9-key key step through its letters.
    private func multiTap(_ letters: String, _ session: KeyboardSession) {
        let key = letters.lowercased()
        let now = CACurrentMediaTime()
        var index = 0
        var upper = letters != key
        if let last = lastMultiTap, last.letters == key, now - last.at < Self.multiTapWindow {
            index = (last.index + 1) % key.count
            upper = last.upper
            session.backspace()
        }
        lastMultiTap = (key, index, upper, now)
        let letter = String(Array(key)[index])
        session.type(Character(upper ? letter.uppercased() : letter))
    }

    private func pressed(_ key: KeyboardKeysView.Key) {
        if restoreExpiry != nil { closeCard() }
        guard let session else { return }
        session.beginInputTiming()
        defer { session.endInputTiming() }
        hasNewCopy = false
        if case .letters = key {} else { lastMultiTap = nil }
        switch key {
        case let .text(text):
            typed(text, nil, nil)
            return
        case let .literal(text):
            text.forEach { typing.learner.onCommitted($0, nil) }
            session.typeLiteral(text)
        case .space:
            typing.learner.onCommitted(" ", nil)
            session.space()
        case .backspace:
            typing.learner.onBackspace()
            session.backspace()
        case .deleteLine:
            typing.learner.onContextChanged(nil)
            deleteLine()
        case .returnKey:
            typing.learner.onCommitted("\n", nil)
            if !session.returnKey() { textDocumentProxy.insertText("\n") }
        case let .digit(digit): session.typeDigit(digit)
        case .punctuation: session.offerPunctuation()
        case .separator: session.separator()
        case .clear: session.discardComposition()
        case .emoji: session.offerEmoji()
        case let .letters(letters): multiTap(letters, session)
        case .language: session.toggleLanguage()
        case .nextKeyboard: advanceToNextInputMode()
        }
        afterKey(session)
    }

    private func afterKey(_ session: KeyboardSession) {
        if !session.isComposing { expectedBefore = textDocumentProxy.documentContextBeforeInput }
        keys.setChinese(session.language == .chinese)
        updateShift()
    }

    private func render() {
        guard let session else {
            bar.show(label: "词典没有加载", items: [], fixTitle: nil, expanded: false)
            return
        }
        let spellings = displayableSpellings
        layoutCard()
        let notice = session.isComposing ? session.notice : ""
        bar.showsLabel = spellings.isEmpty && !notice.isEmpty
        keys.setComposing(session.isComposing, choosingMark: session.offerSelection != nil,
                          spellings: spellings, spellingIndex: session.spellingIndex)
        let expanded = session.expanded && !session.items.isEmpty
        if expanded { grid.show(session.items) }
        if session.isComposing, savedTab != nil { savedTab = nil }
        if session.isComposing || savedTab != nil || hasNewCopy { choosingLanguage = false }
        let covered = savedTab != nil || choosingLanguage
        saved.isHidden = savedTab == nil
        languages.isHidden = !choosingLanguage
        if choosingLanguage { languages.show(selected: SharedSettings.translateLanguage, style: SharedSettings.translateStyle) }
        grid.isHidden = !expanded || covered
        keys.isHidden = expanded || covered
        if !session.isComposing, session.items.isEmpty {
            let proxy = textDocumentProxy
            let selected = !(proxy.selectedText ?? "").isEmpty
            let field = (proxy.documentContextBeforeInput ?? "") + (proxy.documentContextAfterInput ?? "")
            bar.showTools(languageName: SharedSettings.translateLanguage.chineseName, offering: hasNewCopy, saved: savedTab,
                          choosingLanguage: choosingLanguage,
                          hasText: selected || !field.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, selection: selected)
            return
        }
        bar.show(
            label: notice,
            items: session.items,
            fixTitle: session.canFix ? (session.isChoosingWord ? "取消" : (session.editCaret == nil ? "改词" : "完成")) : nil,
            expanded: expanded,
            selected: session.pointedItem ?? session.offerSelection,
            // Not over a punctuation offer or while picking a word to change.
            translatable: !session.items.isEmpty && session.offerSelection == nil && !session.isChoosingWord,
            // Right after a word goes in is when a sentence gets put right; what to say next
            // rarely needs the full list.
            polishable: !session.isComposing && !expanded && session.offerSelection == nil && !session.isChoosingWord,
            // Only ordinary candidates for the same letters keep the place the user swiped to.
            context: session.isComposing && session.offerSelection == nil && !session.isChoosingWord ? session.composing : nil
        )
    }

    // MARK: Clipboard and phrases

    /// Reading the clipboard can make iOS ask to paste; it happens only on a tap here.
    private func openSaved(_ tab: SavedTextPanelView.Tab) {
        var note: String?
        if tab == .clipboard {
            if hasFullAccess {
                let board = UIPasteboard.general
                let concealed = board.types.contains("org.nspasteboard.ConcealedType")
                if board.changeCount != SharedSettings.lastSavedPasteboard, board.hasStrings, !concealed, let text = readPasteboard().text {
                    SavedTexts.remember(text)
                }
                SharedSettings.lastSavedPasteboard = board.changeCount
            } else if SavedTexts.clipboard.isEmpty {
                note = "要记录剪贴板，请在「设置 → 通用 → 键盘 → 键盘 → ZnKeyboard」打开「允许完全访问」。"
            }
        }
        savedTab = tab
        saved.show(tab, tab == .clipboard ? SavedTexts.clipboard : tab == .phrases ? SavedTexts.phrases : [], note: note)
        render()
    }

    /// The bar's icon opens its panel, and closes it when it is already open.
    private func toggleSaved(_ tab: SavedTextPanelView.Tab) {
        if savedTab == tab { closeSaved() } else { openSaved(tab) }
    }

    private func closeSaved() {
        savedTab = nil
        render()
    }

    /// Deletes the line before the caret; at the start of a line, the line break.
    private func deleteLine() {
        session?.discardComposition()
        let proxy = textDocumentProxy
        var first = true
        for _ in 0..<Self.maxLineReads {
            let before = proxy.documentContextBeforeInput ?? ""
            if before.isEmpty { break }
            if before.hasSuffix("\n") {
                if first { proxy.deleteBackward() }
                break
            }
            let line = before.split(separator: "\n", omittingEmptySubsequences: false).last ?? ""
            for _ in 0..<line.count { proxy.deleteBackward() }
            first = false
        }
        expectedBefore = proxy.documentContextBeforeInput
    }

    // MARK: AI

    /// Whether something was copied since the last offer; this much reads nothing and asks nothing.
    private func noticeCopied() {
        guard hasFullAccess else { return }
        let board = UIPasteboard.general
        guard board.changeCount != SharedSettings.lastOfferedPasteboard else { return }
        SharedSettings.lastOfferedPasteboard = board.changeCount
        guard board.hasStrings else { return }
        hasNewCopy = true
        render()
    }

    private func cardAction() {
        if let step = cardStep {
            cardStep = nil
            step()
            return
        }
        guard let retry = afterConsent else {
            applyReplacement()
            return
        }
        SharedSettings.grantAIConsent()
        closeCard()
        retry()
    }

    /// The button's step belongs to the card it came with.
    private func dropCardStep() {
        cardStep = nil
        restoreExpiry?.cancel()
        restoreExpiry = nil
    }

    /// Nothing goes to an AI service before the user has said yes to that service.
    private func canUseAI(then retry: @escaping () -> Void) -> Bool {
        guard hasFullAccess else {
            showCardMessage("请在「设置 → 通用 → 键盘 → 键盘 → ZnKeyboard」打开「允许完全访问」。")
            return false
        }
        guard SharedSettings.provider.isConfigured else {
            showCardMessage("请打开 ZnKeyboard App，填写 API Key。")
            return false
        }
        guard SharedSettings.hasAIConsent else {
            replacement = nil
            dropCardStep()
            afterConsent = retry
            card.showResult(
                title: "发送前请确认",
                body: "翻译和润色会把你要处理的文字发给 \(SharedSettings.aiRecipientName)，由它按自己的隐私政策处理。文字不经过 ZnKeyboard 的服务器。同意后，用这个服务时不再询问。",
                actionTitle: "同意"
            )
            showCard()
            return false
        }
        return true
    }

    private func showCardMessage(_ message: String) {
        replacement = nil
        dropCardStep()
        card.showResult(title: "ZnKeyboard", body: message, actionTitle: nil)
        showCard()
    }

    private func showCard() {
        // A card over the clipboard or phrases would be two things at once.
        if savedTab != nil || choosingLanguage {
            savedTab = nil
            choosingLanguage = false
            render()
        }
        card.isHidden = false
        cardHeight.isActive = false
        layoutCard()
    }

    /// The result takes the bar's place; the bar comes back under it while typing the reply.
    private func layoutCard() {
        let showing = !card.isHidden
        let typing = session.map { $0.isComposing || !$0.items.isEmpty } ?? false
        let barShown = !showing || typing
        bar.isHidden = !barShown
        let barSize = barShown ? Self.barHeight : 0
        if barHeight.constant != barSize { barHeight.constant = barSize }
        let cardSize = showing
            ? card.systemLayoutSizeFitting(CGSize(width: view.bounds.width, height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
            : 0
        let height = Self.topMargin + keysHeight + barSize + cardSize
        if heightConstraint?.constant != height { heightConstraint?.constant = height }
    }

    private func closeCard() {
        afterConsent = nil
        dropCardStep()
        request?.cancel()
        replacement = nil
        card.isHidden = true
        cardHeight.isActive = true
        layoutCard()
        render()
    }

    /// What to do first, said where the user looks for it.
    private static let readHowTo = "剪贴板里还没有文字。先在聊天里长按对方发来的外文，点「拷贝」，再回到输入框，键盘上会出现「翻译刚复制的外文」。"

    /// Help's button: translates what was copied, or says how when nothing was.
    private func readFromBar() {
        if hasFullAccess, !UIPasteboard.general.hasStrings {
            showCardMessage(Self.readHowTo)
            return
        }
        readCopied()
    }

    /// The copied text, and whether iOS asked the user first: then the read waits for the answer.
    private func readPasteboard() -> (text: String?, wasAsked: Bool) {
        let started = Date()
        let text = UIPasteboard.general.string
        let wasAsked = Date().timeIntervalSince(started) > 0.4
        if SharedSettings.pasteAsks != wasAsked { SharedSettings.pasteAsks = wasAsked }
        return (text, wasAsked)
    }

    private func readCopied() {
        hasNewCopy = false
        render()
        guard canUseAI(then: { [weak self] in self?.readCopied() }) else { return }
        // Say once how to stop iOS asking.
        let (copied, wasAsked) = readPasteboard()
        var tip: String?
        if wasAsked, copied != nil, !SharedSettings.pasteTipShown {
            SharedSettings.pasteTipShown = true
            tip = "不想每次都确认？打开 ZnKeyboard App，点首页的「不再询问」。"
        }
        if let copied, !UIPasteboard.general.types.contains("org.nspasteboard.ConcealedType") {
            SavedTexts.remember(copied)
            SharedSettings.lastSavedPasteboard = UIPasteboard.general.changeCount
        }
        guard let text = copied?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            showCardMessage("没有读到复制的内容。可在「设置 → App → ZnKeyboard → 从其他 App 粘贴」选「允许」，以后就不用每次确认。")
            return
        }
        let language = SharedSettings.readingLanguage
        guard AIClient.isWorthReading(text, target: language) else {
            showCardMessage("复制的内容已经是\(language.chineseName)，或者不是需要翻译的文字。")
            return
        }
        run(title: "译文 · \(language.chineseName)", keepsResult: false, tip: tip, done: { SharedSettings.readTried = true }) { [client] in
            try await client.read(text, in: language, with: SharedSettings.provider)
        }
    }

    /// The selection, or else all the text the field shows around the caret, noted as what the
    /// result will replace. Nil, and says so, when there is none.
    private func textToRewrite() -> String? {
        let proxy = textDocumentProxy
        let selected = proxy.selectedText ?? ""
        let text = selected.isEmpty ? (proxy.documentContextBeforeInput ?? "") + (proxy.documentContextAfterInput ?? "") : selected
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showCardMessage("先输入文字，或选中一段文字。")
            return nil
        }
        replacement = (text, selected.isEmpty, text)
        return text
    }

    /// 翻译: polished, then written in the chosen language.
    private func rewrite() {
        guard canUseAI(then: { [weak self] in self?.rewrite() }), let text = textToRewrite() else { return }
        let language = SharedSettings.translateLanguage, style = SharedSettings.translateStyle
        run(title: "翻译 → \(language.chineseName)" + (style == .auto ? "" : " · \(style.chineseName)"), keepsResult: true, flowing: "正在翻译") { [client] in
            try await client.translate(text, to: language, style: style, with: SharedSettings.provider)
        }
    }

    /// The same text in its own language, put right.
    private func polish() {
        guard canUseAI(then: { [weak self] in self?.polish() }), let text = textToRewrite() else { return }
        run(title: "润色", keepsResult: true, flowing: "正在润色", unchanged: "这段文字已经通顺，不用修改。") { [client] in
            try await client.polish(text, with: SharedSettings.provider)
        }
    }

    /// [done] runs once a result has come back.
    /// [flowing]: an arrow moves while waiting, and the title gets ✓ with the result.
    /// [unchanged]: said instead of offering a replacement that changes nothing.
    private func run(title: String, keepsResult: Bool, tip: String? = nil, flowing: String? = nil, unchanged: String? = nil, done: (() -> Void)? = nil,
                     _ work: @escaping () async throws -> String) {
        request?.cancel()
        dropCardStep()
        let source = replacement
        card.showWorking(title: title, flowing: flowing)
        showCard()
        request = Task { @MainActor [weak self] in
            do {
                let result = try await work()
                guard let self, !Task.isCancelled else { return }
                let same = unchanged != nil && self.replacement.map {
                    $0.original.trimmingCharacters(in: .whitespacesAndNewlines) == result.trimmingCharacters(in: .whitespacesAndNewlines)
                } == true
                if same { self.replacement = nil } else if keepsResult { self.replacement?.text = result }
                let body = same ? unchanged ?? result : tip.map { result + "\n\n" + $0 } ?? result
                self.card.showResult(title: flowing != nil ? "✓ " + title : title, body: body, actionTitle: keepsResult && !same ? "替换" : nil)
                self.showCard()
                done?()
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.replacement = nil
                let again = AIClient.isWorthRetrying(error)
                if again {
                    self.cardStep = { [weak self] in
                        self?.replacement = source
                        self?.run(title: title, keepsResult: keepsResult, tip: tip, flowing: flowing, unchanged: unchanged, done: done, work)
                    }
                }
                self.card.showResult(title: title, body: AIClient.message(for: error, chinese: true), actionTitle: again ? "重试" : nil)
                self.showCard()
            }
        }
    }

    private func applyReplacement() {
        guard let replacement else { return }
        let proxy = textDocumentProxy
        // Typing, moving the caret or another field since it was sent: replacing now would delete
        // the wrong text, so nothing changes.
        let now = replacement.wholeField
            ? (proxy.documentContextBeforeInput ?? "") + (proxy.documentContextAfterInput ?? "")
            : proxy.selectedText ?? ""
        guard now == replacement.original else {
            self.replacement = nil
            card.showResult(title: "ZnKeyboard", body: "文字已经改动，请再点一次翻译或润色。", actionTitle: nil)
            showCard()
            return
        }
        if replacement.wholeField {
            // To the end of what was read (UTF-16 offsets, like every caret move here), then back over it.
            proxy.adjustTextPosition(byCharacterOffset: (proxy.documentContextAfterInput ?? "").utf16.count)
            for _ in 0..<replacement.original.count { proxy.deleteBackward() }
        }
        proxy.insertText(replacement.text)
        expectedBefore = proxy.documentContextBeforeInput
        // What followed the old text says nothing about the new one.
        typing.learner.onContextChanged(expectedBefore)
        session?.fieldChanged()
        closeCard()
        offerOriginal(replacement.original, insteadOf: replacement.text)
    }

    /// For a few seconds, or until a key is pressed, the text just replaced can come back.
    private func offerOriginal(_ original: String, insteadOf text: String) {
        cardStep = { [weak self] in self?.restore(original, insteadOf: text) }
        card.showResult(title: "✓ 已替换", body: "不满意可以换回原来的文字。", actionTitle: "恢复原文")
        showCard()
        let expiry = DispatchWorkItem { [weak self] in self?.closeCard() }
        restoreExpiry = expiry
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: expiry)
    }

    private func restore(_ original: String, insteadOf text: String) {
        let proxy = textDocumentProxy
        let before = proxy.documentContextBeforeInput ?? ""
        // The caret must still be right after the new text. A long one may be shown only in part.
        let inPlace = before.hasSuffix(text)
            || before.count >= 20 && text.hasSuffix(before) && (proxy.documentContextAfterInput ?? "").isEmpty
        guard inPlace else {
            showCardMessage("文字已经改动，不能恢复原文。")
            return
        }
        for _ in 0..<text.count { proxy.deleteBackward() }
        proxy.insertText(original)
        expectedBefore = proxy.documentContextBeforeInput
        typing.learner.onContextChanged(expectedBefore)
        session?.fieldChanged()
        closeCard()
    }

    // MARK: TextTarget

    var textBeforeCaret: String? { textDocumentProxy.documentContextBeforeInput }

    func setMarkedText(_ text: String) { writer.compose(text) }

    func commitText(_ text: String) { writer.commit(text) }

    func pickText(_ text: String) { writer.pick(text) }

    func deleteBackward() {
        writer.settle()
        textDocumentProxy.deleteBackward()
    }

    // MARK: MarkableField

    func markInField(_ text: String) {
        textDocumentProxy.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0))
    }

    func unmarkField() { textDocumentProxy.unmarkText() }

    func insertInField(_ text: String) { textDocumentProxy.insertText(text) }
}

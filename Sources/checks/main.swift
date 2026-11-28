import Foundation
@_spi(Testing) import PinyinCore

// Checks that need no network or device: swift run -c release checks <dict.bin> <lm.bin> <bench.tsv> <kotlin --learn cases.tsv>
var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: Any = "") {
    print(ok ? "ok  " : "FAIL", name, ok ? "" : "\(detail)")
    if !ok { failures += 1 }
}

func shiftStateChecks() {
    var shift = ShiftStateMachine(doubleTapInterval: 0.30)
    check("shift starts off", shift.mode == .off)

    shift.shiftTapped(beganAt: 0.00, endedAt: 0.04)
    check("single shift enters one-shot", shift.mode == .oneShot)
    check("one-shot is consumed by a letter", shift.consumeLetter() && shift.mode == .off)

    shift.shiftTapped(beganAt: 1.00, endedAt: 1.04)
    shift.shiftTapped(beganAt: 1.15, endedAt: 1.19)
    check("sequential double shift locks", shift.mode == .locked)
    check("letters preserve caps lock", !shift.consumeLetter() && shift.mode == .locked)
    shift.setAutomaticShift(false)
    check("automatic capitalization cannot clear caps lock", shift.mode == .locked)
    shift.shiftTapped(beganAt: 2.00, endedAt: 2.04)
    check("shift unlocks caps lock", shift.mode == .off)

    shift.shiftTapped(beganAt: 3.00, endedAt: 3.04)
    shift.shiftTapped(beganAt: 3.36, endedAt: 3.40)
    check("late second tap does not lock and behaves as one-shot", shift.mode == .oneShot)
    shift.shiftTapped(beganAt: 3.50, endedAt: 3.54)
    check("late tap starts a fresh double-tap window", shift.mode == .locked)

    shift.reset()
    shift.shiftTapped(beganAt: 4.00, endedAt: 4.04)
    shift.shiftCancelled()
    check("cancelled shift does not change one-shot or count as a tap", shift.mode == .oneShot)
    shift.shiftTapped(beganAt: 4.15, endedAt: 4.19)
    check("two completed taps still lock after an intervening cancellation", shift.mode == .locked)

    shift.reset()
    shift.shiftTapped(beganAt: 5.00, endedAt: 5.05)
    shift.shiftTapped(beganAt: 5.02, endedAt: 5.08)
    check("overlapping touches cannot form a double tap", shift.mode == .oneShot)
    shift.reset()
    shift.setAutomaticShift(true)
    check("sentence capitalization enters one-shot", shift.mode == .oneShot)
    shift.setAutomaticShift(false)
    check("automatic capitalization clears its one-shot state", shift.mode == .off)
    shift.shiftTapped(beganAt: 6.00, endedAt: 6.04)
    shift.shiftTapped(beganAt: 6.10, endedAt: 6.14)
    shift.reset()
    check("language change reset clears lock and tap history", shift.mode == .off)
}

func touchLearningChecks() {
    let suiteName = "znkeyboard-checks-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    check("key sound defaults off", !SharedSettings.flag("keySound", default: false, in: defaults))
    check("key popup defaults off", !SharedSettings.flag("keyPopup", default: false, in: defaults))
    check("haptics remain enabled for lighter feedback", SharedSettings.flag("haptics", default: true, in: defaults))
    defaults.set(true, forKey: "keySound")
    defaults.set(true, forKey: "keyPopup")
    check("key sound preserves explicit enabled choice", SharedSettings.flag("keySound", default: false, in: defaults))
    check("key popup preserves explicit enabled choice", SharedSettings.flag("keyPopup", default: false, in: defaults))
    defaults.set(false, forKey: "keySound")
    defaults.set(false, forKey: "keyPopup")
    check("key sound preserves explicit disabled choice", !SharedSettings.flag("keySound", default: false, in: defaults))
    check("key popup preserves explicit disabled choice", !SharedSettings.flag("keyPopup", default: false, in: defaults))
    check("touch learning defaults off without overwriting saved choices",
          !SharedSettings.adaptiveTouch(in: defaults))
    defaults.set(true, forKey: "adaptiveTouch")
    check("touch learning preserves existing enabled choice", SharedSettings.adaptiveTouch(in: defaults))
    defaults.set(false, forKey: "adaptiveTouch")
    check("touch learning preserves existing disabled choice", !SharedSettings.adaptiveTouch(in: defaults))

    let model = TouchModel()
    let language = CharLanguageModel()
    var now: Int64 = 1
    let learner = TypingLearner(touchModel: { model }, languageModel: { language }, clock: { now })
    let xs = (0..<26).map { 20 + Float($0) * 36 }
    let geometry = KeyGeometry(centersX: xs, centersY: [Float](repeating: 24, count: 26), pitchX: 36, pitchY: 48)
    model.learn(0, dx: 4, dy: 0, pitchX: 36, pitchY: 48)
    let retained = model.sampleCount
    let queued = TypingLearner.Sample(letter: 0, x: xs[0] + 12, y: 24, keys: geometry)
    learner.onCommitted("a", queued)
    learner.touchLearningEnabled = false
    now += 1
    learner.flush()
    check("disabling isolates queued touch samples and retains learned model", model.sampleCount == retained)

    let disabledSample = TypingLearner.Sample(letter: 1, x: xs[1], y: 24, keys: geometry)
    learner.correct(disabledSample, 0)
    learner.onCommitted("b", disabledSample)
    learner.flush()
    check("disabled touch learning ignores correction and confirmation", model.sampleCount == retained)
    learner.touchLearningEnabled = true
    learner.onCommitted("a", TypingLearner.Sample(letter: 0, x: xs[0] + 12, y: 24, keys: geometry))
    learner.flush()
    check("reenabling resumes touch learning", model.sampleCount > retained)

    let decoder = TouchDecoder(touchModel: { model }, languageModel: { language })
    let pointX = xs[0] + 14
    let personalized = decoder.letterCosts(x: pointX, y: 24, keys: geometry, usePersonalizedModel: true)
    let disabled = decoder.letterCosts(x: pointX, y: 24, keys: geometry, usePersonalizedModel: false)
    let neutral = TouchDecoder(touchModel: { TouchModel() }, languageModel: { CharLanguageModel() })
        .letterCosts(x: pointX, y: 24, keys: geometry, usePersonalizedModel: false)
    check("disabled decoding omits personal offset while retaining base neighbor tolerance",
          disabled == neutral && disabled[0].isFinite && disabled[1].isFinite && personalized != disabled)
}

/// Answers every request from [StubProtocol.replies], recording what was sent.
final class StubProtocol: URLProtocol {
    nonisolated(unsafe) static var replies: [(Int, String)] = []
    nonisolated(unsafe) static var bodies: [[String: Any]] = []
    nonisolated(unsafe) static var requests: [URLRequest] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        Self.requests.append(request)
        var data = request.httpBody
        if data == nil, let stream = request.httpBodyStream {
            stream.open()
            var bytes = [UInt8](repeating: 0, count: 65536)
            let count = stream.read(&bytes, maxLength: bytes.count)
            data = Data(bytes.prefix(max(count, 0)))
            stream.close()
        }
        if let data, let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { Self.bodies.append(body) }
        let (code, text) = Self.replies.removeFirst()
        let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

func reply(_ text: String) -> String {
    let content = String(data: try! JSONSerialization.data(withJSONObject: ["text": text]), encoding: .utf8)!
    let root: [String: Any] = ["choices": [["finish_reason": "stop", "message": ["content": content]]]]
    return String(data: try! JSONSerialization.data(withJSONObject: root), encoding: .utf8)!
}

func aiChecks() async {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [StubProtocol.self]
    let client = AIClient(session: URLSession(configuration: config), busyDelaysMs: [1, 1])
    let provider = AIProvider(baseURL: "https://api.example.com/", model: "m", apiKey: "test-key")
    StubProtocol.replies = [(200, reply("Hello there."))]
    let text = try? await client.check("helo", with: provider)
    check("polish returns the text", text == "Hello there.", text as Any)
    check("address and key", StubProtocol.requests.last?.url?.absoluteString == "https://api.example.com/chat/completions" &&
        StubProtocol.requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
    let system = ((StubProtocol.bodies.last?["messages"] as? [[String: Any]])?.first?["content"] as? String) ?? ""
    check("polish uses the rewrite prompt", system.contains("rewrite assistant"), system.prefix(60))
    StubProtocol.replies = [(200, reply("Hola."))]
    _ = try? await client.translate("你好", to: TranslateLanguage.all[3], with: provider)
    let translated = ((StubProtocol.bodies.last?["messages"] as? [[String: Any]])?.first?["content"] as? String) ?? ""
    check("translate names the language", translated.contains("written in Spanish") && !translated.contains("{language}"))
    StubProtocol.replies = [(200, reply("Hi"))]
    _ = try? await client.read("你好吗", in: TranslateLanguage.all[1], with: provider)
    let read = ((StubProtocol.bodies.last?["messages"] as? [[String: Any]])?.first?["content"] as? String) ?? ""
    check("Chinese reads as English", read.contains("English"), read.prefix(80))
    StubProtocol.replies = [(503, "busy"), (503, "busy"), (200, reply("Done"))]
    let retried = try? await client.check("x", with: provider)
    check("busy provider is tried again", retried == "Done", retried as Any)
    StubProtocol.replies = [(400, "response_format is not supported"), (200, reply("Plain"))]
    let fallback = try? await client.check("x", with: provider)
    check("falls back from json_schema", fallback == "Plain" && (StubProtocol.bodies.last?["response_format"] as? [String: Any])?["type"] as? String == "json_object")
    StubProtocol.replies = [(401, "bad key")]
    do { _ = try await client.check("x", with: provider); check("401 throws", false) } catch {
        check("401 says the key", AIClient.message(for: error, chinese: true).contains("API Key"))
    }
    // Google's reply to a wrong key, as its OpenAI endpoint sends it.
    StubProtocol.replies = [(400, "[{\"error\":{\"code\":400,\"message\":\"Please pass a valid API key\",\"status\":\"INVALID_ARGUMENT\"}}]")]
    do { _ = try await client.check("x", with: provider); check("Google 400 throws", false) } catch {
        let said = AIClient.message(for: error, chinese: true)
        check("Google's 400 says the key", said.contains("API Key 无效"), said)
    }
    StubProtocol.replies = [(200, "{\"choices\":[{\"finish_reason\":\"length\",\"message\":{\"content\":\"{\"}}]}")]
    do { _ = try await client.check("x", with: provider); check("cut off throws", false) } catch {
        check("cut off is too long", (error as? AIError) == .tooLong)
    }
    do { _ = try await client.check("x", with: AIProvider(baseURL: "http://x.test", model: "m", apiKey: "k")); check("http refused", false) } catch {
        check("http refused", (error as? AIError) == .badAddress)
    }
    StubProtocol.replies = [(200, "{\"data\":[{\"id\":\"models/gemini-x\"},{\"id\":\"text-embedding-1\"},{\"id\":\"deepseek-flash\"}]}")]
    let listed = (try? await client.models(provider)) ?? []
    check("model list drops the unusable", listed == ["deepseek-flash", "gemini-x"], listed)
    check("worth reading", AIClient.isWorthReading("Hello there", target: TranslateLanguage.all[1]))
    check("Chinese not offered", !AIClient.isWorthReading("你好世界", target: TranslateLanguage.all[1]))
    check("links not offered", !AIClient.isWorthReading("https://a.com/1", target: TranslateLanguage.all[1]))
}

func learningChecks(_ args: [String]) {
    // dict.bin lm.bin bench.tsv learn-cases.tsv (see README); with fewer, the checks that need
    // them are skipped instead of indexing past the arguments.
    guard args.count > 2 else { print("learning checks skipped: pass dict.bin and lm.bin"); return }
    guard let dict = MappedDictionary(path: args[1]), let model = LanguageModel(path: args[2]) else { fatalError("load") }
    let lexicon = PinyinLexicon(dictionary: dict, model: model)
    let engine = PinyinEngine(lexicon: lexicon)
    let learner = PinyinLearner(data: PinyinUserData(), lexicon: lexicon)
    func top(_ input: String) -> [String] { engine.candidates(input).prefix(8).map(\.text) }
    check("建设 starts behind", top("js").first != "建设", top("js"))
    for _ in 0..<3 { learner.onPick("建设", ["jian", "she"], byHand: true); learner.onCompositionDone(); learner.breakChain() }
    check("picks move 建设 first", top("js").first == "建设", top("js"))
    learner.forget("建设")
    check("forgetting moves it back", top("js").first != "建设", top("js"))
    let context = lexicon.matches([LexiconPiece("js", isPrefix: true)], limit: 1)
    _ = context
    let restored = PinyinUserData.decode(learner.data.encode())
    check("user data round-trips", restored != nil)

    // The same run as Kotlin's --learn: full pinyin in order, picking the right words each time.
    guard args.count > 4 else { print("learn run skipped: pass bench.tsv and learn-cases.tsv"); return }
    let bench = try! String(contentsOfFile: args[3], encoding: .utf8).split(separator: "\n")
    var pinyin: [String: String] = [:]
    for line in bench where !line.hasPrefix("#") {
        let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        if f.count >= 5, f[0] == "full" { pinyin[f[2]] = f[4] }
    }
    guard let fresh = MappedDictionary(path: args[1]), let freshModel = LanguageModel(path: args[2]) else { fatalError("load") }
    let lexicon2 = PinyinLexicon(dictionary: fresh, model: freshModel)
    let engine2 = PinyinEngine(lexicon: lexicon2)
    let learner2 = PinyinLearner(data: PinyinUserData(), lexicon: lexicon2)
    func expectedWords(_ text: String, _ syllables: [String]) -> [Word]? {
        let characters = Array(text)
        guard syllables.count == characters.count else { return nil }
        var best = [[Word]?](repeating: nil, count: syllables.count + 1)
        best[0] = []
        for start in syllables.indices {
            guard let here = best[start] else { continue }
            for end in (start + 1)...min(syllables.count, start + 6) {
                let pieces = syllables[start..<end].map { LexiconPiece($0, isPrefix: false) }
                let piece = String(characters[start..<end])
                guard let match = lexicon2.matches(pieces, limit: 200).first(where: { $0.word.text == piece }) else { continue }
                if best[end] == nil || best[end]!.count > here.count + 1 { best[end] = here + [match.word] }
            }
        }
        return best[syllables.count]
    }
    var cases = 0, same = 0, shown = 0
    for line in try! String(contentsOfFile: args[4], encoding: .utf8).split(separator: "\n").dropFirst() {
        let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard f.count >= 5, f[0] == "full", let spelled = pinyin[f[2]] else { continue }
        let found = engine2.candidates(f[2])
        let mine = found.first { $0.consumed >= f[2].utf8.count }?.text ?? ""
        cases += 1
        if mine == f[4] { same += 1 } else if shown < 8 { shown += 1; print("  diff", f[2], "kt:", f[4], "swift:", mine) }
        let right = found.first?.text == f[3] && (found.first?.consumed ?? 0) >= f[2].utf8.count
        for word in expectedWords(f[3], spelled.split(separator: " ").map(String.init)) ?? [] {
            learner2.onPick(word.text, word.syllables, byHand: !right, id: word.id)
        }
        learner2.onCompositionDone()
        learner2.breakChain()
    }
    check("learning run matches Android (\(same)/\(cases))", same == cases)
}

/// A text field in memory, with marked text like a real one.
final class FakeField: TextTarget {
    var text = ""
    var marked = ""
    var textBeforeCaret: String? { text }
    func setMarkedText(_ text: String) { marked = text }
    func commitText(_ text: String) { marked = ""; self.text += text }
    func deleteBackward() { if !text.isEmpty { text.removeLast() } }
}

func fuzzyChecks(_ args: [String]) {
    guard args.count > 2 else { print("fuzzy checks skipped: pass dict.bin and lm.bin"); return }
    guard let dict = MappedDictionary(path: args[1]), let model = LanguageModel(path: args[2]) else { fatalError("load") }
    let strict = PinyinEngine(lexicon: PinyinLexicon(dictionary: dict, model: model, fuzzy: []))
    let loose = PinyinEngine(lexicon: PinyinLexicon(dictionary: dict, model: model, fuzzy: .all))
    let plain = strict.candidates("shang").prefix(20).map(\.text)
    let folded = loose.candidates("san").prefix(20).map(\.text)
    check("fuzzy on finds 上 for san", folded.contains("上"), folded)
    // Another split of the whole input, among the first candidates: yu e, xi an.
    let yue = loose.candidates("yue").prefix(6).map(\.text)
    check("yue offers 余额 on the first screen", yue.contains("余额") && yue.first != "余额", yue)
    let xian = loose.candidates("xian").prefix(6).map(\.text)
    check("xian offers 西安 on the first screen", xian.contains("西安") && xian.first != "西安", xian)
    let jian = loose.candidates("jian").prefix(6).map(\.text)
    check("jian offers no rare split like 积案", !jian.contains("积案") && !jian.contains("几案"), jian)
    check("fuzzy off keeps san apart", !strict.candidates("san").prefix(20).map(\.text).contains("上") && plain.contains("上"))
}

func sessionChecks(_ args: [String]) {
    guard args.count > 2 else { print("session checks skipped: pass dict.bin and lm.bin"); return }
    guard let dict = MappedDictionary(path: args[1]), let model = LanguageModel(path: args[2]) else { fatalError("load") }
    let lexicon = PinyinLexicon(dictionary: dict, model: model)
    let learner = PinyinLearner(data: PinyinUserData(), lexicon: lexicon)
    let words = try! String(contentsOfFile: "Sources/PinyinCore/Resources/english.txt", encoding: .utf8)
    let field = FakeField()
    let session = KeyboardSession(lexicon: lexicon, learner: learner, english: EnglishWords(words: words), target: field)
    let uppercaseField = FakeField()
    let uppercaseSession = KeyboardSession(lexicon: lexicon,
                                          learner: PinyinLearner(data: PinyinUserData(), lexicon: lexicon),
                                          english: EnglishWords(words: words), target: uppercaseField)
    uppercaseSession.type("N")
    check("Chinese uppercase remains direct text, not normalized pinyin",
          uppercaseField.text == "N" && !uppercaseSession.isComposing, uppercaseField.text)
    let uppercaseComposeField = FakeField()
    let uppercaseComposeSession = KeyboardSession(lexicon: lexicon,
                                                  learner: PinyinLearner(data: PinyinUserData(), lexicon: lexicon),
                                                  english: EnglishWords(words: words), target: uppercaseComposeField)
    "ni".forEach { uppercaseComposeSession.type($0) }
    let beforeUppercase = uppercaseComposeSession.candidates.first?.text ?? ""
    uppercaseComposeSession.type("A")
    check("Chinese uppercase after pinyin commits the current candidate then the letter",
          !beforeUppercase.isEmpty && uppercaseComposeField.text == beforeUppercase + "A" && !uppercaseComposeSession.isComposing,
          uppercaseComposeField.text)
    func typed(_ text: String) { text.forEach { session.type($0) } }
    func reset() { while session.isComposing { session.backspace() }; field.text = ""; session.fieldChanged() }

    let backgroundField = FakeField()
    let background = KeyboardSession(lexicon: lexicon, learner: learner, english: EnglishWords(words: words), target: backgroundField, decodesInBackground: true)
    "wogenniyikuaichifan".forEach { background.type($0) }
    check("background letters show at once", backgroundField.marked == "wogenniyikuaichifan" && background.composing == "wogenniyikuaichifan")
    background.settle()
    typed("wogenniyikuaichifan")
    check("background reads as the foreground", background.candidates.map(\.text) == session.candidates.map(\.text), background.candidates.first?.text as Any)
    background.backspace()
    background.backspace()
    background.space()
    check("space waits for the candidates", !background.isComposing && backgroundField.text.hasPrefix("我跟你一块"), backgroundField.text)
    reset()

    typed("nihao")
    check("letters are marked", field.marked == "nihao" && session.label == "nihao", session.label)
    session.space()
    check("space commits the top", field.text == "你好" && !session.isComposing, field.text)
    check("predictions follow a commit", !session.predictions.isEmpty)
    session.type(",")
    check("Chinese comma", field.text == "你好，", field.text)
    typed("women"); session.backspace(); session.backspace()
    check("backspace edits the letters", session.composing == "wom", session.composing)
    reset()

    typed("wogenniyikuaichfan")
    check("slip corrected", session.candidates.first?.text == "我跟你一块吃饭", session.candidates.first?.text as Any)
    session.editPinyin()
    let offset = Array("wogenniyikuaich").count
    session.moveCaret(offset)
    session.type("i")
    check("letter inserted at the caret", session.composing == "wogenniyikuaichifan" && session.editCaret == offset + 1, session.composing)
    session.backspace()
    check("backspace at the caret", session.composing == "wogenniyikuaichfan", session.composing)
    session.tapFix()
    check("done leaves editing", session.editCaret == nil)
    reset()

    typed("womenxiawukaihui")
    let sentence = session.candidates.first?.text ?? ""
    session.tapFix()
    check("choosing a word lists the parts", session.isChoosingWord && session.items.count >= 2, session.items)
    session.tapItem(0)
    check("a word with no others says so in the bar", session.label.contains("没有其他"), session.label)
    session.clearHint()
    for index in 1..<session.items.count where !session.label.hasPrefix("把「") { session.tapItem(index); session.clearHint() }
    check("alternatives listed", session.label.hasPrefix("把「"), session.label)
    session.tapItem(0)
    check("swap changes the sentence", session.candidates.first?.text != sentence && !session.isChoosingWord, session.candidates.first?.text as Any)
    session.space()
    check("the fixed sentence is committed", field.text.count == sentence.count, field.text)
    reset()

    typed("wandian"); session.space()
    typed("baojiadan")
    let firstPick = session.items.first ?? ""
    session.tapItem(0)
    check("tap commits the candidate", field.text.hasSuffix(firstPick), field.text)
    reset()

    typed("meeting")
    check("English word offered", session.items.contains("meeting"), session.items.prefix(4))
    let at = session.items.firstIndex(of: "meeting") ?? 0
    session.tapItem(at)
    typed("nihao"); session.space()
    check("English word committed", field.text.hasPrefix("meeting"), field.text)
    reset()

    session.type("I")
    session.type("t")
    check("capital starts English", field.text == "It" && !session.isComposing, field.text)
    session.space()
    check("space ends it", field.text == "It ", field.text)
    typed("ni")
    check("pinyin again", session.isComposing, field.text)
    reset()

    typed("nihao")
    check("return puts the letters in", session.returnKey() && field.text == "nihao", field.text)
    check("return passes on when idle", !session.returnKey())
    reset()

    session.toggleLanguage()
    typed("hi.")
    check("English keyboard types directly", field.text == "hi.", field.text)
    session.toggleLanguage()
    reset()

    typed("123")
    check("digits go in", field.text == "123", field.text)
    session.type(".")
    check("a dot after digits stays a dot", field.text == "123.", field.text)
    reset()

    typed("ni"); session.space(); session.space(); session.space()
    check("two spaces make a full stop", field.text.hasSuffix("。"), field.text)
    reset()

    typed("xi'an")
    check("separator kept", session.composing == "xi'an" && session.candidates.first?.text == "西安", session.candidates.first?.text as Any)
    session.space()
    check("separator not typed", field.text == "西安", field.text)
    reset()

    field.text = "这项"
    typed("js")
    check("text before the caret guides 简拼", session.candidates.first?.text == "技术", session.candidates.first?.text as Any)
    reset()
    typed("jjfa")
    check("initials word leads", session.candidates.first?.text == "解决方案", session.candidates.first?.text as Any)
    reset()

    typed("nihao")
    session.longPressItem(0)
    check("nothing to forget says so", session.label.contains("没有学习记录") || session.label.contains("已删除"), session.label)
    session.clearHint()
    reset()
    check("backspace deletes in the field", { field.text = "你好"; session.backspace(); return field.text == "你" }(), field.text)
}


/// A deterministic substitute for the optional whole-sentence model.
final class FixedScorer: SentenceScorer {
    let scores: [Float]
    private(set) var inputs: [[String]] = []
    init(_ scores: [Float]) { self.scores = scores }
    func score(_ texts: [String]) -> [Float]? {
        inputs.append(texts)
        return scores
    }
}

func candidateRecord(_ c: PinyinEngine.Candidate) -> [String: Any] {
    [
        "text": c.text, "consumed": c.consumed, "syllables": c.syllables,
        "spelling": c.spelling as Any? ?? NSNull(), "id": c.id,
        "parts": c.parts.map { parts in
            parts.map { ["text": $0.text, "syllables": $0.syllables, "id": $0.id, "trade": $0.trade] as [String: Any] }
        } as Any? ?? NSNull()
    ]
}

func candidateGoldens(_ args: [String]) {
    guard let path = ProcessInfo.processInfo.environment["ZN_STAGE1_GOLDEN"] else { return }
    let dict = MappedDictionary(path: args[1])!
    let model = LanguageModel(path: args[2])!
    var records: [String: Any] = [:]
    let lexicon = PinyinLexicon(dictionary: dict, model: model)
    let engine = PinyinEngine(lexicon: lexicon)
    let decoder = SentenceDecoder(lexicon: lexicon)
    let lateInput = "simananzhui"
    let inputs = ["nihao", "js", "jjfa", "yue", "xian", "xi'an", "wogenniyikuaichifan", "zheshiyigehenhaodefangfa", lateInput]
    for input in inputs {
        for context in [nil, SentenceDecoder.Context(text: "这项", id: -1)] {
            engine.scorer = nil
            let key = input + (context == nil ? "" : "/context")
            records[key + "/basic"] = engine.candidates(input, before: context).map(candidateRecord)
            let hypotheses = decoder.decode(input, before: context, limit: 8)
            engine.mayScore = { false }
            engine.scorer = FixedScorer([])
            records[key + "/AI-base"] = engine.candidates(input, before: context).map(candidateRecord)
            engine.mayScore = { true }
            for index in [6, 7] where hypotheses.indices.contains(index) {
                let scores = hypotheses.indices.map { $0 == index ? Float(0) : Float(-10000) }
                let scorer = FixedScorer(scores)
                engine.scorer = scorer
                let final = engine.candidates(input, before: context)
                check("hypothesis \(index + 1) promoted for \(key)",
                      scorer.inputs == [hypotheses.map(\.text)] && final.first?.text == hypotheses[index].text)
                records[key + "/promote-\(index + 1)"] = ["candidates": final.map(candidateRecord), "inputs": scorer.inputs, "scores": scores]
            }
            if hypotheses.count > 1 {
                let scorer = FixedScorer(hypotheses.indices.map { $0.isMultiple(of: 2) ? 0 : -0.0 })
                engine.scorer = scorer
                records[key + "/zero"] = engine.candidates(input, before: context).map(candidateRecord)
            }
        }
    }
    check("golden contains both late promotions",
          records.keys.contains { $0.hasSuffix("/promote-7") } && records.keys.contains { $0.hasSuffix("/promote-8") })
    do {
        engine.scorer = FixedScorer([])
        engine.mayScore = { false }
        let base = engine.candidates(lateInput)
        engine.mayScore = { true }
        for scores: [Float] in [[0], [.nan] + Array(repeating: 0, count: 7), [.infinity] + Array(repeating: 0, count: 7)] {
            engine.scorer = FixedScorer(scores)
            check("invalid score batch preserves complete base", engine.candidates(lateInput) == base)
        }
    }
    records["no-language-model"] = PinyinEngine(lexicon: PinyinLexicon(dictionary: dict, model: nil)).candidates("nihao").map(candidateRecord)
    records["nine-key"] = engine.nineKeyCandidates("64426").map(candidateRecord)
    let sessionLexicon = PinyinLexicon(dictionary: dict, model: model)
    let learner = PinyinLearner(data: PinyinUserData(), lexicon: sessionLexicon)
    let field = FakeField()
    let english = EnglishWords(words: try! String(contentsOfFile: "Sources/PinyinCore/Resources/english.txt", encoding: .utf8))
    let session = KeyboardSession(lexicon: sessionLexicon, learner: learner, english: english, target: field)
    for input in ["nihao", "hello", "wogenniyikuaichifan"] {
        input.forEach { session.type($0) }
        records[input + "/session"] = session.candidates.map(candidateRecord)
        session.space()
        records[input + "/space"] = field.text
    }
    records["learning"] = learner.data.encode().base64EncodedString()
    let url = URL(fileURLWithPath: path)
    let expected = try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    func comparable(_ value: Any?, key: String) -> Data? {
        guard let value else { return nil }
        if key == "learning", let encoded = value as? String, let bytes = Data(base64Encoded: encoded) {
            // PinyinUserData encodes dictionary entries in unspecified order.
            let lines = String(decoding: bytes, as: UTF8.self).split(separator: "\n").sorted()
            return Data(lines.joined(separator: "\n").utf8)
        }
        return try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed])
    }
    let changed = Set(expected.keys).union(records.keys).sorted().filter {
        comparable(expected[$0], key: $0) != comparable(records[$0], key: $0)
    }
    check("full candidate metadata and learning match Build 35", changed.isEmpty, changed)
}


final class GatedScorer: SentenceScorer, @unchecked Sendable {
    let release = DispatchSemaphore(value: 0)
    private let promoteLast: Bool
    init(promoteLast: Bool = false) { self.promoteLast = promoteLast }

    private let lock = NSLock()
    private var inputs: [[String]] = []
    private var active = 0
    private var maximum = 0
    var calls: [[String]] { lock.lock(); defer { lock.unlock() }; return inputs }
    var maxActive: Int { lock.lock(); defer { lock.unlock() }; return maximum }
    var activeCalls: Int { lock.lock(); defer { lock.unlock() }; return active }

    func score(_ texts: [String]) -> [Float]? {
        lock.lock()
        inputs.append(texts)
        let first = inputs.count == 1
        active += 1
        maximum = max(maximum, active)
        lock.unlock()
        let released = !first || release.wait(timeout: .now() + 10) == .success
        lock.lock()
        active -= 1
        lock.unlock()
        guard released else { return nil }
        return texts.indices.map { promoteLast && $0 != texts.count - 1 ? -10000 : 0 }
    }
}

@MainActor func eventually(_ condition: () -> Bool) async -> Bool {
    let deadline = DispatchTime.now() + .seconds(5)
    while DispatchTime.now() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 1_000_000)
    }
    return condition()
}

@MainActor func coordinatorChecks() async {
    let scorer = GatedScorer()
    let coordinator = ModelExecutionCoordinator(load: { _, _ in scorer })
    let demand = ModelExecutionCoordinator.ModelDemand.enabled(modelPath: "fake", vocabPath: "fake")
    let old = coordinator.bind()
    coordinator.setModelDemand(demand, binding: old)
    let firstReady = await eventually { coordinator.isReady(old) }
    check("coordinator loads the scorer", firstReady)
    guard firstReady else { return }
    var delivered: [String] = []
    func submit(_ key: String, binding: UUID) {
        coordinator.submit(binding: binding, texts: [key], assemble: { _ in [] }, deliver: { _ in delivered.append(key) })
    }
    submit("A", binding: old)
    let started = await eventually { scorer.calls == [["A"]] }
    check("coordinator A reaches the gate", started)
    guard started else { scorer.release.signal(); return }
    for i in 0..<1000 { submit("B-\(i)", binding: old) }
    submit("C", binding: old)
    scorer.release.signal()
    let receivedC = await eventually { delivered == ["C"] }
    check("submit-before-finish replaces pending and suppresses A", receivedC && scorer.calls == [["A"], ["C"]])
    let idle = await eventually { coordinator.workerIdle }
    submit("D", binding: old)
    let receivedD = await eventually { delivered == ["C", "D"] }
    check("submit-after-finish wakes an idle worker", idle && receivedD)
    let next = coordinator.bind()
    coordinator.unbind(old)
    coordinator.setModelDemand(demand, binding: next)
    let rebound = await eventually { coordinator.isReady(next) }
    submit("old", binding: old)
    submit("new", binding: next)
    let receivedNew = await eventually { delivered.last == "new" }
    check("old unbind and submission do not affect new binding",
          rebound && receivedNew && !scorer.calls.contains(["old"]) && scorer.maxActive == 1)
    coordinator.unbind(next)
}


@MainActor func sessionIsolationChecks(_ args: [String]) async {
    guard args.count > 2 else { return }
    let dict = MappedDictionary(path: args[1])!
    let lm = LanguageModel(path: args[2])!
    let scorer = GatedScorer()
    let coordinator = ModelExecutionCoordinator(load: { _, _ in scorer })
    let binding = coordinator.bind()
    coordinator.setModelDemand(.enabled(modelPath: "fake", vocabPath: "fake"), binding: binding)
    let ready = await eventually { coordinator.isReady(binding) }
    check("integration scorer ready", ready)
    guard ready else { return }

    let lexicon = PinyinLexicon(dictionary: dict, model: lm)
    let learner = PinyinLearner(data: PinyinUserData(), lexicon: lexicon)
    let field = FakeField()
    let session = KeyboardSession(lexicon: lexicon, learner: learner, english: nil, target: field, decodesInBackground: true)
    session.bindModel(coordinator, binding: binding)
    var deliveries = 0
    session.onChange = { deliveries += 1 }
    "simananzhui".forEach { session.type($0) }
    let aStarted = await eventually { scorer.activeCalls == 1 && scorer.calls.count == 1 }
    check("A entered and remains blocked", aStarted)
    guard aStarted else { scorer.release.signal(); coordinator.unbind(binding); return }
    print("isolation A blocked")
    let previous = deliveries
    session.type("a")
    session.type("n")
    print("isolation B/C typed")
    let cDelivered = await eventually { deliveries > previous && session.composing == "simananzhuian" }
    let compare = PinyinEngine(lexicon: PinyinLexicon(dictionary: dict, model: lm))
    compare.scorer = FixedScorer([])
    compare.mayScore = { false }
    check("C base delivered while A blocked", cDelivered && scorer.activeCalls == 1 &&
          session.candidates == compare.candidates("simananzhuian"))
    print("isolation C delivered; A active=\(scorer.activeCalls)")
    session.type("a")
    session.settle()
    let settled = session.candidates == compare.candidates("simananzhuiana")
    check("settle returns while A blocked", settled && scorer.activeCalls == 1)
    print("isolation settle returned; A active=\(scorer.activeCalls)")
    let snapshot = session.candidates
    let changes = deliveries
    scorer.release.signal()
    print("isolation released A")
    let aReturned = await eventually { scorer.activeCalls == 0 }
    check("late A cannot replace current candidates", aReturned && session.candidates == snapshot && deliveries == changes)

    session.type("n")
    let oldMarked = field.marked
    session.detach()
    session.settle()
    let detachedChanges = deliveries
    session.type("a")
    session.settle()
    check("detached Session cannot write target or render", field.marked == oldMarked && deliveries == detachedChanges)
    coordinator.unbind(binding)
}


@MainActor func candidateInteractionChecks(_ args: [String]) async {
    guard args.count > 2 else { return }
    let dict = MappedDictionary(path: args[1])!
    let lm = LanguageModel(path: args[2])!
    for interaction in ["press", "scroll", "grid", "stale press", "default base", "default AI"] {
        let scorer = GatedScorer(promoteLast: true)
        let coordinator = ModelExecutionCoordinator(load: { _, _ in scorer })
        let binding = coordinator.bind()
        coordinator.setModelDemand(.enabled(modelPath: "fake", vocabPath: "fake"), binding: binding)
        let ready = await eventually { coordinator.isReady(binding) }
        check("model ready for \(interaction)", ready)
        guard ready else { continue }
        let lexicon = PinyinLexicon(dictionary: dict, model: lm)
        let learner = PinyinLearner(data: PinyinUserData(), lexicon: lexicon)
        let field = FakeField()
        let session = KeyboardSession(lexicon: lexicon, learner: learner, english: nil, target: field, decodesInBackground: true)
        session.bindModel(coordinator, binding: binding)
        "simananzhui".forEach { session.type($0) }
        let started = await eventually { scorer.activeCalls == 1 }
        guard started, let first = session.candidates.first else {
            check("base available for \(interaction)", false)
            scorer.release.signal()
            coordinator.unbind(binding)
            continue
        }
        let base = session.candidates
        let scoringWinner = scorer.calls.first?.last
        check("fixture has different base and AI winners", scoringWinner != first.text)
        switch interaction {
        case "press":
            guard let pick = session.beginCandidateInteraction(at: 0) else {
                check("candidate identity captured", false)
                scorer.release.signal()
                continue
            }
            scorer.release.signal()
            let deferred = await eventually { session.hasDeferredRerank }
            check("press holds AI publication at the original candidate", deferred && session.candidates == base)
            session.tapCandidate(pick)
            let clock = learner.data.clock
            session.tapCandidate(pick)
            check("captured candidate and original learning commit once",
                  field.text == first.text && clock > 0 && learner.data.clock == clock)
        case "scroll", "grid":
            let scroll = interaction == "scroll" ? session.beginCandidateScroll() : nil
            if scroll == nil { session.toggleExpanded() }
            scorer.release.signal()
            let deferred = await eventually { session.hasDeferredRerank }
            check("\(interaction) freezes AI publication", deferred && session.candidates == base)
            if let scroll { session.endCandidateScroll(scroll) } else { session.toggleExpanded() }
            check("\(interaction) releases the current AI result", session.candidates.first?.text == scoringWinner)
        case "stale press":
            let pick = session.beginCandidateInteraction(at: 0)
            session.type("a")
            session.settle()
            if let pick { session.tapCandidate(pick) }
            check("new input rejects touched stale candidate without learning",
                  pick != nil && field.text.isEmpty && learner.data.clock == 0)
            scorer.release.signal()
        case "default base":
            session.space()
            check("default space commits base before A exits", field.text == first.text && scorer.activeCalls == 1)
            scorer.release.signal()
        default:
            scorer.release.signal()
            let applied = await eventually { session.candidates.first?.text == scoringWinner }
            session.space()
            check("default space commits applied AI winner", applied && field.text == scoringWinner)
        }
        session.detach()
        coordinator.unbind(binding)
    }
}


@MainActor func lateLoadChecks() async {
    let started = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let current = GatedScorer()
    current.release.signal()
    let coordinator = ModelExecutionCoordinator(load: { path, _ in
        if path == "obsolete" {
            started.signal()
            _ = release.wait(timeout: .now() + 5)
            return FixedScorer([-10000])
        }
        return current
    })
    let old = coordinator.bind()
    coordinator.setModelDemand(.enabled(modelPath: "obsolete", vocabPath: "fake"), binding: old)
    let loading = await eventually { started.wait(timeout: .now()) == .success }
    let next = coordinator.bind()
    coordinator.setModelDemand(.enabled(modelPath: "current", vocabPath: "fake"), binding: next)
    coordinator.setModelDemand(.disabled, binding: old)
    coordinator.unbind(old)
    release.signal()
    let ready = await eventually { coordinator.isReady(next) }
    var delivered = false
    coordinator.submit(binding: next, texts: ["new"], assemble: { scores in scores == [0] ? [] : nil }, deliver: { _ in delivered = true })
    let applied = await eventually { delivered }
    check("late load is retired and newest configuration serves pending work",
          loading && ready && applied && !coordinator.isReady(old) && current.calls == [["new"]])
    coordinator.unbind(next)
}

func waitForMailbox(_ coordinator: ModelExecutionCoordinator) -> Bool {
    let deadline = DispatchTime.now() + .seconds(3)
    while !coordinator.hasPendingDelivery && DispatchTime.now() < deadline {
        Thread.sleep(forTimeInterval: 0.001)
    }
    return coordinator.hasPendingDelivery
}

@MainActor func completedResultRevocationChecks(_ args: [String]) async {
    guard args.count > 2 else { return }
    let dict = MappedDictionary(path: args[1])!
    let lm = LanguageModel(path: args[2])!
    for action in ["input", "commit", "clear", "field reset", "fix", "layout", "disabled", "thermal", "replacement", "hidden"] {
        let scorer = GatedScorer(promoteLast: true)
        let coordinator = ModelExecutionCoordinator(load: { _, _ in scorer })
        let binding = coordinator.bind()
        coordinator.setModelDemand(.enabled(modelPath: "fake", vocabPath: "fake"), binding: binding)
        let ready = await eventually { coordinator.isReady(binding) }
        guard ready else { check("scorer ready for \(action)", false); continue }
        let lexicon = PinyinLexicon(dictionary: dict, model: lm)
        let field = FakeField()
        let session = KeyboardSession(lexicon: lexicon, learner: PinyinLearner(data: PinyinUserData(), lexicon: lexicon),
                                      english: nil, target: field, decodesInBackground: true)
        session.bindModel(coordinator, binding: binding)
        var renders = 0
        session.onChange = { renders += 1 }
        "simananzhui".forEach { session.type($0) }
        let entered = await eventually { scorer.activeCalls == 1 }
        scorer.release.signal()
        // Hold main synchronously until the worker has published its mailbox entry.
        let published = waitForMailbox(coordinator)
        switch action {
        case "input": session.type("a"); session.settle()
        case "commit": session.space()
        case "clear": session.discardComposition()
        case "field reset": session.fieldChanged()
        case "fix": session.tapFix()
        case "layout": session.nineKey = true
        case "disabled": coordinator.setModelDemand(.disabled, binding: binding); session.invalidateRerank()
        case "thermal": coordinator.setModelDemand(.paused, binding: binding); session.invalidateRerank()
        case "replacement": _ = coordinator.bind(); session.detach()
        default: session.detach(); coordinator.unbind(binding)
        }
        let snapshot = session.candidates
        let count = renders
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        check("\(action) revokes completed but not yet applied result",
              entered && published && !coordinator.hasPendingDelivery && session.candidates == snapshot && renders == count)
        session.detach()
        coordinator.unbind(binding)
    }
}

func rankNumericBoundaryChecks() {
    check("equal mixed scores, including signed zeros, preserve original order",
          PinyinEngine.orderHypotheses(costs: [3, 3, 6], lengths: [1, 1, 2], scores: [0, -0.0, 0]) == [0, 1, 2])
    check("finite component overflow rejects the entire rank result",
          PinyinEngine.orderHypotheses(costs: [-.greatestFiniteMagnitude, 0], lengths: [1, 1],
                                       scores: [.greatestFiniteMagnitude, 0]) == nil)
}

func candidateIdentityChecks() {
    let partial = PinyinEngine.Candidate(text: "行", consumed: 2, syllables: ["hang"], parts: nil, spelling: "hang", id: 7)
    let whole = PinyinEngine.Candidate(text: "行", consumed: 4, syllables: ["xing"], parts: nil, spelling: "xing", id: 7)
    check("same text does not hide different consumption or spelling",
          KeyboardSession.resolveCandidate(partial, at: 0, samePresentation: false, in: [whole, partial]) == partial)
    check("settle removing original candidate does not select same text",
          KeyboardSession.resolveCandidate(partial, at: 0, samePresentation: false, in: [whole]) == nil)
    check("duplicate values need their original presentation and slot",
          KeyboardSession.resolveCandidate(partial, at: 1, samePresentation: true, in: [partial, partial]) == partial &&
          KeyboardSession.resolveCandidate(partial, at: 1, samePresentation: false, in: [partial, partial]) == nil)
}


final class BaseDecodeGate: @unchecked Sendable {
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var first = true
    func wait() {
        lock.lock()
        let block = first
        first = false
        lock.unlock()
        if block {
            entered.signal()
            _ = release.wait(timeout: .now() + 10)
        }
    }
}

@MainActor func reattachChecks(_ args: [String]) async {
    guard args.count > 2 else { return }
    for finishBeforeAttach in [false, true] {
        for newInput in [false, true] {
            let dict = MappedDictionary(path: args[1])!
            let model = LanguageModel(path: args[2])!
            let lexicon = PinyinLexicon(dictionary: dict, model: model)
            let old = FakeField()
            let next = FakeField()
            let session = KeyboardSession(lexicon: lexicon, learner: PinyinLearner(data: PinyinUserData(), lexicon: lexicon),
                                          english: nil, target: old, decodesInBackground: true)
            let gate = BaseDecodeGate()
            session.beforeBaseDecode = { gate.wait() }
            var oldChanges = 0
            var newChanges = 0
            session.onChange = { oldChanges += 1 }
            "nihao".forEach { session.type($0) }
            let entered = await eventually { gate.entered.wait(timeout: .now()) == .success }
            session.detach()
            if finishBeforeAttach {
                gate.release.signal()
                // Wait for the actual basic queue without permitting detached target writes.
                session.settle()
                await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
            }
            let oldMarked = old.marked
            session.attach(target: next) { newChanges += 1 }
            if newInput { session.type("m") }
            if !finishBeforeAttach { gate.release.signal() }
            let delivered = await eventually { newChanges == 1 }
            let input = newInput ? "nihaom" : "nihao"
            let expected = PinyinEngine(lexicon: PinyinLexicon(dictionary: dict, model: model)).candidates(input)
            check("reattach before=\(finishBeforeAttach) input=\(newInput) restores current base once",
                  entered && delivered && session.composing == input && session.candidates == expected &&
                  oldChanges == 0 && old.marked == oldMarked && next.text.isEmpty)
            let count = newChanges
            session.attach(target: next) { newChanges += 1 }
            session.settle()
            check("valid resumed base does not recompute or learn", newChanges == count && session.learner.data.clock == 0)
            session.space()
            check("resumed selection commits once", next.text == expected.first?.text)
            session.type("n")
            session.settle()
            check("subsequent basic decode survives reattach", session.composing == "n" && !session.candidates.isEmpty)
        }
    }
}

@MainActor func learningTransferChecks(_ args: [String]) async {
    guard args.count > 2 else { return }
    let dict = MappedDictionary(path: args[1])!
    let model = LanguageModel(path: args[2])!
    let lexicon = PinyinLexicon(dictionary: dict, model: model)
    let learner = PinyinLearner(data: PinyinUserData(), lexicon: lexicon)
    let original = KeyboardSession(lexicon: lexicon, learner: learner, english: nil, target: FakeField())
    for _ in 0..<3 {
        learner.onPick("建设", ["jian", "she"], byHand: true)
        learner.onCompositionDone()
        learner.breakChain()
    }
    let snapshot = original.learningSnapshot()
    let queue = DispatchQueue(label: "checks.learning-save")
    let release = DispatchSemaphore(value: 0)
    let done = DispatchSemaphore(value: 0)
    let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
    queue.async { release.wait(); try! Data().write(to: file) }
    var current = snapshot
    for _ in 0..<3 {
        let nextLexicon = PinyinLexicon(dictionary: dict, model: model)
        let nextLearner = PinyinLearner(data: PinyinUserData.decode(current)!, lexicon: nextLexicon)
        let field = FakeField()
        let next = KeyboardSession(lexicon: nextLexicon, learner: nextLearner, english: nil, target: field)
        "js".forEach { next.type($0) }
        check("reload immediately inherits unsaved learning", next.candidates.first?.text == "建设")
        next.space()
        current = next.learningSnapshot()
        let bytes = current
        queue.async { try! bytes.write(to: file, options: .atomic) }
    }
    queue.async { done.signal() }
    release.signal()
    let finished = await eventually { done.wait(timeout: .now()) == .success }
    check("ordered delayed persistence ends with newest snapshot",
          finished && (try? Data(contentsOf: file)) == current)
}


func stage2MetricChecks() {
    let timings = RerankPerformance()
    check("empty timing series has no invented percentile", timings.summaries().isEmpty)
    for i in 1...1000 { timings.add(.baseQueue, milliseconds: Double(i)) }
    timings.add(.baseQueue, milliseconds: .nan)
    timings.record(.baseCompute, from: 10, to: 9)
    let series = timings.summaries()[.baseQueue]!
    check("timing capacity and nearest-rank percentiles", series.count == 1000 && series.retained == 256 &&
          series.p50 == 872 && series.p95 == 988 && series.p99 == 998 && series.maximum == 1000)
    check("invalid timings are excluded", timings.summaries()[.baseCompute] == nil)
    let start = RerankPerformance.now()
    for _ in 0..<10000 { timings.add(.baseCompute, milliseconds: 1) }
    let elapsed = Double(RerankPerformance.now() - start) / 1_000_000
    print("METRIC OVERHEAD 10000 appends ms=\(elapsed), latest256; sample rate=100%")
}

/// The first computation cooperates, but remains inside score until the test releases its gate.
final class CooperativeScorer: CancellableSentenceScorer, @unchecked Sendable {
    let began = DispatchSemaphore(value: 0)
    let sawCancellation = DispatchSemaphore(value: 0)
    let exit = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var calls = 0
    func score(_ texts: [String]) -> [Float]? { score(texts, isCancelled: { false }) }
    func score(_ texts: [String], isCancelled: () -> Bool) -> [Float]? {
        lock.lock()
        calls += 1
        let first = calls == 1
        lock.unlock()
        if first {
            began.signal()
            let deadline = DispatchTime.now() + .seconds(5)
            while !isCancelled(), DispatchTime.now() < deadline { Thread.sleep(forTimeInterval: 0.001) }
            sawCancellation.signal()
            _ = exit.wait(timeout: .now() + 5)
            return nil
        }
        return Array(repeating: 0, count: texts.count)
    }
}

@MainActor func cooperativeCoordinatorChecks(_ args: [String]) async {
    let scorer = CooperativeScorer()
    let owner = ModelExecutionCoordinator(load: { _, _ in scorer })
    let binding = owner.bind()
    owner.setModelDemand(.enabled(modelPath: "fake", vocabPath: "fake"), binding: binding)
    let ready = await eventually { owner.isReady(binding) }
    check("cooperative model ready", ready)
    guard ready, args.count > 2 else { return }
    let dictionary = MappedDictionary(path: args[1])!
    let lm = LanguageModel(path: args[2])!
    let lexicon = PinyinLexicon(dictionary: dictionary, model: lm)
    let field = FakeField()
    let session = KeyboardSession(lexicon: lexicon, learner: PinyinLearner(data: PinyinUserData(), lexicon: lexicon),
                                  english: nil, target: field, decodesInBackground: true)
    session.bindModel(owner, binding: binding)
    "simananzhui".forEach { session.type($0) }
    let began = await eventually { scorer.began.wait(timeout: .now()) == .success }
    session.type("a")
    session.type("n")
    var base = false
    session.onChange = { base = true }
    let delivered = await eventually { base }
    session.settle()
    let cancelled = await eventually { scorer.sawCancellation.wait(timeout: .now()) == .success }
    check("base and settle finish before cancelled scorer physically exits", began && delivered && cancelled &&
          owner.performance.counter(.runningCancelled) == 1 && owner.performance.summaries()[.cancellationReturn] == nil)
    var applied = false
    for _ in 0..<1000 {
        owner.submit(binding: binding, texts: ["C"], assemble: { _ in [] }, deliver: { _ in applied = true })
    }
    scorer.exit.signal()
    let got = await eventually { applied && owner.workerIdle }
    let stats = owner.performance.summaries()
    check("cancelled A exits and latest C completes on same owner", got &&
          stats[.cancellationReturn]?.count == 1 && stats[.inference]?.count == 2 &&
          owner.performance.counter(.pendingReplaced) == 999 && owner.performance.counter(.completedInference) == 1)
    print("COOPERATIVE METRICS\n" + owner.performance.report())
    session.detach()
    owner.unbind(binding)
}


/// Forces cancellation immediately after a safe-boundary query has selected "continue".
/// The following whole layer/slice must return before cancellation can be observed.
final class RealModelCancellationRun: @unchecked Sendable {
    let model: CharModel
    let atBoundary = DispatchSemaphore(value: 0)
    let resume = DispatchSemaphore(value: 0)
    let completed = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var requested: UInt64?
    private var outcome: [Float]?
    private var returned: UInt64 = 0

    init(_ model: CharModel) { self.model = model }

    func start(at target: CharModel.Checkpoint, texts: [String]) {
        DispatchQueue(label: "checks.real-model").async { [self] in
            var point = CharModel.Checkpoint.entry
            var blocked = false
            model.onCheckpoint = { point = $0 }
            let scores = model.score(texts, isCancelled: {
                if point == target && !blocked {
                    blocked = true
                    self.atBoundary.signal()
                    _ = self.resume.wait(timeout: .now() + 5)
                    return false
                }
                self.lock.lock()
                defer { self.lock.unlock() }
                return self.requested != nil
            })
            model.onCheckpoint = nil
            lock.lock()
            outcome = scores
            returned = RerankPerformance.now()
            lock.unlock()
            completed.signal()
        }
    }

    func cancelAndResume() {
        lock.lock()
        requested = RerankPerformance.now()
        lock.unlock()
        resume.signal()
    }

    var result: (Bool, Double) {
        lock.lock()
        defer { lock.unlock() }
        return (outcome == nil && returned >= (requested ?? UInt64.max),
                Double(returned - (requested ?? returned)) / 1_000_000)
    }
}

func realCancellationChecks() {
    guard let baselinePath = ProcessInfo.processInfo.environment["ZN_STAGE2_MODEL_BASELINE"] else {
        print("real model comparison skipped: set ZN_STAGE2_MODEL_BASELINE")
        return
    }
    let path = "Sources/PinyinCore/Resources/"
    let model = CharModel(path: path + "charlm.bin", vocabPath: path + "charlm_vocab.txt")!
    let batches = [["你好"], ["我跟你一块吃饭", "我跟你一起吃饭"],
                   Array(repeating: String(repeating: "这是一段用于测试模型的长句", count: 6), count: 8)]
    let expected = try! JSONDecoder().decode([[UInt32]].self, from: Data(contentsOf: URL(fileURLWithPath: baselinePath)))
    var actual: [[UInt32]] = []
    for batch in batches { for _ in 0..<3 { actual.append(model.score(batch)!.map { $0.bitPattern }) } }
    check("real model normal scores bit-identical to Stage 1", actual == expected)
    let batch = batches[1]
    let gold = model.score(batch)!.map { $0.bitPattern }
    let points: [CharModel.Checkpoint] = [.entry, .encoded, .embedded, .layer(0), .layer(3), .layer(5),
                                         .operation(layer: 2, stage: 0), .operation(layer: 3, stage: 3),
                                         .projection(0), .projection(1024), .finished]
    for point in points {
        for _ in 0..<2 {
            var cancel = false
            var reached = false
            var requested: UInt64 = 0
            model.onCheckpoint = { current in
                if current == point { reached = true; requested = RerankPerformance.now(); cancel = true }
            }
            let outcome = model.score(batch, isCancelled: { cancel })
            let returned = RerankPerformance.now()
            check("real cancellation at \(point) yields no partial score", reached && outcome == nil)
            print("REAL CANCEL \(point) request-to-return-ms=\(Double(returned - requested) / 1_000_000)")
            model.onCheckpoint = nil
            check("scratch safely reused after \(point)", model.score(batch)!.map { $0.bitPattern } == gold)
        }
    }
    let cancellationTimings = RerankPerformance()
    for target: CharModel.Checkpoint in [.layer(0), .layer(3), .layer(5), .projection(0), .projection(1024)] {
        let run = RealModelCancellationRun(model)
        run.start(at: target, texts: batches[2])
        let began = run.atBoundary.wait(timeout: .now() + 5) == .success
        run.cancelAndResume()
        let finished = run.completed.wait(timeout: .now() + 5) == .success
        let result = run.result
        check("real cross-thread cancellation finishes safe interval after \(target)", began && finished && result.0)
        cancellationTimings.add(.cancellationReturn, milliseconds: result.1)
        print("REAL ACTIVE CANCEL \(target) ms=\(result.1)")
        check("real model reusable after active cancellation", model.score(batch)!.map { $0.bitPattern } == gold)
    }
    print("REAL ACTIVE CANCEL bounded samples\n" + cancellationTimings.report())
    let observations = RerankPerformance()
    var previous: UInt64?
    model.onCheckpoint = { _ in
        let now = RerankPerformance.now()
        if let previous { observations.record(.inference, from: previous, to: now) }
        previous = now
    }
    _ = model.score(batches[2], isCancelled: { false })
    model.onCheckpoint = nil
    print("REAL MODEL safe-boundary intervals, long batch8\n" + observations.report())
}


@MainActor func stage2RuntimeSamples(_ args: [String]) async {
    guard ProcessInfo.processInfo.environment["ZN_STAGE2_RUNTIME_SAMPLES"] == "1" else { return }
    let resources = "Sources/PinyinCore/Resources/"
    let owner = ModelExecutionCoordinator()
    let binding = owner.bind()
    owner.setModelDemand(.enabled(modelPath: resources + "charlm.bin", vocabPath: resources + "charlm_vocab.txt"), binding: binding)
    let ready = await eventually { owner.isReady(binding) }
    check("runtime sample real model ready", ready)
    guard ready else { return }
    let lexicon = PinyinLexicon(dictionary: MappedDictionary(path: args[1])!, model: LanguageModel(path: args[2])!)
    let field = FakeField()
    let session = KeyboardSession(lexicon: lexicon, learner: PinyinLearner(data: PinyinUserData(), lexicon: lexicon),
                                  english: nil, target: field, decodesInBackground: true)
    session.bindModel(owner, binding: binding)
    var deliveries = 0
    session.onChange = { deliveries += 1 }
    for slow in [false, true] {
        for _ in 0..<3 {
            for letter in "simananzhui" {
                let previous = deliveries
                session.type(letter)
                if slow {
                    _ = await eventually { deliveries > previous }
                    try? await Task.sleep(nanoseconds: 120_000_000)
                }
            }
            let end = deliveries
            _ = await eventually { deliveries > end || !session.candidates.isEmpty }
            session.settle()
            session.discardComposition()
        }
    }
    let base = session.performance
    let ai = owner.performance
    let report = await Task.detached { base.report() + "\nAI\n" + ai.report() }.value
    print("RUNTIME MAC samples; fast/slow=3 repetitions each; slow interval120ms\n" + report)
    session.detach()
    owner.unbind(binding)
}


@MainActor func finalBaseMetricChecks(_ args: [String]) async {
    guard args.count > 2 else { return }
    func make(_ background: Bool) -> (KeyboardSession, FakeField) {
        let dictionary = MappedDictionary(path: args[1])!
        let lexicon = PinyinLexicon(dictionary: dictionary, model: LanguageModel(path: args[2])!)
        let field = FakeField()
        return (KeyboardSession(lexicon: lexicon, learner: PinyinLearner(data: PinyinUserData(), lexicon: lexicon),
                                english: nil, target: field, decodesInBackground: background), field)
    }
    let (session, field) = make(true)
    let gate = BaseDecodeGate()
    session.beforeBaseDecode = { gate.wait() }
    session.type("n")
    let began = await eventually { gate.entered.wait(timeout: .now()) == .success }
    session.type("i")
    gate.release.signal()
    session.settle()
    let samples = session.performance.summaries()
    check("settle readiness is separate from presentation and queue computation",
          began && samples[.settleWait]?.count == 1 && samples[.settleCompute]?.count == 1 &&
          samples[.inputToSettledCandidates]?.count == 1 && samples[.baseApply] == nil &&
          samples[.inputToBaseApplication] == nil && samples[.baseDelivery] == nil)
    let count = samples[.inputToSettledCandidates]?.count
    session.settle()
    await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
    check("late finished and repeated settle cannot double-count a consumed job",
          session.performance.summaries()[.inputToSettledCandidates]?.count == count &&
          session.performance.summaries()[.baseDelivery] == nil)
    session.space()
    check("synchronous settle still commits its valid candidates", field.text == "你")
    let (synchronous, retainedTarget) = make(false)
    synchronous.onChange = {}
    synchronous.type("n")
    let syncSamples = synchronous.performance.summaries()
    check("foreground base computation and actual presentation request are measured",
          syncSamples[.synchronousBaseCompute]?.count == 1 && syncSamples[.baseApply]?.count == 1 &&
          syncSamples[.inputToBaseApplication]?.count == 1 && syncSamples[.baseDelivery] == nil)
    withExtendedLifetime(retainedTarget) {}
    let (asynchronous, retainedAsyncTarget) = make(true)
    var applied = false
    asynchronous.onChange = { applied = true }
    asynchronous.type("n")
    let received = await eventually { applied }
    let asyncSamples = asynchronous.performance.summaries()
    check("normal asynchronous application measures delivery and presentation once",
          received && asyncSamples[.baseDelivery]?.count == 1 && asyncSamples[.baseApply]?.count == 1)
    asynchronous.settle()
    check("settle after published result adds no presentation sample",
          asynchronous.performance.summaries()[.baseApply]?.count == 1)
    withExtendedLifetime(retainedAsyncTarget) {}
    let (resumed, resumedTarget) = make(true)
    let resumeGate = BaseDecodeGate()
    resumed.beforeBaseDecode = { resumeGate.wait() }
    resumed.type("n")
    let oldStarted = await eventually { resumeGate.entered.wait(timeout: .now()) == .success }
    resumed.detach()
    var resumedApplication = false
    resumed.attach(target: resumedTarget) { resumedApplication = true }
    resumeGate.release.signal()
    let restored = await eventually { resumedApplication }
    let restoredSamples = resumed.performance.summaries()
    check("recovery records only the new lifecycle presentation",
          oldStarted && restored && restoredSamples[.baseCompute]?.count == 2 &&
          restoredSamples[.baseDelivery]?.count == 1 && restoredSamples[.baseApply]?.count == 1 &&
          restoredSamples[.inputToBaseApplication] == nil && restoredSamples[.recoveryToBaseApplication]?.count == 1)

}

@MainActor func finalAIMetricChecks() async {
    let scorer = CooperativeScorer()
    let owner = ModelExecutionCoordinator(load: { _, _ in scorer })
    let binding = owner.bind()
    owner.setModelDemand(.enabled(modelPath: "fake", vocabPath: "fake"), binding: binding)
    guard await eventually({ owner.isReady(binding) }) else { check("counter scorer ready", false); return }
    var applied = false
    func submit(_ text: String) {
        owner.submit(binding: binding, texts: [text], assemble: { _ in [] }, deliver: { _ in applied = true })
    }
    submit("A")
    let started = await eventually { scorer.began.wait(timeout: .now()) == .success }
    submit("B")
    submit("C")
    owner.invalidate(binding)
    let cancelled = await eventually { scorer.sawCancellation.wait(timeout: .now()) == .success }
    check("pending replacement and direct revocation have separate exact counters",
          started && cancelled && owner.performance.counter(.pendingReplaced) == 1 &&
          owner.performance.counter(.pendingRevoked) == 1 && owner.performance.counter(.runningCancelled) == 1)
    scorer.exit.signal()
    _ = await eventually { owner.workerIdle }
    let cancelledStats = owner.performance.summaries()
    check("early cancellation retains total duration and separate cancelled duration",
          cancelledStats[.inference]?.count == 1 && cancelledStats[.cancelledInference]?.count == 1 &&
          cancelledStats[.cancellationReturn]?.count == 1 && cancelledStats[.completeInference] == nil &&
          owner.performance.counter(.completedInference) == 0 && owner.performance.counter(.staleDiscarded) == 0)
    submit("D")
    let published = waitForMailbox(owner)
    owner.invalidate(binding)
    let completed = owner.performance.summaries()
    check("withdrawn complete delivery remains complete and is not an in-flight cancellation",
          published && !applied && owner.performance.counter(.completedInference) == 1 &&
          owner.performance.counter(.runningCancelled) == 1 && owner.performance.counter(.staleDiscarded) == 1 &&
          completed[.completeInference]?.count == 1 && completed[.cancelledInference]?.count == 1 &&
          completed[.cancellationReturn]?.count == 1)
    for key: RerankPerformance.Metric in [.inference, .completeInference, .cancelledInference, .cancellationReturn] {
        let summary = completed[key]!
        check("separate inference series \(key) has valid sample counts and percentiles",
              summary.retained == summary.count && summary.p50 != nil && summary.p95 != nil &&
              summary.p99 == summary.maximum)
    }
    owner.unbind(binding)

    let report = await Task.detached { owner.performance.report() }.value
    check("diagnostic report exposes window and each counter without request text",
          report.contains("window=") && report.contains("pendingRevoked=1") &&
          report.contains("completeInference") && report.contains("cancelledInference") &&
          !report.contains("modelPath") && !report.contains("fake"))
    let newWindow = RerankPerformance()
    check("fresh diagnostic collector isolates a new window",
          newWindow.summaries().isEmpty && newWindow.counter(.runningCancelled) == 0)
}

let arguments = CommandLine.arguments
shiftStateChecks()
touchLearningChecks()
await aiChecks()
learningChecks(arguments)
sessionChecks(arguments)
fuzzyChecks(arguments)
candidateGoldens(arguments)
rankNumericBoundaryChecks()
candidateIdentityChecks()
await coordinatorChecks()
await sessionIsolationChecks(arguments)
await candidateInteractionChecks(arguments)
await lateLoadChecks()
await completedResultRevocationChecks(arguments)
await reattachChecks(arguments)
await learningTransferChecks(arguments)
stage2MetricChecks()
await cooperativeCoordinatorChecks(arguments)
realCancellationChecks()
await stage2RuntimeSamples(arguments)
await finalBaseMetricChecks(arguments)
await finalAIMetricChecks()
print(failures == 0 ? "all passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)

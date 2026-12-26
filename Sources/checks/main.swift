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
    var styled: [String] = []
    for style in TranslateStyle.allCases {
        StubProtocol.replies = [(200, reply("Hola."))]
        _ = try? await client.translate("你好", to: TranslateLanguage.all[3], style: style, with: provider)
        styled.append(((StubProtocol.bodies.last?["messages"] as? [[String: Any]])?.first?["content"] as? String) ?? "")
    }
    check("the automatic style leaves the prompt alone", styled[0] == translated)
    check("each other style adds its own instruction", Set(styled).count == TranslateStyle.allCases.count &&
        styled.dropFirst().allSatisfy { $0.hasPrefix(translated) && $0.contains("Style chosen by the user") })
    StubProtocol.replies = [(200, reply("那批货明天能发吗？"))]
    let polished = try? await client.polish("那个货明天能发吗", with: provider)
    let polishing = ((StubProtocol.bodies.last?["messages"] as? [[String: Any]])?.first?["content"] as? String) ?? ""
    check("polishing returns the text", polished == "那批货明天能发吗？", polished as Any)
    check("polishing never translates", polishing.contains("rewrite assistant") && polishing.contains("Never translate") &&
        !polishing.contains("Translation is enabled"))
    StubProtocol.replies = [(200, reply("Hi"))]
    _ = try? await client.read("你好吗", in: TranslateLanguage.all[1], with: provider)
    let read = ((StubProtocol.bodies.last?["messages"] as? [[String: Any]])?.first?["content"] as? String) ?? ""
    check("Chinese reads as English", read.contains("English"), read.prefix(80))
    check("others are left to their own thinking", StubProtocol.bodies.last?["reasoning_effort"] == nil)
    StubProtocol.replies = [(200, reply("Hi"))]
    _ = try? await client.check("x", with: AIProvider(baseURL: "https://api.example.com", model: "gemini-helium", apiKey: "k"))
    check("Helium thinks as little as it can", StubProtocol.bodies.last?["reasoning_effort"] as? String == "minimal")
    check("Google's models", AIProviderKind.gemini.models == ["gemini-3.5-flash-lite", "gemini-helium"] &&
        AIProviderKind.gemini.models.first == AIProviderKind.gemini.defaultModel)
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

func pastedKeyChecks() {
    // Made up, and put together here so that no scanner takes them for real keys.
    let deepSeek = "sk-" + String(repeating: "0123456789abcdef", count: 2)
    let google = "AIza" + "Sy0123456789_abcdefghijklmnopqrstu"
    for (name, text, expected) in [
        ("a plain key", deepSeek, PastedKey.key(deepSeek)),
        ("space and hidden characters around it", " \u{200B}\(deepSeek)\n", .key(deepSeek)),
        ("a label before it", "API Key：\(google)", .key(google)),
        ("quotes around it", "\"\(deepSeek)\"", .key(deepSeek)),
        ("Google's newer form", "AQ.Ab0123456789-_abcdefghij", .key("AQ.Ab0123456789-_abcdefghij")),
        ("the shortened form on the page", "sk-01234***********cdef", .incomplete),
        ("dots in the middle", "AIza...rstu", .incomplete),
        ("only its start", "sk-0123", .incomplete),
        ("a chat message", "Are you free this weekend?", .notAKey),
        ("a link", "https://platform.deepseek.com/api_keys", .notAKey),
        ("nothing", "", .notAKey),
        ("a word that only ends like one", "task-0123456789abcdef01", .notAKey),
    ] {
        let got = PastedKey(text)
        check("pasted key: \(name)", got == expected, got)
    }
    check("whose key", PastedKey.provider(of: deepSeek) == .deepSeek && PastedKey.provider(of: google) == .gemini)
    let region = AIError.http(400, "{\"message\":\"User location is not supported for the API use.\",\"status\":\"FAILED_PRECONDITION\"}")
    let problems: [(AIError, AIProblem)] = [
        (region, .region), (.http(401, ""), .key), (.http(400, "Please pass a valid API key"), .key),
        (.http(402, ""), .credit), (.offline, .network), (.timedOut, .network), (.http(503, ""), .other), (.http(400, "model"), .other),
    ]
    for (error, problem) in problems { check("problem \(problem)", AIProblem(error) == problem, error) }
    check("worth another try", [.offline, .timedOut, .http(429, ""), .http(503, "")].allSatisfy { AIClient.isWorthRetrying($0 as AIError) } &&
        [region, .http(401, ""), .http(402, ""), .tooLong, .refused, .notConfigured].allSatisfy { !AIClient.isWorthRetrying($0 as AIError) })
    check("429 names the free quota", AIClient.message(for: AIError.http(429, ""), chinese: true).contains("免费额度"))
    check("402 names the balance", AIClient.message(for: AIError.http(402, ""), chinese: true).contains("余额"))
    check("the region is named", AIClient.message(for: region, chinese: true).contains("地区"))
}

/// Everyday words come up for their initials, without pushing out common or trade words.
func everydayWordChecks(_ args: [String]) {
    guard args.count > 2, let dict = MappedDictionary(path: args[1]), let model = LanguageModel(path: args[2]) else { return }
    let engine = PinyinEngine(lexicon: PinyinLexicon(dictionary: dict, model: model, fuzzy: .standard))
    func missing(_ wanted: [(String, String)], within count: Int) -> [String] {
        wanted.filter { input, text in !engine.candidates(input).prefix(count).contains { $0.text == text } }.map { "\($0.0) \($0.1)" }
    }
    let everyday = [("dc", "打车"), ("sj", "睡觉"), ("xb", "下班"), ("cf", "吃饭"), ("wa", "晚安"), ("dwm", "点外卖"), ("slm", "睡了吗")]
    check("everyday words are in the first five for their initials", missing(everyday, within: 5).isEmpty, missing(everyday, within: 5))
    let others = [("sj", "时间"), ("sj", "手机"), ("gj", "国家"), ("dd", "订单"), ("fh", "发货"), ("kh", "客户"), ("cp", "产品"), ("bj", "报价")]
    check("common and trade words stay in the first five", missing(others, within: 5).isEmpty, missing(others, within: 5))
    let spelled = [("luosifen", "螺蛳粉"), ("yanjuji", "盐焗鸡"), ("suanrong", "蒜蓉"), ("maoxuewang", "毛血旺"), ("ganchaoniuhe", "干炒牛河"), ("natie", "拿铁"), ("duanshipin", "短视频"), ("moyu", "摸鱼"), ("fangjia", "放假"), ("wa", "哇"), ("he", "和")]
    let dish = missing([("yanju", "盐焗")], within: 5)
    check("盐焗 is in the first five", dish.isEmpty, engine.candidates("yanju").prefix(6).map(\.text))
    check("whole pinyin gives the word first", missing(spelled, within: 1).isEmpty, missing(spelled, within: 1))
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
    let cacheCounts = lexicon.cacheCounts
    check("lexicon read-only cache counts track fit and exact lookups",
          cacheCounts.fit > 0 && cacheCounts.exact > 0,
          "fit=\(cacheCounts.fit) exact=\(cacheCounts.exact) nineKey=\(cacheCounts.nineKey)")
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
    func pickText(_ text: String) { commitText(text) }
    func deleteBackward() { if !text.isEmpty { text.removeLast() } }
}

/// A field that settles unmarked text only at the end of the turn, as iOS does: marking again
/// before that replaces the word, and inserted text lands in front of it.
final class LateField: MarkableField, TextTarget {
    var text = ""
    var marked = ""
    private var unmarking = false
    private var work: [() -> Void] = []
    lazy var writer = MarkedTextWriter(field: self) { [weak self] in self?.work.append($0) }

    func markInField(_ text: String) { marked = text; unmarking = false }
    func unmarkField() { unmarking = true }
    func insertInField(_ text: String) { self.text += text }

    var textBeforeCaret: String? { text }
    func setMarkedText(_ text: String) { writer.compose(text) }
    func commitText(_ text: String) { writer.commit(text) }
    func pickText(_ text: String) { writer.pick(text) }
    func deleteBackward() { writer.settle(); endTurn(); if !text.isEmpty { text.removeLast() } }

    func endTurn() {
        let due = work
        work = []
        due.forEach { $0() }
        if unmarking {
            text += marked
            marked = ""
            unmarking = false
        }
    }
}

func markedTextChecks(_ args: [String]) {
    guard args.count > 2, let dict = MappedDictionary(path: args[1]), let model = LanguageModel(path: args[2]) else { return }
    let lexicon = PinyinLexicon(dictionary: dict, model: model)
    func start(_ letters: String) -> (LateField, KeyboardSession) {
        let field = LateField()
        let session = KeyboardSession(lexicon: lexicon, learner: PinyinLearner(data: PinyinUserData(), lexicon: lexicon), english: nil, target: field)
        letters.forEach { session.type($0); field.endTurn() }
        return (field, session)
    }
    func pick(_ word: String, _ field: LateField, _ session: KeyboardSession) {
        guard let index = session.items.firstIndex(of: word) else { return check("\(word) is offered", false, session.items.prefix(8)) }
        session.tapItem(index)
        field.endTurn()
    }
    var (field, session) = start("yanju")
    pick("盐", field, session)
    check("a word picked for the first letters stays in front of the rest", field.text + field.marked == "盐ju", field.text + "|" + field.marked)
    pick("局", field, session)
    check("both picks end up in the field, once", field.text == "盐局" && field.marked.isEmpty, field.text + "|" + field.marked)

    (field, session) = start("yanjuji")
    pick("盐", field, session); pick("局", field, session); pick("鸡", field, session)
    check("three picks in a row all stay", field.text == "盐局鸡" && field.marked.isEmpty, field.text + "|" + field.marked)

    (field, session) = start("yanju")
    pick("盐", field, session)
    for _ in 0..<2 { session.backspace(); field.endTurn() }
    check("deleting the rest keeps the picked word", field.text == "盐" && field.marked.isEmpty && !session.isComposing, field.text + "|" + field.marked)
    session.backspace(); field.endTurn()
    check("the next delete takes the word", field.text.isEmpty, field.text)

    (field, session) = start("yanju")
    pick("盐", field, session)
    session.type("？"); field.endTurn()
    check("a mark goes after both words", field.text.hasPrefix("盐") && field.text.count == 3 && field.text.hasSuffix("？") && field.marked.isEmpty, field.text)

    (field, session) = start("yanju")
    pick("盐", field, session)
    session.discardComposition(); field.endTurn()
    check("重输 clears the letters, not the picked word", field.text == "盐" && field.marked.isEmpty && !session.isComposing, field.text + "|" + field.marked)

    // The 9-key keyboard shows the rest a few turns after the pick.
    field = LateField()
    field.writer.compose("yan ju"); field.endTurn()
    field.writer.pick("盐"); field.endTurn(); field.endTurn()
    field.writer.compose("ju"); field.endTurn()
    check("the picked word waits for letters shown later", field.text + field.marked == "盐ju", field.text + "|" + field.marked)
    field.writer.commit("焗"); field.endTurn()
    check("and goes in with the last one", field.text == "盐焗" && field.marked.isEmpty, field.text + "|" + field.marked)

    (field, session) = start("ni")
    session.type("？"); field.endTurn()
    check("a mark goes after the word, not before it", field.text == "你？" && field.marked.isEmpty, field.text)

    (field, session) = start("yanju")
    pick("盐", field, session)
    field.writer.leave(); field.endTurn()
    check("leaving the field keeps the picked word", field.text == "盐" && field.marked.isEmpty, field.text + "|" + field.marked)

    (field, session) = start("yanju")
    pick("盐", field, session)
    field.writer.fieldChanged(isEmpty: false)
    field.marked = ""
    field.writer.fieldChanged(isEmpty: true)
    session.type("n"); field.endTurn()
    check("a word sent with the field does not come back", field.marked == "jun", field.marked)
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
    fullKeyFuzzyTruncationChecks(dict: dict, model: model)
}

/// Runtime evidence for whether one-syllable full-key fuzzy hits are generated before the
/// production per-syllable candidate limit, and whether they survive candidate assembly.
func fullKeyFuzzyTruncationChecks(dict: MappedDictionary, model: LanguageModel) {
    let cases: [(FuzzyRules, String, String, String, String)] = [
        (.zZh, "zi", "只", "zhi", "z/zh forward"), (.zZh, "zhi", "子", "zi", "z/zh reverse"),
        (.cCh, "ci", "吃", "chi", "c/ch forward"), (.cCh, "chi", "此", "ci", "c/ch reverse"),
        (.sSh, "si", "是", "shi", "s/sh forward"), (.sSh, "shi", "死", "si", "s/sh reverse"),
        (.nL, "nan", "蓝", "lan", "n/l forward"), (.nL, "lan", "难", "nan", "n/l reverse"),
        (.anAng, "fan", "放", "fang", "an/ang forward"), (.anAng, "fang", "翻", "fan", "an/ang reverse"),
        (.enEng, "chen", "成", "cheng", "en/eng forward"), (.enEng, "cheng", "沉", "chen", "en/eng reverse"),
        (.inIng, "yin", "应", "ying", "in/ing forward"), (.inIng, "ying", "因", "yin", "in/ing reverse"),
    ]
    func matchSignature(_ matches: [Match]) -> String {
        matches.map {
            "\($0.word.text)|\($0.word.syllables.joined(separator: ","))|\($0.word.id)|\($0.word.trade)|\($0.score.bitPattern)|\($0.learned.bitPattern)|\($0.uses)"
        }.joined(separator: "\n")
    }
    func fuzzyCount(_ match: Match, input: String, lexicon: PinyinLexicon) -> Int {
        guard let reading = match.word.syllables.first else { return 0 }
        let whole = lexicon.rawSyllables.contains(input)
        let typed = whole ? reading == input : reading.hasPrefix(input)
        return typed ? 0 : 1
    }
    for (rule, input, target, rawReading, label) in cases {
        let strictLexicon = PinyinLexicon(dictionary: dict, model: model, fuzzy: [])
        let fuzzyLexicon = PinyinLexicon(dictionary: dict, model: model, fuzzy: rule)
        let strictHits = strictLexicon.matches([LexiconPiece(input, isPrefix: true)], limit: 4096)
        let wideHits = fuzzyLexicon.matches([LexiconPiece(input, isPrefix: true)], limit: 4096)
        let strictRank = strictHits.firstIndex { $0.word.text == target && $0.word.syllables == [rawReading] }.map { $0 + 1 }
        let strictOtherReadings = strictHits.filter { $0.word.text == target }.map { $0.word.syllables.joined(separator: ",") }
        let wideRank = wideHits.firstIndex { $0.word.text == target && $0.word.syllables == [rawReading] }.map { $0 + 1 }
        let exactHitCount = wideHits.filter { $0.word.syllables == [input] }.count
        let fuzzyHitCount = wideHits.count - exactHitCount
        let fuzzyOnlyRank = wideHits.filter { $0.word.syllables != [input] }
            .firstIndex { $0.word.text == target && $0.word.syllables == [rawReading] }.map { $0 + 1 }
        let strictOutput = PinyinEngine(lexicon: strictLexicon).candidates(input)
        let strictOutputRank = strictOutput.firstIndex { $0.text == target && $0.syllables == [rawReading] }.map { $0 + 1 }
        let output = PinyinEngine(lexicon: fuzzyLexicon).candidates(input)
        let outputRank = output.firstIndex { $0.text == target && $0.syllables == [rawReading] }.map { $0 + 1 }
        let decoded = SentenceDecoder(lexicon: fuzzyLexicon).decode(input, before: nil, limit: 8)
        let decoderRank = decoded.firstIndex { $0.text == target && $0.parts.flatMap(\.syllables) == [rawReading] }.map { $0 + 1 }
        let path = wideRank.map { $0 > 40 && outputRank == nil ? "truncated-after-wide-match" : "present-or-other-filter" }
            ?? "not-generated-by-lexicon-match"
        print("FUZZY-FULL-KEY \(label) input=\(input) target=\(target) expectedReading=\(rawReading) strictExpectedRank=\(strictRank.map(String.init) ?? "missing") strictOutputRank=\(strictOutputRank.map(String.init) ?? "missing") strictOtherReadings=\(strictOtherReadings) wideRank=\(wideRank.map(String.init) ?? "missing") fuzzyOnlyRank=\(fuzzyOnlyRank.map(String.init) ?? "missing") exactHits=\(exactHitCount) fuzzyHits=\(fuzzyHitCount) fullMatchCount=\(wideHits.count) engineRank=\(outputRank.map(String.init) ?? "missing") decoderRank=\(decoderRank.map(String.init) ?? "missing") path=\(path)")
        check("full-key fuzzy target generated for \(label)", wideRank != nil,
              wideHits.filter { $0.word.text == target }.map { ($0.word.syllables, $0.score, $0.learned, $0.uses) })

        let limits = [0, 1, 2, 6, 8, 16, 20, 30, 40]
        var reservationMatches = true
        var ruleOffMatches = true
        for limit in limits {
            var expected = Array(wideHits.prefix(limit))
            if limit > 1, wideHits.count > limit,
               let last = expected.last, fuzzyCount(last, input: input, lexicon: fuzzyLexicon) == 0,
               expected.filter({ fuzzyCount($0, input: input, lexicon: fuzzyLexicon) == 0 }).count > 1,
               let overflowFuzzy = wideHits.dropFirst(limit).first(where: { fuzzyCount($0, input: input, lexicon: fuzzyLexicon) > 0 }) {
                expected.removeLast()
                expected.append(overflowFuzzy)
            }
            let limited = fuzzyLexicon.matches([LexiconPiece(input, isPrefix: true)], limit: limit)
            reservationMatches = reservationMatches && limited.count <= limit &&
                matchSignature(limited) == matchSignature(expected)

            let strictWide = strictLexicon.matches([LexiconPiece(input, isPrefix: true)], limit: 4096)
            let strictLimited = strictLexicon.matches([LexiconPiece(input, isPrefix: true)], limit: limit)
            ruleOffMatches = ruleOffMatches && strictLimited.count <= limit &&
                matchSignature(strictLimited) == matchSignature(Array(strictWide.prefix(limit)))
        }
        check("fuzzy reservation preserves order and metadata at limits 0/1/2/6/8/16/20/30/40 \(label)", reservationMatches)
        check("rule-off path remains exact prefix at limits 0/1/2/6/8/16/20/30/40 \(label)", ruleOffMatches)
    }

    let shiLexicon = PinyinLexicon(dictionary: dict, model: model, fuzzy: .sSh)
    let shiWide = shiLexicon.matches([LexiconPiece("shi", isPrefix: true)], limit: 4096)
    let shiFinal = PinyinEngine(lexicon: shiLexicon).candidates("shi")
    let death = shiFinal.first { $0.text == "死" }
    let deathMatch = shiLexicon.matches([LexiconPiece("shi", isPrefix: true)], limit: 40)
        .first { $0.word.text == "死" && $0.word.syllables == ["si"] }
    check("reserved shi candidate reaches final engine list with original metadata",
          shiWide.firstIndex { $0.word.text == "死" && $0.word.syllables == ["si"] } == 46 &&
          deathMatch?.word.syllables == ["si"] && death != nil && death?.syllables == ["si"] &&
          death?.consumed == 3 && death?.id == deathMatch?.word.id && death?.parts == nil && death?.spelling == nil)
    check("reserved result keeps limit and the top exact relative order",
          shiLexicon.matches([LexiconPiece("shi", isPrefix: true)], limit: 40).count == 40 &&
          matchSignature(Array(shiWide.prefix(39))) == matchSignature(
            shiLexicon.matches([LexiconPiece("shi", isPrefix: true)], limit: 40).filter {
                fuzzyCount($0, input: "shi", lexicon: shiLexicon) == 0
            }))

    let learnedShiLexicon = PinyinLexicon(dictionary: dict, model: model, fuzzy: .sSh)
    learnedShiLexicon.learn("死", ["si"], uses: 9)
    let learnedWide = learnedShiLexicon.matches([LexiconPiece("shi", isPrefix: true)], limit: 4096)
    let learnedLimited = learnedShiLexicon.matches([LexiconPiece("shi", isPrefix: true)], limit: 40)
    let learnedDeath = learnedLimited.first { $0.word.text == "死" && $0.word.syllables == ["si"] }
    let learnedDeathWide = learnedWide.first { $0.word.text == "死" && $0.word.syllables == ["si"] }
    check("learning score and use count survive fuzzy reservation",
          learnedDeath?.uses == 9 && learnedDeath?.score == learnedDeathWide?.score &&
          learnedDeath?.learned == learnedDeathWide?.learned && (learnedDeath?.learned ?? 0) > 0)
}

func nineKeyFuzzyChecks(_ args: [String]) {
    guard args.count > 2 else { print("nine-key fuzzy checks skipped: pass dict.bin and lm.bin"); return }
    guard let dict = MappedDictionary(path: args[1]), let model = LanguageModel(path: args[2]) else { fatalError("load") }
    let cases: [(FuzzyRules, String, String, String, String)] = [
        (.zZh, "zi", "只", "zhi", "z/zh forward"), (.zZh, "zhi", "子", "zi", "z/zh reverse"),
        (.cCh, "ci", "吃", "chi", "c/ch forward"), (.cCh, "chi", "此", "ci", "c/ch reverse"),
        (.sSh, "si", "是", "shi", "s/sh forward"), (.sSh, "shi", "死", "si", "s/sh reverse"),
        (.nL, "nan", "蓝", "lan", "n/l forward"), (.nL, "lan", "难", "nan", "n/l reverse"),
        (.anAng, "fan", "放", "fang", "an/ang forward"), (.anAng, "fang", "翻", "fan", "an/ang reverse"),
        (.enEng, "chen", "成", "cheng", "en/eng forward"), (.enEng, "cheng", "沉", "chen", "en/eng reverse"),
        (.inIng, "yin", "应", "ying", "in/ing forward"), (.inIng, "ying", "因", "yin", "in/ing reverse"),
    ]
    for (rule, input, target, rawSyllable, label) in cases {
        let strict = PinyinEngine(lexicon: PinyinLexicon(dictionary: dict, model: model, fuzzy: []))
        let loose = PinyinEngine(lexicon: PinyinLexicon(dictionary: dict, model: model, fuzzy: rule))
        let strictMatches = strict.nineKeyCandidates(input)
        let looseMatches = loose.nineKeyCandidates(input)
        let targetMatches = looseMatches.filter { $0.text == target }
        let targetRank = looseMatches.firstIndex { $0.text == target }.map { $0 + 1 }
        let rankText = targetRank.map(String.init) ?? "missing"
        print("FUZZY-9 \(label) input=\(NineKey.code(input)) target=\(target) rank=\(rankText) total=\(looseMatches.count)")
        check("nine-key fuzzy disabled \(label)", !strictMatches.contains { $0.text == target }, strictMatches.prefix(8).map(\.text))
        check("nine-key fuzzy enabled \(label)",
              targetMatches.count == 1 && targetMatches[0].syllables == [rawSyllable] &&
              targetMatches[0].consumed == input.utf8.count && targetMatches[0].parts == nil &&
              targetMatches[0].spelling == nil,
              targetMatches.map { ($0.text, $0.syllables, $0.consumed) })
    }

    let standard = PinyinEngine(lexicon: PinyinLexicon(dictionary: dict, model: model, fuzzy: .standard))
    let all = PinyinEngine(lexicon: PinyinLexicon(dictionary: dict, model: model, fuzzy: .all))
    check("standard fuzzy rules exclude an/ang", !standard.nineKeyCandidates("fan").contains { $0.text == "放" })
    check("all fuzzy rules enable an/ang", all.nineKeyCandidates("fan").contains { $0.text == "放" })
    let combined = all.nineKeyCandidates("zi")
    let combinedTarget = combined.filter { $0.text == "只" }
    let combinedRank = combined.firstIndex { $0.text == "只" }.map { String($0 + 1) } ?? "missing"
    print("FUZZY-9 combined zi target=只 rank=\(combinedRank) count=\(combinedTarget.count)")
    check("combined rules surface target", !combinedTarget.isEmpty, combinedTarget.count)
    check("combined rules emit target once", combinedTarget.count == 1, combinedTarget.count)
    check("combined rules retain raw reading", combinedTarget.first?.syllables == ["zhi"], combinedTarget.first?.syllables as Any)
    check("combined rules preserve consumed", combinedTarget.first?.consumed == 2, combinedTarget.first?.consumed as Any)

    let exactAndPartial = PinyinEngine(lexicon: PinyinLexicon(dictionary: dict, model: model, fuzzy: .zZh))
    let prefix = exactAndPartial.nineKeyCandidates("zi4")
    check("fuzzy query does not consume an unfinished following syllable",
          prefix.allSatisfy { $0.consumed <= 3 }, prefix.prefix(12).map { ($0.text, $0.consumed, $0.syllables) })
}

func nineKeySentenceFuzzyChecks(_ args: [String]) {
    guard args.count > 2, let dictionary = MappedDictionary(path: args[1]),
          let model = LanguageModel(path: args[2]) else {
        print("nine-key sentence fuzzy checks skipped: pass dict.bin and lm.bin")
        return
    }
    func signature(_ sentences: [SentenceDecoder.Sentence]) -> String {
        sentences.map { sentence in
            let parts = sentence.parts.map { "\($0.text):\($0.syllables.joined(separator: ",")):\($0.id):\($0.trade)" }
                .joined(separator: ";")
            return "\(sentence.text)|\(sentence.spelling)|\(sentence.cost.bitPattern)|\(parts)"
        }.joined(separator: "\n")
    }
    func matchSignature(_ matches: [NineKeySentenceMatch]) -> String {
        matches.map {
            "\($0.match.word.text)|\($0.match.word.syllables.joined(separator: ","))|\($0.match.word.id)|\($0.match.word.trade)|\($0.consumedDigits)|\($0.source)|\($0.stableOrder)|\($0.match.score.bitPattern)|\($0.match.learned.bitPattern)|\($0.match.uses)"
        }.joined(separator: "\n")
    }
    let cases: [(FuzzyRules, String, String, String, String)] = [
        (.zZh, "zi", "只", "zhi", "z/zh forward"), (.zZh, "zhi", "子", "zi", "z/zh reverse"),
        (.cCh, "ci", "吃", "chi", "c/ch forward"), (.cCh, "chi", "此", "ci", "c/ch reverse"),
        (.sSh, "si", "是", "shi", "s/sh forward"), (.sSh, "shi", "死", "si", "s/sh reverse"),
        (.nL, "nan", "蓝", "lan", "n/l forward"), (.nL, "lan", "难", "nan", "n/l reverse"),
        (.anAng, "fan", "放", "fang", "an/ang forward"), (.anAng, "fang", "翻", "fan", "an/ang reverse"),
        (.enEng, "chen", "成", "cheng", "en/eng forward"), (.enEng, "cheng", "沉", "chen", "en/eng reverse"),
        (.inIng, "yin", "应", "ying", "in/ing forward"), (.inIng, "ying", "因", "yin", "in/ing reverse"),
    ]
    for (rule, input, target, raw, label) in cases {
        let strictLexicon = PinyinLexicon(dictionary: dictionary, model: model, fuzzy: [])
        let strictDecoder = SentenceDecoder(lexicon: strictLexicon)
        let strictBudget = NineKeyFuzzyQueryBudget(limit: 32)
        let strict = strictDecoder.decodeNineKey(NineKey.code(input), before: nil, limit: 8,
                                                 fuzzyBudget: strictBudget)
        let looseLexicon = PinyinLexicon(dictionary: dictionary, model: model, fuzzy: rule)
        let looseDecoder = SentenceDecoder(lexicon: looseLexicon)
        let digits = NineKey.code(input)
        let budget = NineKeyFuzzyQueryBudget(limit: 32)
        let loose = looseDecoder.decodeNineKey(digits, before: nil, limit: 8, fuzzyBudget: budget)
        let rank = loose.firstIndex { $0.text == target }.map { $0 + 1 }
        print("FUZZY-9-SENTENCE-ATOM \(label) digits=\(digits) target=\(target) rank=\(rank.map(String.init) ?? "missing") queries=\(budget.used)")
        check("sentence fuzzy disabled \(label)", !strict.contains { $0.text == target } && strictBudget.used == 0,
              strict.map(\.text))
        let sentenceCandidates = looseLexicon.nineKeySentenceMatches(digits, limit: 16,
                                                                      budget: NineKeyFuzzyQueryBudget(limit: 32))
        let targetHits = sentenceCandidates.filter { $0.match.word.text == target && $0.source == .fuzzy }
        let targetHit = targetHits.first
        let exactReading = looseLexicon.matches([LexiconPiece(raw, isPrefix: false)], limit: 4096)
            .first { $0.word.text == target }
        check("sentence DP edge receives fuzzy hit and preserves metadata \(label)",
              targetHits.count == 1 && targetHit?.match.word.syllables == [raw] &&
              targetHit?.consumedDigits == digits.utf8.count && targetHit?.stableOrder == sentenceCandidates.firstIndex(where: { $0.match.word.text == target }) &&
              targetHit?.match.score == exactReading?.score && targetHit?.match.learned == exactReading?.learned &&
              targetHit?.match.uses == exactReading?.uses,
              targetHits.map { ($0.match.word.text, $0.match.word.syllables, $0.consumedDigits, $0.stableOrder, $0.match.score, $0.match.learned, $0.match.uses) })
    }

    let phraseCases: [(FuzzyRules, String, String, [String], String)] = [
        (.zZh, "zengfu", "政府", ["zheng", "fu"], "z/zh forward"),
        (.zZh, "gongzhuo", "工作", ["gong", "zuo"], "z/zh reverse"),
        (.cCh, "jiaoce", "轿车", ["jiao", "che"], "c/ch forward"),
        (.cCh, "zhuche", "注册", ["zhu", "ce"], "c/ch reverse"),
        (.sSh, "soufa", "守法", ["shou", "fa"], "s/sh forward"),
        (.sSh, "weishuo", "猥琐", ["wei", "suo"], "s/sh reverse"),
        (.nL, "zhuanni", "专利", ["zhuan", "li"], "n/l forward"),
        (.nL, "lengli", "能力", ["neng", "li"], "n/l reverse"),
        (.anAng, "shichan", "市场", ["shi", "chang"], "an/ang forward"),
        (.anAng, "changpin", "产品", ["chan", "pin"], "an/ang reverse"),
        (.enEng, "zhenfu", "政府", ["zheng", "fu"], "en/eng forward"),
        (.enEng, "bumeng", "部门", ["bu", "men"], "en/eng reverse"),
        (.inIng, "pinguo", "苹果", ["ping", "guo"], "in/ing forward"),
        (.inIng, "weixing", "微信", ["wei", "xin"], "in/ing reverse"),
    ]
    for (rule, input, target, rawReadings, label) in phraseCases {
        let lexicon = PinyinLexicon(dictionary: dictionary, model: model, fuzzy: rule)
        let directBudget = NineKeyFuzzyQueryBudget(limit: 32)
        let direct = lexicon.nineKeySentenceMatches(NineKey.code(input), limit: 16, budget: directBudget)
        let budget = NineKeyFuzzyQueryBudget(limit: 32)
        let sentences = SentenceDecoder(lexicon: lexicon)
            .decodeNineKey(NineKey.code(input), before: nil, limit: 8, fuzzyBudget: budget)
        let hits = sentences.filter { $0.text == target }
        let rank = sentences.firstIndex { $0.text == target }.map { $0 + 1 }
        let directTarget = direct.firstIndex { $0.match.word.text == target && $0.source == .fuzzy }.map { $0 + 1 }
        print("FUZZY-9-SENTENCE \(label) digits=\(NineKey.code(input)) target=\(target) direct=\(directTarget.map(String.init) ?? "missing") rank=\(rank.map(String.init) ?? "missing") directQueries=\(directBudget.used) requestQueries=\(budget.used)")
        check("multiword DP returns fuzzy sentence \(label)", hits.count == 1 &&
              hits[0].parts.flatMap(\.syllables) == rawReadings, sentences.map { ($0.text, $0.spelling) })
    }

    let standardLexicon = PinyinLexicon(dictionary: dictionary, model: model, fuzzy: .standard)
    let standardMatches = standardLexicon.nineKeySentenceMatches(
        NineKey.code("fangdui"), limit: 16, budget: NineKeyFuzzyQueryBudget(limit: 32))
    let all = SentenceDecoder(lexicon: PinyinLexicon(dictionary: dictionary, model: model, fuzzy: .all))
    let allBudget = NineKeyFuzzyQueryBudget(limit: 32)
    let allFan = all.decodeNineKey(NineKey.code("fangdui"), before: nil, limit: 8, fuzzyBudget: allBudget)
    check("standard sentence config excludes an/ang source", !standardMatches.contains {
        $0.match.word.text == "反对" && $0.source == .fuzzy
    })
    check("all sentence config enables an/ang", allFan.contains { $0.text == "反对" } && allBudget.used <= 32)

    let combinedLexicon = PinyinLexicon(dictionary: dictionary, model: model, fuzzy: .zZh)
    let combined = combinedLexicon.nineKeySentenceMatches(NineKey.code("zi"), limit: 16,
                                                           budget: NineKeyFuzzyQueryBudget(limit: 32))
    let exactChild = combined.first { $0.match.word.text == "子" }
    let fuzzySameKey = combined.filter { $0.match.word.text == "只" }
    check("exact and fuzzy sentence hits coexist with one fuzzy target",
          exactChild?.source == .exactFull && fuzzySameKey.count == 1 && fuzzySameKey[0].source == .fuzzy)
    check("sentence fuzzy shortlist has unique texts and stable order",
          Set(combined.map { "\($0.match.word.text)|\($0.match.word.syllables.joined(separator: ","))|\($0.match.word.id)|\($0.match.word.trade)" }).count == combined.count &&
          combined.enumerated().allSatisfy { $0.element.stableOrder == $0.offset })

    let zeroBudget = NineKeyFuzzyQueryBudget(limit: 0)
    let zeroResult = SentenceDecoder(lexicon: PinyinLexicon(dictionary: dictionary, model: model, fuzzy: .all))
        .decodeNineKey(NineKey.code("zi"), before: nil, limit: 8, fuzzyBudget: zeroBudget)
    let offResult = SentenceDecoder(lexicon: PinyinLexicon(dictionary: dictionary, model: model, fuzzy: []))
        .decodeNineKey(NineKey.code("zi"), before: nil, limit: 8,
                       fuzzyBudget: NineKeyFuzzyQueryBudget(limit: 32))
    check("budget zero yields exact-only output and no extra queries",
          zeroBudget.used == 0 && signature(zeroResult) == signature(offResult))

    let oneBudget = NineKeyFuzzyQueryBudget(limit: 1)
    _ = combinedLexicon.nineKeySentenceMatches(NineKey.code("zi"), limit: 16, budget: oneBudget)
    check("sentence query budget one is consumed exactly once", oneBudget.used == 1)
    check("sentence query budget cannot exceed the production cap",
          NineKeyFuzzyQueryBudget(limit: .max).limit == 32)
    let sharedBudget = NineKeyFuzzyQueryBudget(limit: 32)
    for _ in 0..<64 {
        _ = combinedLexicon.nineKeySentenceMatches(NineKey.code("zi"), limit: 16, budget: sharedBudget)
    }
    check("shared request budget stops at 32 across repeated substrings", sharedBudget.used == 32)
    let afterExhaustion = combinedLexicon.nineKeySentenceMatches(NineKey.code("zi"), limit: 16, budget: sharedBudget)
    check("budget exhaustion preserves exact candidates and adds no queries",
          sharedBudget.used == 32 && afterExhaustion.allSatisfy { $0.source != .fuzzy })

    let repeatedCode = "962894432682934743663244326"
    for limit in [0, 1, 32] {
        let cachedLexicon = PinyinLexicon(dictionary: dictionary, model: model, fuzzy: .all)
        let cachedBudget = NineKeyFuzzyQueryBudget(limit: limit, cacheCodeHits: true, trackQueryCounts: true)
        let cachedSentences = SentenceDecoder(lexicon: cachedLexicon)
            .decodeNineKey(repeatedCode, before: nil, limit: 8, fuzzyBudget: cachedBudget)
        let uncachedLexicon = PinyinLexicon(dictionary: dictionary, model: model, fuzzy: .all)
        let uncachedBudget = NineKeyFuzzyQueryBudget(limit: limit, cacheCodeHits: false, trackQueryCounts: true)
        let uncachedSentences = SentenceDecoder(lexicon: uncachedLexicon)
            .decodeNineKey(repeatedCode, before: nil, limit: 8, fuzzyBudget: uncachedBudget)
        check("request code-hit cache preserves sentence and budget at limit \(limit)",
              signature(cachedSentences) == signature(uncachedSentences) &&
              cachedBudget.used == uncachedBudget.used)
        if limit == 32 {
            check("request code-hit cache reduces physical index queries at limit 32",
                  cachedBudget.dictionaryQueryCount < uncachedBudget.dictionaryQueryCount &&
                  cachedBudget.codeHitCacheHitCount > 0 &&
                  cachedBudget.dictionaryQueryCount + cachedBudget.codeHitCacheHitCount == cachedBudget.used,
                  (cachedBudget.dictionaryQueryCount, cachedBudget.codeHitCacheHitCount,
                   uncachedBudget.dictionaryQueryCount, cachedBudget.used))
        }
    }

    let cachedMatchLexicon = PinyinLexicon(dictionary: dictionary, model: model, fuzzy: .all)
    let cachedMatchBudget = NineKeyFuzzyQueryBudget(limit: 32, cacheCodeHits: true, trackQueryCounts: true)
    let cachedMatches = cachedMatchLexicon.nineKeySentenceMatches(
        repeatedCode, limit: 16, budget: cachedMatchBudget)
    let uncachedMatchLexicon = PinyinLexicon(dictionary: dictionary, model: model, fuzzy: .all)
    let uncachedMatchBudget = NineKeyFuzzyQueryBudget(limit: 32, cacheCodeHits: false, trackQueryCounts: true)
    let uncachedMatches = uncachedMatchLexicon.nineKeySentenceMatches(
        repeatedCode, limit: 16, budget: uncachedMatchBudget)
    check("request code-hit cache preserves all structured hit metadata",
          matchSignature(cachedMatches) == matchSignature(uncachedMatches) &&
          cachedMatchBudget.used == uncachedMatchBudget.used &&
          cachedMatchBudget.dictionaryQueryCount < uncachedMatchBudget.dictionaryQueryCount &&
          cachedMatchBudget.dictionaryQueryCount + cachedMatchBudget.codeHitCacheHitCount == cachedMatchBudget.used,
          (cachedMatches.count, cachedMatchBudget.used, cachedMatchBudget.dictionaryQueryCount,
           cachedMatchBudget.codeHitCacheHitCount, uncachedMatchBudget.dictionaryQueryCount))

    let scopedLexicon = PinyinLexicon(dictionary: dictionary, model: model, fuzzy: .all)
    let requestOne = NineKeyFuzzyQueryBudget(limit: 32, trackQueryCounts: true)
    let requestOneMatches = scopedLexicon.nineKeySentenceMatches(
        NineKey.code("zengfu"), limit: 16, budget: requestOne)
    let requestTwo = NineKeyFuzzyQueryBudget(limit: 32, trackQueryCounts: true)
    let requestTwoMatches = scopedLexicon.nineKeySentenceMatches(
        NineKey.code("zengfu"), limit: 16, budget: requestTwo)
    check("code-hit cache is isolated by request budget",
          matchSignature(requestOneMatches) == matchSignature(requestTwoMatches) &&
          requestOne.dictionaryQueryCount > 0 && requestTwo.dictionaryQueryCount > 0 &&
          requestTwo.codeHitCacheHitCount > 0)

    let versionedLexicon = PinyinLexicon(dictionary: dictionary, model: model, fuzzy: .zZh)
    let versionedBudget = NineKeyFuzzyQueryBudget(limit: 32, trackQueryCounts: true)
    _ = versionedLexicon.nineKeySentenceMatches(NineKey.code("zi"), limit: 16, budget: versionedBudget)
    let queriesBeforeLearning = versionedBudget.dictionaryQueryCount
    versionedLexicon.learn("只", ["zhi"], uses: 9)
    let afterLearning = versionedLexicon.nineKeySentenceMatches(
        NineKey.code("zi"), limit: 16, budget: versionedBudget)
    let learnedAfterCache = afterLearning.first { $0.match.word.text == "只" && $0.source == .fuzzy }
    check("code-hit cache does not reuse rows across learning versions",
          versionedBudget.dictionaryQueryCount > queriesBeforeLearning &&
          learnedAfterCache?.match.uses == 9 && (learnedAfterCache?.match.learned ?? 0) > 0)

    let exactOnlyBudget = NineKeyFuzzyQueryBudget(limit: 32, trackQueryCounts: true)
    _ = SentenceDecoder(lexicon: PinyinLexicon(dictionary: dictionary, model: model, fuzzy: []))
        .decodeNineKey(repeatedCode, before: nil, limit: 8, fuzzyBudget: exactOnlyBudget)
    check("rules-off sentence decoding performs no fuzzy index probes",
          exactOnlyBudget.used == 0 && exactOnlyBudget.dictionaryQueryCount == 0 &&
          exactOnlyBudget.codeHitCacheHitCount == 0)

    let learnedLexicon = PinyinLexicon(dictionary: dictionary, model: model, fuzzy: .zZh)
    learnedLexicon.learn("只", ["zhi"], uses: 5)
    let learned = learnedLexicon.nineKeySentenceMatches(NineKey.code("zi"), limit: 16,
                                                         budget: NineKeyFuzzyQueryBudget(limit: 32))
        .first { $0.match.word.text == "只" && $0.source == .fuzzy }
    check("sentence fuzzy match carries updated learning score and uses", learned?.match.uses == 5 &&
          (learned?.match.learned ?? 0) > 0 && learned?.match.score != nil, learned?.match as Any)

    let engine = PinyinEngine(lexicon: PinyinLexicon(dictionary: dictionary, model: model, fuzzy: .zZh))
    let locked = engine.nineKeyCandidates("zi'")
    let separated = engine.nineKeyCandidates("94'2")
    check("locked reading and separator remain word-path only", locked.allSatisfy { $0.parts == nil } &&
          separated.allSatisfy { $0.parts == nil })
    let singleDigit = PinyinEngine(lexicon: PinyinLexicon(dictionary: dictionary, model: model, fuzzy: .all))
        .nineKeyCandidates("2")
    check("single-digit Release crash sample completes", !singleDigit.isEmpty && singleDigit.allSatisfy { $0.consumed <= 1 },
          singleDigit.prefix(4).map { ($0.text, $0.consumed, $0.syllables) })
    check("delete then retype returns to the same deterministic sentence", {
        let input = NineKey.code("zi")
        let deleted = NineKey.backspace(input + "4")
        let first = SentenceDecoder(lexicon: PinyinLexicon(dictionary: dictionary, model: model, fuzzy: .zZh))
            .decodeNineKey(input, before: nil, limit: 8, fuzzyBudget: NineKeyFuzzyQueryBudget(limit: 32))
        let second = SentenceDecoder(lexicon: PinyinLexicon(dictionary: dictionary, model: model, fuzzy: .zZh))
            .decodeNineKey(deleted, before: nil, limit: 8, fuzzyBudget: NineKeyFuzzyQueryBudget(limit: 32))
        return deleted == input && signature(first) == signature(second)
    }())

    let exactReadingDecoder = SentenceDecoder(lexicon: PinyinLexicon(dictionary: dictionary, model: model, fuzzy: .zZh))
    let fuzzyWorld = exactReadingDecoder.decodeNineKey(NineKey.code("zengfu"), before: nil, limit: 8,
                                                        fuzzyBudget: NineKeyFuzzyQueryBudget(limit: 32))
        .first { $0.text == "政府" }
    let exactWorld = exactReadingDecoder.decodeNineKey(NineKey.code("zhengfu"), before: nil, limit: 8,
                                                        fuzzyBudget: NineKeyFuzzyQueryBudget(limit: 0))
        .first { $0.text == "政府" }
    check("fuzzy penalty is applied once", fuzzyWorld != nil && exactWorld != nil &&
          abs((fuzzyWorld!.cost - exactWorld!.cost) - 4.5) < 0.0001,
          (fuzzyWorld?.cost, exactWorld?.cost))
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

func englishSmartChecks(_ args: [String]) {
    guard args.count > 2, let dictionary = MappedDictionary(path: args[1]),
          let model = LanguageModel(path: args[2]) else {
        print("English smart candidate checks skipped: pass dict.bin and lm.bin")
        return
    }
    let resourcePath = "Sources/PinyinCore/Resources/english.txt"
    let text = try! String(contentsOfFile: resourcePath, encoding: .utf8)
    let forms = text.split(whereSeparator: \.isNewline).map(String.init)
    var byKey: [String: String] = [:]
    for form in forms where byKey[form.lowercased()] == nil { byKey[form.lowercased()] = form }
    let lexicon = PinyinLexicon(dictionary: dictionary, model: model)
    let engine = PinyinEngine(lexicon: lexicon)

    func isWholePinyin(_ input: String) -> Bool {
        let letters = Array(input.utf8)
        var reachable = [Bool](repeating: false, count: letters.count + 1)
        reachable[0] = true
        for start in letters.indices where reachable[start] {
            let last = min(start + 6, letters.count)
            if start < last {
                for end in (start + 1)...last where lexicon.isSyllable(String(decoding: letters[start..<end], as: UTF8.self)) {
                    reachable[end] = true
                }
            }
        }
        return reachable[letters.count]
    }
    func exactSpelling(_ candidate: PinyinEngine.Candidate, _ input: String) -> Bool {
        candidate.id != PinyinEngine.englishId && candidate.consumed >= input.utf8.count &&
            candidate.spelling?.filter { $0 != " " && $0 != "'" } == input
    }
    func makeSession(_ input: String, english: EnglishWords?, background: Bool = false) -> (KeyboardSession, FakeField) {
        let field = FakeField()
        let learner = PinyinLearner(data: PinyinUserData(), lexicon: lexicon)
        let session = KeyboardSession(lexicon: lexicon, learner: learner, english: english,
                                      target: field, decodesInBackground: background)
        input.forEach { session.type($0) }
        return (session, field)
    }

    let examples = [("macos", "macOS"), ("iphone", "iPhone"), ("ios", "iOS"),
                    ("github", "GitHub"), ("chatgpt", "ChatGPT"), ("openai", "OpenAI"), ("youtube", "YouTube")]
    var exampleOK = true
    var exampleDetails: [String] = []
    for (input, expected) in examples {
        let (session, _) = makeSession(input, english: EnglishWords(words: text))
        let rank = session.candidates.firstIndex { $0.text == expected && $0.id == PinyinEngine.englishId }.map { $0 + 1 }
        let raw = session.candidates.contains { $0.text == input && $0.id == PinyinEngine.englishId }
        exampleDetails.append("\(input)=\(rank.map(String.init) ?? "missing")")
        exampleOK = exampleOK && byKey[input] == expected && rank == 1 && raw && session.composing == input
    }
    check("requested English spellings are canonical Top-1 and raw input remains selectable", exampleOK,
          (exampleDetails, examples.compactMap { byKey[$0.0] }))

    var pinyinProtected = true
    var protectedDetails: [String] = []
    for input in ["shi", "an", "ai", "nihao"] {
        let (session, _) = makeSession(input, english: EnglishWords(words: text))
        let first = session.candidates.first
        protectedDetails.append("\(input):\(first?.text ?? "empty")")
        pinyinProtected = pinyinProtected && first != nil && first?.id != PinyinEngine.englishId
    }
    check("obvious Pinyin inputs keep Chinese first", pinyinProtected, protectedDetails)

    // Names, trade and technical terms from tools/english_extra.txt.
    let terms = ["Anthropic", "Claude", "DeepSeek", "JavaScript", "Kubernetes", "Incoterms", "FOB", "MOQ", "shipped", "quotations"]
    let missed = terms.filter { makeSession($0.lowercased(), english: EnglishWords(words: text)).0.items.first != $0 }
    check("names, trade and technical terms come first", missed.isEmpty, missed)
    var yielding: [String] = []
    for (input, form) in [("diy", "DIY"), ("sms", "SMS"), ("wms", "WMS"), ("laos", "Laos"), ("llm", "LLM")] {
        let english = EnglishWords(words: text)
        let before = makeSession(input, english: english).0
        english.picked(form)
        english.picked(form)
        let after = makeSession(input, english: english).0
        if before.candidates.first?.id == PinyinEngine.englishId || !before.items.prefix(3).contains(form) || after.items.first != form {
            yielding.append(input)
        }
    }
    check("everyday short pinyin goes before the same acronym until it is picked", yielding.isEmpty, yielding)

    var seenStandard = Set<String>()
    let standardInputs = forms.map { $0.lowercased() }.filter { input in
        input.utf8.count >= 3 && !isWholePinyin(input) && seenStandard.insert(input).inserted
    }.prefix(100)
    var standardCount = 0
    var standardFailures: [String] = []
    for input in standardInputs {
        let baseline = engine.candidates(input)
        let (session, _) = makeSession(input, english: EnglishWords(words: text))
        let chinese = session.candidates.filter { $0.id != PinyinEngine.englishId }
        standardCount += 1
        if session.candidates.first?.id != PinyinEngine.englishId ||
            session.candidates.first?.text != byKey[input] || chinese != baseline {
            if standardFailures.count < 5 { standardFailures.append(input) }
        }
    }
    check("100 unambiguous dictionary forms promote English and preserve Chinese order",
          standardCount == 100 && standardFailures.isEmpty, (standardCount, standardFailures))

    var seenAmbiguous = Set<String>()
    var ambiguousCount = 0
    var ambiguousFailures: [String] = []
    for form in forms {
        let input = form.lowercased()
        guard input.utf8.count >= 3, seenAmbiguous.insert(input).inserted,
              isWholePinyin(input) else { continue }
        let baseline = engine.candidates(input)
        guard baseline.contains(where: { exactSpelling($0, input) }) else { continue }
        let english = EnglishWords(words: text)
        english.picked(form)
        english.picked(form)
        let (session, _) = makeSession(input, english: english)
        let chinese = session.candidates.filter { $0.id != PinyinEngine.englishId }
        ambiguousCount += 1
        if session.candidates.first?.id == PinyinEngine.englishId ||
            session.candidates.first != baseline.first || chinese != baseline ||
            !session.candidates.contains(where: { $0.text == form && $0.id == PinyinEngine.englishId }) {
            if ambiguousFailures.count < 5 { ambiguousFailures.append(input) }
        }
        if ambiguousCount == 100 { break }
    }
    check("100 complete-Pinyin English ambiguities keep Chinese Top-1 after two English picks",
          ambiguousCount == 100 && ambiguousFailures.isEmpty, (ambiguousCount, ambiguousFailures))

    let learnablePinyin = forms.map { $0.lowercased() }.first { input in
        input.utf8.count >= 4 && isWholePinyin(input) && !engine.candidates(input).contains { exactSpelling($0, input) }
    }
    var learnedPromotion = false
    if let input = learnablePinyin, let canonical = byKey[input] {
        let english = EnglishWords(words: text)
        var selectedTwice = true
        for _ in 0..<2 {
            let (session, field) = makeSession(input, english: english)
            if let index = session.items.firstIndex(of: canonical) {
                session.tapItem(index)
                selectedTwice = selectedTwice && field.text == canonical && !session.isComposing
            } else { selectedTwice = false }
        }
        let (after, _) = makeSession(input, english: english)
        learnedPromotion = selectedTwice && after.candidates.first?.id == PinyinEngine.englishId &&
            after.candidates.first?.text == canonical
    }
    check("two explicit English selections still promote a non-exact Pinyin collision",
          learnablePinyin != nil && learnedPromotion, learnablePinyin as Any)

    let caseForms = forms.filter { $0 != $0.lowercased() && byKey[$0.lowercased()] == $0 }.prefix(25)
    var caseCount = 0
    var caseFailures: [String] = []
    for canonical in caseForms {
        let input = canonical.lowercased()
        let (session, _) = makeSession(input, english: EnglishWords(words: text))
        let canonicalRow = session.items.firstIndex(of: canonical)
        let rawRow = session.items.firstIndex(of: input)
        caseCount += 1
        if session.composing != input || canonicalRow == nil || rawRow == nil {
            if caseFailures.count < 5 { caseFailures.append(input) }
        }
    }
    check("25 canonical-case words retain composition and expose raw spelling", caseCount == 25 && caseFailures.isEmpty,
          (caseCount, caseFailures))

    let uppercaseForms = Array(caseForms.prefix(25))
    var uppercaseCount = 0
    var uppercaseFailures: [String] = []
    for canonical in uppercaseForms {
        let field = FakeField()
        let session = KeyboardSession(lexicon: lexicon, learner: PinyinLearner(data: PinyinUserData(), lexicon: lexicon),
                                      english: EnglishWords(words: text), target: field)
        canonical.uppercased().forEach { session.type($0) }
        uppercaseCount += 1
        if field.text != canonical.uppercased() || session.isComposing { if uppercaseFailures.count < 5 { uppercaseFailures.append(canonical) } }
    }
    check("25 shifted/canonical inputs preserve exact existing direct-commit behavior",
          uppercaseCount == 25 && uppercaseFailures.isEmpty, (uppercaseCount, uppercaseFailures))

    let capsField = FakeField()
    let capsSession = KeyboardSession(lexicon: lexicon, learner: PinyinLearner(data: PinyinUserData(), lexicon: lexicon),
                                      english: EnglishWords(words: text), target: capsField)
    "USB".forEach { capsSession.type($0) }
    capsSession.capsLockReleased()
    "nihao".forEach { capsSession.type($0) }
    check("letters are pinyin again once Caps Lock is off",
          capsField.text.hasPrefix("USB") && capsSession.composing == "nihao" && capsSession.candidates.first?.text == "你好",
          (capsField.text, capsSession.composing))
    let shiftField = FakeField()
    let shiftSession = KeyboardSession(lexicon: lexicon, learner: PinyinLearner(data: PinyinUserData(), lexicon: lexicon),
                                       english: EnglishWords(words: text), target: shiftField)
    "Hello".forEach { shiftSession.type($0) }
    check("a word begun with a single Shift stays English", shiftField.text == "Hello" && !shiftSession.isComposing, shiftField.text)

    let known = Set(byKey.keys)
    var unknowns: [String] = []
    var suffix = 0
    func alphabeticSuffix(_ value: Int) -> String {
        var value = value
        var result = ""
        repeat {
            result = String(UnicodeScalar(97 + value % 26)!) + result
            value /= 26
        } while value > 0
        return result
    }
    while unknowns.count < 25 {
        let candidate = "zzqv" + alphabeticSuffix(suffix)
        suffix += 1
        if !known.contains(candidate) { unknowns.append(candidate) }
    }
    var unknownFailures: [String] = []
    for input in unknowns {
        let (session, field) = makeSession(input, english: EnglishWords(words: text))
        let unchangedBeforeCommit = session.composing == input && !session.candidates.contains { $0.id == PinyinEngine.englishId }
        let returned = session.returnKey()
        if !unchangedBeforeCommit || !returned || field.text != input { unknownFailures.append(input) }
    }
    check("25 unknown strings retain and return original text", unknownFailures.isEmpty, unknownFailures.prefix(5))

    let boundaryForms = Array(standardInputs.prefix(20))
    var tapCount = 0, rawPickCount = 0, spaceCount = 0, returnCount = 0, asyncCount = 0
    var boundaryFailures: [String] = []
    for input in boundaryForms {
        let canonical = byKey[input]!
        let (tapSession, tapField) = makeSession(input, english: EnglishWords(words: text))
        if let index = tapSession.items.firstIndex(of: canonical) { tapSession.tapItem(index) }
        tapCount += 1
        if tapField.text != canonical || tapSession.isComposing { boundaryFailures.append("tap:" + input) }

        let (rawSession, rawField) = makeSession(input, english: EnglishWords(words: text))
        if let index = rawSession.items.firstIndex(of: input) { rawSession.tapItem(index) }
        rawPickCount += 1
        if rawField.text != input || rawSession.isComposing { boundaryFailures.append("raw:" + input) }

        let (spaceSession, spaceField) = makeSession(input, english: EnglishWords(words: text))
        spaceSession.space()
        spaceCount += 1
        if spaceField.text != canonical || spaceSession.isComposing { boundaryFailures.append("space:" + input) }

        let (returnSession, returnField) = makeSession(input, english: EnglishWords(words: text))
        _ = returnSession.returnKey()
        returnCount += 1
        if returnField.text != input || returnSession.isComposing { boundaryFailures.append("return:" + input) }

        let (asyncSession, _) = makeSession(input, english: EnglishWords(words: text), background: true)
        asyncSession.backspace()
        if let last = input.last { asyncSession.type(last) }
        asyncSession.settle()
        asyncCount += 1
        if asyncSession.composing != input || asyncSession.candidates.first?.text != canonical ||
            asyncSession.candidates.first?.id != PinyinEngine.englishId { boundaryFailures.append("async-delete:" + input) }
    }
    let boundaryTotal = tapCount + rawPickCount + spaceCount + returnCount + asyncCount
    check("100 submit/delete/async boundary scenarios preserve explicit selection semantics",
          boundaryTotal == 100 && tapCount == 20 && rawPickCount == 20 && spaceCount == 20 &&
          returnCount == 20 && asyncCount == 20 && boundaryFailures.isEmpty,
          (boundaryTotal, tapCount, rawPickCount, spaceCount, returnCount, asyncCount, boundaryFailures.prefix(8)))

    let nineKey = KeyboardSession(lexicon: lexicon, learner: PinyinLearner(data: PinyinUserData(), lexicon: lexicon),
                                 english: EnglishWords(words: text), target: FakeField())
    nineKey.nineKey = true
    for digit in NineKey.code("iphone") { nineKey.typeDigit(digit) }
    nineKey.settle()
    check("nine-key candidate route does not receive English candidates",
          nineKey.candidates.allSatisfy { $0.id != PinyinEngine.englishId })

    let disabledInput = "iphone"
    let base = engine.candidates(disabledInput)
    let (disabled, _) = makeSession(disabledInput, english: nil)
    check("English-disabled full-key output equals the decoder baseline", disabled.candidates == base)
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

final class ReverseSentenceScorer: SentenceScorer, @unchecked Sendable {
    func score(_ texts: [String]) -> [Float]? { texts.indices.map { Float($0) * 1_000 } }
}

@MainActor func englishRerankChecks(_ args: [String]) async {
    guard args.count > 2, let dictionary = MappedDictionary(path: args[1]),
          let model = LanguageModel(path: args[2]) else { return }
    let lexicon = PinyinLexicon(dictionary: dictionary, model: model)
    let words = try! String(contentsOfFile: "Sources/PinyinCore/Resources/english.txt", encoding: .utf8)
    func run(_ input: String, expectsEnglishTop: Bool) async -> (Bool, [String], [String]) {
        let scorer = GatedScorer(promoteLast: true)
        let coordinator = ModelExecutionCoordinator(load: { _, _ in scorer })
        let binding = coordinator.bind()
        coordinator.setModelDemand(.enabled(modelPath: "test", vocabPath: "test"), binding: binding)
        let ready = await eventually { coordinator.isReady(binding) }
        guard ready else { coordinator.unbind(binding); return (false, [], []) }
        let field = FakeField()
        let session = KeyboardSession(lexicon: lexicon,
                                      learner: PinyinLearner(data: PinyinUserData(), lexicon: lexicon),
                                      english: EnglishWords(words: words), target: field, decodesInBackground: true)
        session.bindModel(coordinator, binding: binding)
        input.forEach { session.type($0) }
        let baseReady = await eventually { scorer.activeCalls == 1 }
        let base = session.candidates
        scorer.release.signal()
        let inferred = await eventually { coordinator.performance.counter(.completedInference) > 0 }
        let applied = await eventually { coordinator.workerIdle && session.candidates != base }
        let final = session.candidates
        let chineseTop = final.first?.id != PinyinEngine.englishId
        let englishTop = final.first?.id == PinyinEngine.englishId
        let basePriority = expectsEnglishTop ? base.first?.id == PinyinEngine.englishId : base.first?.id != PinyinEngine.englishId
        let choicesRetained = [base, final].allSatisfy { candidates in
            candidates.contains(where: { $0.text == input && $0.id == PinyinEngine.englishId }) &&
                candidates.contains(where: { $0.text == byCanonical(input, words: words) && $0.id == PinyinEngine.englishId })
        }
        let valid = baseReady && inferred && applied && basePriority && choicesRetained &&
            (expectsEnglishTop ? englishTop : chineseTop)
        session.detach()
        coordinator.unbind(binding)
        return (valid, base.prefix(4).map(\.text), final.prefix(4).map(\.text))
    }
    func byCanonical(_ input: String, words: String) -> String {
        words.split(whereSeparator: \.isNewline).map(String.init).first { $0.lowercased() == input } ?? input
    }
    let (brandOK, brandBase, brandFinal) = await run("macos", expectsEnglishTop: true)
    let (pinyinOK, pinyinBase, pinyinFinal) = await run("china", expectsEnglishTop: false)
    check("AI rerank preserves trusted English Top-1", brandOK, (brandBase, brandFinal))
    check("AI rerank preserves Chinese priority for ambiguous Pinyin and both English choices",
          pinyinOK, (pinyinBase, pinyinFinal))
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
    let emptyPhaseReport = timings.report()
    check("unexecuted decode phases are explicit without fake samples",
          emptyPhaseReport.contains("decode.fullSentenceDecode count=0 status=not_executed") &&
          !emptyPhaseReport.contains("decode.fullSentenceDecode count=0 retained="))
    timings.recordDecodePhase(.fullWordCandidates, from: 0, to: 1_000_000)
    let phase = timings.decodePhaseSummaries()[.fullWordCandidates]
    check("decode phase timing exposes count, percentiles and maximum",
          phase?.count == 1 && phase?.retained == 1 && phase?.p50 == 1 && phase?.p95 == 1 &&
          phase?.p99 == 1 && phase?.maximum == 1)
    let start = RerankPerformance.now()
    for _ in 0..<10000 { timings.add(.baseCompute, milliseconds: 1) }
    let elapsed = Double(RerankPerformance.now() - start) / 1_000_000
    print("METRIC OVERHEAD 10000 appends ms=\(elapsed), latest256; sample rate=100%")
    let phaseTimings = RerankPerformance()
    let phaseStart = RerankPerformance.now()
    for _ in 0..<10000 { phaseTimings.recordDecodePhase(.fullWordCandidates, from: 10, to: 11) }
    let phaseElapsed = Double(RerankPerformance.now() - phaseStart) / 1_000_000
    print("DECODE PHASE METRIC OVERHEAD 10000 appends ms=\(phaseElapsed), latest256; sample rate=100%")
}

func decodePhaseChecks(_ args: [String]) {
    guard args.count > 2, let dictionary = MappedDictionary(path: args[1]),
          let model = LanguageModel(path: args[2]) else {
        print("decode phase candidate checks skipped: pass dict.bin and lm.bin")
        return
    }
    let engine = PinyinEngine(lexicon: PinyinLexicon(dictionary: dictionary, model: model))
    let fullTiming = RerankPerformance()
    let fullBaseline = engine.candidates("nihao")
    let fullMeasured = engine.candidates("nihao", phasePerformance: fullTiming)
    let fullPhases = fullTiming.decodePhaseSummaries()
    check("phase timing leaves full-key candidates and order unchanged", fullMeasured == fullBaseline)
    check("full-key prepare records each executed phase once",
          [RerankPerformance.DecodePhase.fullWordCandidates, .fullSentenceDecode, .fullIsWholePinyin,
           .fullInitialCandidates, .fullOtherSplitCandidates, .fullAssemble]
            .allSatisfy { fullPhases[$0]?.count == 1 } &&
          fullPhases.keys.allSatisfy { $0.rawValue.hasPrefix("full") })

    let nineTiming = RerankPerformance()
    let nineBaseline = engine.nineKeyCandidates("64426")
    let nineMeasured = engine.nineKeyCandidates("64426", phasePerformance: nineTiming)
    let ninePhases = nineTiming.decodePhaseSummaries()
    check("phase timing leaves nine-key candidates and order unchanged", nineMeasured == nineBaseline)
    check("nine-key route records only its executed stages",
          [RerankPerformance.DecodePhase.nineKeyParse, .nineKeyWordCandidates,
           .nineKeySentenceDecode, .nineKeyAssemble].allSatisfy { ninePhases[$0]?.count == 1 } &&
          ninePhases.keys.allSatisfy { $0.rawValue.hasPrefix("nineKey") } &&
          nineTiming.report().contains("decode.fullWordCandidates count=0 status=not_executed"))
    let report = fullTiming.report() + nineTiming.report()
    check("phase report contains no typed or candidate text", !report.contains("nihao") && !report.contains("你好"))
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
    let settleCounts = session.performance.settleSourceCounts()
    check("settle source and stale base decode diagnostics are counted",
          (settleCounts[.external] ?? 0) >= 2 && (settleCounts[.space] ?? 0) == 1 &&
          session.performance.counter(.staleBaseDecode) >= 1,
          "sources=\(settleCounts) stale=\(session.performance.counter(.staleBaseDecode))")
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
if ProcessInfo.processInfo.environment["ZN_FUZZY_ONLY"] == "1" {
    fuzzyChecks(arguments)
    nineKeyFuzzyChecks(arguments)
    nineKeySentenceFuzzyChecks(arguments)
} else {
    shiftStateChecks()
    touchLearningChecks()
    await aiChecks()
    pastedKeyChecks()
    everydayWordChecks(arguments)
    markedTextChecks(arguments)
    learningChecks(arguments)
    sessionChecks(arguments)
    englishSmartChecks(arguments)
    await englishRerankChecks(arguments)
    fuzzyChecks(arguments)
    nineKeyFuzzyChecks(arguments)
    nineKeySentenceFuzzyChecks(arguments)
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
    decodePhaseChecks(arguments)
    await cooperativeCoordinatorChecks(arguments)
    realCancellationChecks()
    await stage2RuntimeSamples(arguments)
    await finalBaseMetricChecks(arguments)
    await finalAIMetricChecks()
}
print(failures == 0 ? "all passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)

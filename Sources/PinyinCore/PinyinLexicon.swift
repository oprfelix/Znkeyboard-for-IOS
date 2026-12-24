import Foundation

/// A dictionary word: [syllables] is its raw pinyin; [id] its language-model id, or -1.
public struct Word {
    public let text: String
    public let syllables: [String]
    public let id: Int
    public let trade: Bool
    /// From the lists of what people say to friends and family; like [trade], it ranks higher.
    public var everyday = false
}

/// A word found for typed pieces, with what it ranks by.
public struct Match {
    public let word: Word
    public let score: Float
    /// What the user's picks added to [score], and the picks that count (see learnedUses).
    public let learned: Float
    public let uses: Int
}

/// A deterministic, request-local limit for additional nine-key fuzzy index queries.
@_spi(Testing) public final class NineKeyFuzzyQueryBudget {
    private struct CodeHitsKey: Hashable {
        let lexicon: ObjectIdentifier
        let version: Int
        let digits: String
    }

    public let limit: Int
    public private(set) var used = 0
    /// Counts physical `codeHits` calls and request-local reuse, separately from signature probes.
    @_spi(Testing) public private(set) var dictionaryQueryCount = 0
    @_spi(Testing) public private(set) var codeHitCacheHitCount = 0
    private let codeHitCacheEnabled: Bool
    private let tracksQueryCounts: Bool
    private var codeHitCache: [CodeHitsKey: [Int]] = [:]

    /// The cache belongs to this request budget. Production creates one budget per decode request.
    /// Tests may disable reuse to compare exact candidate output and probe consumption.
    public init(limit: Int = 32, cacheCodeHits: Bool = true, trackQueryCounts: Bool = false) {
        self.limit = min(32, max(0, limit))
        self.codeHitCacheEnabled = cacheCodeHits
        self.tracksQueryCounts = trackQueryCounts
    }

    func consume() -> Bool {
        guard used < limit else { return false }
        used += 1
        return true
    }

    func codeHits(for digits: String, lexicon: ObjectIdentifier, version: Int,
                  query: () -> [Int]) -> [Int] {
        let key = CodeHitsKey(lexicon: lexicon, version: version, digits: digits)
        if codeHitCacheEnabled, let cached = codeHitCache[key] {
            if tracksQueryCounts { codeHitCacheHitCount += 1 }
            return cached
        }
        if tracksQueryCounts { dictionaryQueryCount += 1 }
        let hits = query()
        if codeHitCacheEnabled { codeHitCache[key] = hits }
        return hits
    }
}

@_spi(Testing) public enum NineKeyMatchSource: Equatable {
    case exactFull
    case exactInitials
    case fuzzy
}

@_spi(Testing) public struct NineKeySentenceMatch {
    public let match: Match
    public let consumedDigits: Int
    public let source: NineKeyMatchSource
    public let stableOrder: Int
}

private struct NineKeySentenceIdentity: Hashable {
    let text: String
    let syllables: [String]
    let id: Int
    let trade: Bool

    init(_ word: Word) {
        text = word.text
        syllables = word.syllables
        id = word.id
        trade = word.trade
    }
}

/// One typed piece: a whole syllable that must match exactly, or the start of one.
public struct LexiconPiece {
    public let text: String
    public let isPrefix: Bool
    public init(_ text: String, isPrefix: Bool) {
        self.text = text
        self.isPrefix = isPrefix
    }
}

/// Fuzzy sounds: each rule folds the second spelling onto the first, as on Android.
public struct FuzzyRules: OptionSet, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let zZh = FuzzyRules(rawValue: 1)
    public static let cCh = FuzzyRules(rawValue: 2)
    public static let sSh = FuzzyRules(rawValue: 4)
    public static let nL = FuzzyRules(rawValue: 8)
    public static let anAng = FuzzyRules(rawValue: 16)
    public static let enEng = FuzzyRules(rawValue: 32)
    public static let inIng = FuzzyRules(rawValue: 64)
    public static let all: FuzzyRules = [.zZh, .cCh, .sSh, .nL, .anAng, .enEng, .inIng]
    /// What a new user starts with.
    public static let standard: FuzzyRules = all.subtracting(.anAng)
    public static let labelled: [(rule: FuzzyRules, label: String)] = [
        (.zZh, "z = zh"), (.cCh, "c = ch"), (.sSh, "s = sh"), (.nL, "n = l"),
        (.anAng, "an = ang"), (.enEng, "en = eng"), (.inIng, "in = ing"),
    ]

    func normalize(_ syllable: String) -> String {
        var s = syllable
        if contains(.zZh), s.hasPrefix("zh") { s = "z" + s.dropFirst(2) }
        if contains(.cCh), s.hasPrefix("ch") { s = "c" + s.dropFirst(2) }
        if contains(.sSh), s.hasPrefix("sh") { s = "s" + s.dropFirst(2) }
        if contains(.nL), s.hasPrefix("l") { s = "n" + s.dropFirst(1) }
        if s.count > 2 {
            if contains(.anAng), s.hasSuffix("ang") { s.removeLast() }
            if contains(.enEng), s.hasSuffix("eng") { s.removeLast() }
            if contains(.inIng), s.hasSuffix("ing") { s.removeLast() }
        }
        return s
    }
}

/// Lookups over [MappedDictionary] the way PinyinDictionary.kt answers them.
public final class PinyinLexicon {
    public struct CacheCounts: Sendable {
        public let fit: Int
        public let exact: Int
        public let nineKey: Int
    }
    public let dictionary: MappedDictionary
    public let model: LanguageModel?
    public let fuzzy: FuzzyRules
    public let rawSyllables: Set<String>
    private let normalizedSyllables: Set<String>
    private let syllablePrefixes: Set<String>
    private let rawNames: [String]
    private let normalizedNames: [String]
    /// At most four dictionary spellings for each enabled fuzzy equivalence class.
    /// Built once per lexicon and never mutated after initialization.
    private let fuzzySpellingsByNormalized: [String: [String]]
    private let fuzzySyllableCodes: [String]
    private let normalizedIds: [Int]
    private let normalizedIndex: [String: Int]
    private let syllableIndex: [String: Int]
    private var fitCache: [String: [Bool]] = [:]
    private var exactCache: [String: [Bool]] = [:]
    private var nineKeyWordCache: [String: [(match: Match, byInitials: Bool)]] = [:]
    private var nineKeyVersion = -1
    private let cacheCountLock = NSLock()
    private var fitCacheCount = 0
    private var exactCacheCount = 0
    private var nineKeyCacheCount = 0

    /// Thread-safe counts for diagnostics; the cache dictionaries remain decoder-owner confined.
    public var cacheCounts: CacheCounts {
        cacheCountLock.lock()
        defer { cacheCountLock.unlock() }
        return CacheCounts(fit: fitCacheCount, exact: exactCacheCount, nineKey: nineKeyCacheCount)
    }

    private enum CacheKind {
        case fit, exact, nineKey
    }

    private func noteCacheInsertion(_ cache: CacheKind) {
        cacheCountLock.lock()
        switch cache {
        case .fit: fitCacheCount += 1
        case .exact: exactCacheCount += 1
        case .nineKey: nineKeyCacheCount += 1
        }
        cacheCountLock.unlock()
    }

    private func resetNineKeyCacheCount() {
        cacheCountLock.lock()
        nineKeyCacheCount = 0
        cacheCountLock.unlock()
    }

    /// What the user's picks changed: dictionary rows, and phrases the dictionary lacks.
    private struct Learned {
        var score: Float
        var uses: Int
    }

    private struct Built {
        let text: String
        let raw: [String]
        let initials: [UInt8]
        var score: Float
        var uses: Int
    }

    private var learnedRows: [Int: Learned] = [:]
    private var built: [Built] = []
    private var pairs: [String: [String: Int]] = [:]
    private var pairTotals: [String: Int] = [:]
    /// Every learned word's uses together: P(word) among the user's picks is uses / this.
    public private(set) var learnedUses = 0
    /// Changes with what was learned, so cached lookups start over.
    public private(set) var version = 0

    public init(dictionary: MappedDictionary, model: LanguageModel?, fuzzy: FuzzyRules = .all) {
        self.fuzzy = fuzzy
        self.dictionary = dictionary
        self.model = model.flatMap { $0.words == dictionary.words ? $0 : nil }
        let names = dictionary.syllableNames
        let folded = names.map(fuzzy.normalize)
        let spellingGroups = Dictionary(grouping: names, by: fuzzy.normalize)
        fuzzySpellingsByNormalized = spellingGroups.mapValues { Array(Set($0).sorted().prefix(4)) }
        fuzzySyllableCodes = Array(Set(names.map(NineKey.code))).sorted()
        var index: [String: Int] = [:]
        for name in folded where index[name] == nil { index[name] = index.count }
        var prefixes = Set<String>()
        for name in names + folded {
            for end in 1...name.count { prefixes.insert(String(name.prefix(end))) }
        }
        rawNames = names
        normalizedNames = folded
        normalizedIds = folded.map { index[$0]! }
        normalizedIndex = index
        syllableIndex = Dictionary(uniqueKeysWithValues: names.enumerated().map { ($1, $0) })
        rawSyllables = Set(names)
        normalizedSyllables = Set(folded)
        syllablePrefixes = prefixes
    }

    public func isSyllable(_ text: String) -> Bool { normalizedSyllables.contains(fuzzy.normalize(text)) }
    public func isSyllablePrefix(_ text: String) -> Bool { syllablePrefixes.contains(text) }

    public func matches(_ pieces: [LexiconPiece], limit: Int) -> [Match] { matchHits(pieces, limit: limit) }

    /// Applies [uses] picks of [text] spelled [raw]; a word the dictionary lacks is added.
    public func learn(_ text: String, _ raw: [String], uses: Int) {
        version += 1
        if raw.isEmpty || raw.count != text.count || raw.contains(where: { !isSyllable($0) }) { return }
        let key = raw.map { $0.utf8.first! }
        if let row = dictionary.rows(initials: key).first(where: { dictionary.text(at: $0) == text && dictionary.syllables(at: $0) == raw }) {
            let old = learnedRows[row]?.uses ?? 0
            learnedRows[row] = Learned(score: dictionary.score(at: row) + Self.learnBonus * log(1 + Float(uses)), uses: uses)
            learnedUses += uses - old
            return
        }
        // A phrase the user built gains from its second pick on: one accidental build must not
        // push a dictionary word with the same pinyin aside.
        let score = Self.newWordBase + Self.learnBonus * log(max(Float(uses), 1))
        let counted = max(uses - 1, 0)
        if let at = built.firstIndex(where: { $0.text == text && $0.raw == raw }) {
            learnedUses += counted - built[at].uses
            built[at].score = score
            built[at].uses = counted
        } else {
            learnedUses += counted
            built.append(Built(text: text, raw: raw, initials: key, score: score, uses: counted))
        }
    }

    public func learnPair(_ previous: String, _ next: String, uses: Int) {
        if previous.isEmpty || next.isEmpty { return }
        version += 1
        let old = pairs[previous]?[next] ?? 0
        pairs[previous, default: [:]][next] = uses
        pairTotals[previous, default: 0] += uses - old
    }

    public func pairUses(_ previous: String, _ next: String) -> Int { pairs[previous]?[next] ?? 0 }
    public func pairTotal(_ previous: String) -> Int { pairTotals[previous] ?? 0 }

    public func isLearned(_ text: String) -> Bool {
        built.contains { $0.text == text } || learnedRows.keys.contains { dictionary.text(at: $0) == text }
    }

    /// Undoes [learn] for one word, with what followed it.
    public func forget(_ text: String) {
        version += 1
        pairTotals[text] = nil
        pairs[text] = nil
        for previous in Array(pairs.keys) {
            if let uses = pairs[previous]?.removeValue(forKey: text) { pairTotals[previous, default: 0] -= uses }
        }
        for row in learnedRows.keys where dictionary.text(at: row) == text {
            learnedUses -= learnedRows[row]!.uses
            learnedRows[row] = nil
        }
        for item in built where item.text == text { learnedUses -= item.uses }
        built.removeAll { $0.text == text }
    }

    /// Whether some word's initials, the user's phrases among them, start with [key].
    public func hasInitials(prefix key: [UInt8]) -> Bool {
        dictionary.hasInitials(prefix: key) || built.contains { $0.initials.starts(with: key) }
    }

    /// The last word of [text], longest first, as context for what is typed next.
    public func contextBefore(_ text: String) -> SentenceDecoder.Context? {
        let characters = Array(text.suffix(Self.maxContextWord))
        if characters.count >= 2 {
            for length in stride(from: characters.count, through: 2, by: -1) {
                let tail = String(characters.suffix(length))
                if built.contains(where: { $0.text == tail }) { return SentenceDecoder.Context(text: tail, id: -1) }
                if let row = dictionary.rows(textPrefix: tail).first(where: { dictionary.text(at: $0) == tail }) {
                    return SentenceDecoder.Context(text: tail, id: dictionary.wordId(at: row))
                }
            }
        }
        guard let last = text.last else { return nil }
        let single = String(last)
        guard let row = dictionary.rows(textPrefix: single).first(where: { dictionary.text(at: $0) == single }) else { return nil }
        return SentenceDecoder.Context(text: single, id: dictionary.wordId(at: row))
    }

    /// The language model's id of [text] when it is one word of the dictionary, else -1.
    public func modelId(_ text: String) -> Int {
        if model == nil || text.isEmpty { return -1 }
        for row in dictionary.rows(textPrefix: text) {
            guard dictionary.text(at: row) == text else { break }
            let id = dictionary.wordId(at: row)
            if id >= 0 { return id }
        }
        return -1
    }

    /// Each word id's most used row, to read a word the model predicts.
    private lazy var rowByWordId: [Int32] = {
        var rows = [Int32](repeating: -1, count: dictionary.words)
        for row in 0..<dictionary.rows {
            let id = dictionary.wordId(at: row)
            guard id >= 0, id < rows.count else { continue }
            if rows[id] < 0 || dictionary.score(at: row) > dictionary.score(at: Int(rows[id])) { rows[id] = Int32(row) }
        }
        return rows
    }()

    /// Words likely to come next after the word [id] (or [text]), from the language model: 发货 →
    /// 时间, 好的 → 朋友. Only words of two or more Chinese characters in common use: the model was
    /// learned from the web, and its single characters and rare words (多少 → 马赫) are noise.
    public func nextWords(after text: String, id: Int, limit: Int) -> [Word] {
        guard let model else { return [] }
        let previous = id >= 0 ? id : modelId(text)
        if previous < 0 { return [] }
        var result: [Word] = []
        var seen = Set<String>()
        for (next, logP) in model.followers(previous, limit: limit * 4) {
            if logP < Self.minNextWordLogP { break }
            let row = rowByWordId[next]
            if row < 0 || model.unigram(next) < Self.minNextWordUnigram { continue }
            let found = dictionary.text(at: Int(row))
            guard found.count >= 2, found.unicodeScalars.allSatisfy({ (0x4E00...0x9FFF).contains($0.value) }), seen.insert(found).inserted else { continue }
            result.append(Word(text: found, syllables: dictionary.syllables(at: Int(row)), id: next, trade: dictionary.isTrade(at: Int(row)), everyday: dictionary.isEveryday(at: Int(row))))
            if result.count >= limit { break }
        }
        return result
    }

    /// Words that continue [text], best first, as (what is left to type, the word).
    public func continuations(_ text: String, limit: Int) -> [(String, Word)] {
        if text.isEmpty { return [] }
        var hits: [(Float, Int, Word)] = dictionary.rows(textPrefix: text).compactMap { row in
            let found = dictionary.text(at: row)
            if found.count <= text.count { return nil }
            return (score(row), row, Word(text: found, syllables: dictionary.syllables(at: row), id: dictionary.wordId(at: row), trade: dictionary.isTrade(at: row), everyday: dictionary.isEveryday(at: row)))
        }
        for item in built where item.text.count > text.count && item.text.hasPrefix(text) {
            hits.append((item.score, Int.max, Word(text: item.text, syllables: item.raw, id: -1, trade: false)))
        }
        hits.sort { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }
        var seen = Set<String>()
        var result: [(String, Word)] = []
        for (_, _, word) in hits {
            let suffix = String(word.text.dropFirst(text.count))
            if seen.insert(suffix).inserted { result.append((suffix, word)) }
            if result.count >= limit { break }
        }
        return result
    }

    private func score(_ row: Int) -> Float { learnedRows[row]?.score ?? dictionary.score(at: row) }

    /// Raw initials each piece may start with; only n = l can change a first letter.
    private func initialsKeys(_ pieces: [LexiconPiece]) -> [[UInt8]] {
        var keys: [[UInt8]] = [[]]
        for piece in pieces {
            let first = piece.text.utf8.first!
            let options: [UInt8] = piece.text.utf8.count > 1 && fuzzy.contains(.nL) && (first == 110 || first == 108) ? [110, 108] : [first]
            keys = keys.flatMap { key in options.map { key + [$0] } }
        }
        return keys
    }

    /// Which syllables fit [piece]; only a few hundred pieces exist, so each is worked out once.
    private func syllablesFitting(_ piece: LexiconPiece) -> [Bool] {
        let key = piece.isPrefix ? piece.text + "*" : piece.text
        if let known = fitCache[key] { return known }
        let normalized = fuzzy.normalize(piece.text)
        let wanted = normalizedIndex[normalized] ?? -1
        let fits: [Bool] = rawNames.indices.map { id in
            if !piece.isPrefix { return normalizedIds[id] == wanted }
            if piece.text.utf8.count == 1 { return rawNames[id].hasPrefix(piece.text) }
            return normalizedNames[id].hasPrefix(normalized) || rawNames[id].hasPrefix(piece.text)
        }
        fitCache[key] = fits
        noteCacheInsertion(.fit)
        return fits
    }

    /// Which syllables are spelled as [piece] was typed, not only alike under a fuzzy rule.
    private func syllablesAsTyped(_ piece: LexiconPiece) -> [Bool] {
        let key = piece.isPrefix ? piece.text + "*" : piece.text
        if let known = exactCache[key] { return known }
        // A whole syllable typed last is still a prefix (xin may grow into xing), but xin itself
        // is what was typed: xing words come after it.
        let whole = !piece.isPrefix || rawSyllables.contains(piece.text)
        let exact: [Bool] = rawNames.map { whole ? $0 == piece.text : $0.hasPrefix(piece.text) }
        exactCache[key] = exact
        noteCacheInsertion(.exact)
        return exact
    }

    private func matchHits(_ pieces: [LexiconPiece], limit: Int) -> [Match] {
        let wanted = pieces.map { normalizedIndex[fuzzy.normalize($0.text)] ?? -1 }
        let fits = pieces.map(syllablesFitting)
        let asTyped = fuzzy.isEmpty ? [] : pieces.map(syllablesAsTyped)
        func syllableIDs(_ hit: Int) -> [Int] {
            hit >= 0 ? dictionary.syllableIds(at: hit).map(Int.init) : built[-1 - hit].raw.map { syllableIndex[$0] ?? 0 }
        }
        func fuzzyMismatchCount(_ hit: Int) -> Int {
            guard !asTyped.isEmpty else { return 0 }
            let syllables = syllableIDs(hit)
            return pieces.indices.reduce(into: 0) { count, index in
                if index < syllables.count && !asTyped[index][syllables[index]] { count += 1 }
            }
        }
        var found: [Int] = []
        for key in initialsKeys(pieces) {
            for row in dictionary.rows(initials: key) {
                let ids = dictionary.syllableIds(at: row)
                var ok = true
                for i in pieces.indices where !fits[i][Int(ids[i])] { ok = false; break }
                if ok { found.append(row) }
            }
        }
        // Rows are found as themselves, built phrases as -1 - their index.
        for index in built.indices where built[index].raw.count == pieces.count {
            let ids = built[index].raw.map { syllableIndex[$0] ?? 0 }
            if pieces.indices.allSatisfy({ fits[$0][ids[$0]] }) { found.append(-1 - index) }
        }
        var fuzzyOrderData: [Int: (score: Float, mismatches: Int)] = [:]
        if asTyped.isEmpty {
            found.sort(by: isBetter)
        } else {
            // What was typed comes first: a word read only through a fuzzy rule (li for ni) counts
            // as much less used, so it follows the words spelled as typed unless far more common.
            func orderData(_ hit: Int) -> (score: Float, mismatches: Int) {
                let mismatches = fuzzyMismatchCount(hit)
                let base = hit >= 0 ? score(hit) : built[-1 - hit].score
                return (base - Self.fuzzyPenalty * Float(mismatches), mismatches)
            }
            fuzzyOrderData = Dictionary(found.map { ($0, orderData($0)) }, uniquingKeysWith: { a, _ in a })
            found.sort { a, b in
                let x = fuzzyOrderData[a]!.score, y = fuzzyOrderData[b]!.score
                return x != y ? x > y : isBetter(a, b)
            }
        }
        if pieces.contains(where: \.isPrefix) {
            let last = pieces.count - 1
            func exactLast(_ hit: Int) -> Bool {
                let id = hit >= 0 ? Int(dictionary.syllableIds(at: hit)[last]) : (syllableIndex[built[-1 - hit].raw[last]] ?? 0)
                return normalizedIds[id] == wanted[last]
            }
            found = found.filter(exactLast) + found.filter { !exactLast($0) }
        }
        guard !fuzzy.isEmpty, !asTyped.isEmpty, limit > 1, found.count > limit else {
            return found.prefix(limit).map(match)
        }
        let selected = Array(found.prefix(limit))
        guard let last = selected.last, fuzzyOrderData[last]!.mismatches == 0,
              selected.filter({ fuzzyOrderData[$0]!.mismatches == 0 }).count > 1,
              let overflowFuzzy = found.dropFirst(limit).first(where: { fuzzyOrderData[$0]!.mismatches > 0 }) else {
            return selected.map(match)
        }
        // Reserve one tail slot only when it currently holds an exact result. Keep the original
        // relative order and score of retained exact/fuzzy matches; only selection changes.
        var reserved = selected
        reserved.removeLast()
        reserved.append(overflowFuzzy)
        return reserved.map(match)
    }

    private func isBetter(_ a: Int, _ b: Int) -> Bool {
        func value(_ hit: Int) -> Float { hit >= 0 ? score(hit) : built[-1 - hit].score }
        func order(_ hit: Int) -> Int { hit >= 0 ? hit : Int.max / 2 - hit }
        let x = value(a), y = value(b)
        return x != y ? x > y : order(a) < order(b)
    }

    private func match(_ hit: Int) -> Match {
        if hit < 0 {
            let item = built[-1 - hit]
            return Match(word: Word(text: item.text, syllables: item.raw, id: -1, trade: false), score: item.score, learned: item.score - Self.newWordBase, uses: item.uses)
        }
        let base = dictionary.score(at: hit)
        let known = learnedRows[hit]
        return Match(
            word: Word(text: dictionary.text(at: hit), syllables: dictionary.syllables(at: hit), id: dictionary.wordId(at: hit), trade: dictionary.isTrade(at: hit), everyday: dictionary.isEveryday(at: hit)),
            score: known?.score ?? base,
            learned: (known?.score ?? base) - base,
            uses: known?.uses ?? 0
        )
    }

    // MARK: 9-key

    /// Hits for a 9-key code, best first: dictionary rows, and phrases the user built.
    private func codeHits(_ code: [UInt8], initials: Bool) -> [Int] {
        var hits = initials ? dictionary.rows(initialsCode: code) : dictionary.rows(code: code)
        let typed = String(decoding: code, as: UTF8.self)
        var moved = !learnedRows.isEmpty
        for index in built.indices {
            let raw = built[index].raw
            if initials ? raw.count < 2 : false { continue }
            if NineKey.code(initials ? raw.map { String($0.prefix(1)) }.joined() : raw.joined()) == typed {
                hits.append(-1 - index)
                moved = true
            }
        }
        if moved { hits.sort(by: isBetter) }
        return hits
    }

    private func rawSyllables(_ hit: Int) -> [String] { hit >= 0 ? dictionary.syllables(at: hit) : built[-1 - hit].raw }

    /// The best [limit] words whose 9-key code is [digits], then the best [limit] whose 简拼 is.
    func nineKeyWords(_ digits: String, limit: Int) -> [(match: Match, byInitials: Bool)] {
        if nineKeyVersion != version || nineKeyWordCache.count > Self.maxNineKeyCache {
            nineKeyWordCache.removeAll()
            resetNineKeyCacheCount()
            nineKeyVersion = version
        }
        let key = "\(digits)/\(limit)"
        if let known = nineKeyWordCache[key] { return known }
        let code = Array(digits.utf8)
        let full = codeHits(code, initials: false).prefix(limit).map { (match: match($0), byInitials: false) }
        let short = codeHits(code, initials: true).prefix(limit).map { (match: match($0), byInitials: true) }
        let found = full + short
        nineKeyWordCache[key] = found
        noteCacheInsertion(.nineKey)
        return found
    }

    /// Exact nine-key paths are returned unchanged. Fuzzy full-code hits may fill the same
    /// per-path allowance, reserving at most two slots when exact full-code hits fill it.
    /// The caller owns [budget] for one complete sentence decode; no state is shared here.
    @_spi(Testing) public func nineKeySentenceMatches(_ digits: String, limit: Int,
                                                      budget: NineKeyFuzzyQueryBudget) -> [NineKeySentenceMatch] {
        let exact = nineKeyWords(digits, limit: limit)
        let exactFull = exact.filter { !$0.byInitials }
        let exactInitials = exact.filter(\.byInitials)
        guard !fuzzy.isEmpty, budget.used < budget.limit, limit > 0 else {
            return (exactFull + exactInitials).enumerated().map {
                NineKeySentenceMatch(match: $0.element.match, consumedDigits: digits.utf8.count,
                                     source: $0.element.byInitials ? .exactInitials : .exactFull,
                                     stableOrder: $0.offset)
            }
        }

        let fuzzy = nineKeySentenceFuzzyHits(digits, budget: budget)
        var seenCandidates = Set(exact.map { NineKeySentenceIdentity($0.match.word) })
        let distinctFuzzy = fuzzy.filter { seenCandidates.insert(NineKeySentenceIdentity($0.word)).inserted }
        var selectedFull = exactFull
        var selectedFuzzy: [(match: Match, order: Int)] = []
        if exactFull.count >= limit {
            // A one-entry no-model shortlist must remain exact-first.
            let reserveLimit = limit > 1 ? 2 : 0
            let reserved = Array(distinctFuzzy.prefix(reserveLimit))
            if !reserved.isEmpty {
                selectedFull = Array(exactFull.prefix(limit - reserved.count))
                selectedFuzzy = reserved.enumerated().map { ($0.element, $0.offset) }
            }
        } else {
            let available = max(0, limit - exactFull.count)
            selectedFuzzy = Array(distinctFuzzy.prefix(available)).enumerated().map { ($0.element, $0.offset) }
        }

        var result: [NineKeySentenceMatch] = []
        result.reserveCapacity(selectedFull.count + selectedFuzzy.count + exactInitials.count)
        for item in selectedFull {
            result.append(NineKeySentenceMatch(match: item.match, consumedDigits: digits.utf8.count,
                                               source: .exactFull, stableOrder: result.count))
        }
        for item in selectedFuzzy {
            result.append(NineKeySentenceMatch(match: item.match, consumedDigits: digits.utf8.count,
                                               source: .fuzzy, stableOrder: result.count))
        }
        for item in exactInitials {
            result.append(NineKeySentenceMatch(match: item.match, consumedDigits: digits.utf8.count,
                                               source: .exactInitials, stableOrder: result.count))
        }
        return result
    }

    /// Full, completed-syllable fuzzy aliases only. Each call shares the enclosing decode's
    /// budget, so work cannot reset for every DP substring.
    private func nineKeySentenceFuzzyHits(_ digits: String, budget: NineKeyFuzzyQueryBudget) -> [Match] {
        guard !digits.isEmpty, !fuzzy.isEmpty, budget.used < budget.limit else { return [] }
        let typed = Array(digits)
        var parseStates = 0
        let maxParseStates = 192
        var signatures = Set<String>()
        var found: [Int] = []

        func query(_ codes: [String], _ spellings: [String]) {
            guard budget.used < budget.limit, codes.count == spellings.count else { return }
            let normalized = spellings.map(fuzzy.normalize)
            for index in spellings.indices {
                guard budget.used < budget.limit else { return }
                guard let aliases = fuzzySpellingsByNormalized[normalized[index]] else { continue }
                for alias in aliases where alias != spellings[index] {
                    guard budget.used < budget.limit else { return }
                    let aliasCode = NineKey.code(alias)
                    guard aliasCode != codes[index] else { continue }
                    var queryCodes = codes
                    queryCodes[index] = aliasCode
                    let key = queryCodes.joined() + "|" + spellings.joined(separator: ",")
                    guard signatures.insert(key).inserted else { continue }
                    // Consume immediately before the one extra dictionary index query.
                    guard budget.consume() else { return }
                    let queryCode = queryCodes.joined()
                    for hit in budget.codeHits(for: queryCode, lexicon: ObjectIdentifier(self), version: version,
                                               query: { codeHits(Array(queryCode.utf8), initials: false) }) {
                        let raw = rawSyllables(hit)
                        guard raw.count == spellings.count,
                              spellings.indices.allSatisfy({ fuzzy.normalize(raw[$0]) == normalized[$0] }) else { continue }
                        let mismatches = spellings.indices.filter { NineKey.code(raw[$0]) != NineKey.code(spellings[$0]) }
                        guard mismatches.count == 1, mismatches[0] == index else { continue }
                        found.append(hit)
                    }
                }
            }
        }

        func walk(_ at: Int, _ codes: [String], _ spellings: [String]) {
            guard budget.used < budget.limit, parseStates < maxParseStates else { return }
            parseStates += 1
            if at == typed.count {
                query(codes, spellings)
                return
            }
            let longest = min(Self.maxCodeLength, typed.count - at)
            for length in stride(from: longest, through: 1, by: -1) {
                let code = String(typed[at..<(at + length)])
                guard let names = syllablesByCode[code] else { continue }
                for name in names {
                    walk(at + length, codes + [code], spellings + [name])
                    if budget.used >= budget.limit || parseStates >= maxParseStates { return }
                }
            }
        }

        walk(0, [], [])
        var seen = Set<NineKeySentenceIdentity>()
        let unique = found.filter { seen.insert(NineKeySentenceIdentity(match($0).word)).inserted }
        return unique.enumerated().sorted { left, right in
            if isBetter(left.element, right.element) { return true }
            if isBetter(right.element, left.element) { return false }
            return left.offset < right.offset
        }.map { match($0.element) }
    }

    /// Words for 9-key input: [locked] syllables picked from the spelling list, then [digits]
    /// (2–9). [boundaries] are digit offsets of typed separators, where a word must split. Best
    /// first: words using every digit, the last syllable maybe still being typed, then 简拼, then
    /// words using a leading part of the digits. [digits] on each is how many it uses.
    func nineKeyMatches(locked: [String], digits: String, boundaries: Set<Int>) -> [(word: Word, digits: Int)] {
        let lockedCode = NineKey.code(locked.joined())
        let lockedNormalized = locked.map(fuzzy.normalize)
        let typed = Array(digits)
        var seen = Set<String>()
        var result: [(word: Word, digits: Int)] = []

        // This budget is local to this one nineKeyMatches call, not the full key request.
        // Complete T9 code positions are expanded only; an unfinished syllable is never aliased.
        let typedCodeLength = lockedCode.utf8.count + typed.count
        let fuzzyQueryLimit = min(32, 3 * max(1, typedCodeLength))
        var fuzzyQueryCount = 0
        var fuzzyParseStates = 0
        var fuzzyCompletionStates = 0
        let maxFuzzyParseStates = 192
        let maxFuzzyCompletionStates = 96
        var fuzzyQuerySignatures = Set<String>()

        func fuzzyHits(for digitPrefix: [Character], used: Int, allowCompletion: Bool) -> [Int] {
            guard !fuzzy.isEmpty, fuzzyQueryCount < fuzzyQueryLimit,
                  !locked.isEmpty || !digitPrefix.isEmpty else { return [] }
            guard locked.allSatisfy({ rawSyllables.contains($0) }) else { return [] }

            var found: [Int] = []
            let original = locked + []
            let lockedCodes = locked.map(NineKey.code)

            func query(_ expectedDigits: [String], _ expectedSpellings: [String],
                       completedTailCode: String? = nil) {
                guard fuzzyQueryCount < fuzzyQueryLimit,
                      expectedDigits.count == expectedSpellings.count else { return }
                let expectedNormalized = expectedSpellings.map(fuzzy.normalize)
                let spellings = original + expectedSpellings
                let baseCodes = lockedCodes + expectedDigits
                guard spellings.count == baseCodes.count else { return }
                for index in spellings.indices {
                    guard fuzzyQueryCount < fuzzyQueryLimit else { return }
                    let normalized = fuzzy.normalize(spellings[index])
                    guard let aliases = fuzzySpellingsByNormalized[normalized], aliases.count > 1 else { continue }
                    for alias in aliases where alias != spellings[index] {
                        guard fuzzyQueryCount < fuzzyQueryLimit else { return }
                        let aliasCode = NineKey.code(alias)
                        guard aliasCode != baseCodes[index] else { continue }
                        var queryCodes = baseCodes
                        queryCodes[index] = aliasCode
                        if let completedTailCode { queryCodes.append(completedTailCode) }
                        let queryCode = queryCodes.joined()
                        let originalCode = lockedCode + String(digitPrefix)
                        let signature = queryCode + "|" + spellings.joined(separator: ",") + "|" + (completedTailCode ?? "")
                        guard queryCode != originalCode, fuzzyQuerySignatures.insert(signature).inserted else { continue }
                        fuzzyQueryCount += 1
                        let expectedCount = spellings.count
                        for hit in codeHits(Array(queryCode.utf8), initials: false) {
                            let raw = rawSyllables(hit)
                            let requiredCount = expectedCount + (completedTailCode == nil ? 0 : 1)
                            guard raw.count == requiredCount, fits(raw, used) else { continue }
                            guard spellings.indices.allSatisfy({ fuzzy.normalize(raw[$0]) == expectedNormalizedOrLocked($0, expectedNormalized) }) else { continue }
                            if let completedTailCode {
                                let tail = raw[expectedCount]
                                guard NineKey.code(tail) == completedTailCode else { continue }
                            }
                            let mismatches = spellings.indices.filter { NineKey.code(raw[$0]) != NineKey.code(spellings[$0]) }
                            guard mismatches.count == 1, mismatches[0] == index else { continue }
                            found.append(hit)
                        }
                    }
                }
            }

            func walk(_ at: Int, _ codes: [String], _ spellings: [String]) {
                guard fuzzyQueryCount < fuzzyQueryLimit, fuzzyParseStates < maxFuzzyParseStates else { return }
                fuzzyParseStates += 1
                if at == digitPrefix.count {
                    query(codes, spellings)
                    return
                }

                let remaining = digitPrefix.count - at
                let longest = min(Self.maxCodeLength, remaining)
                if longest > 0 {
                    for length in stride(from: longest, through: 1, by: -1) {
                        let code = String(digitPrefix[at..<(at + length)])
                        guard let names = syllablesByCode[code] else { continue }
                        for name in names {
                            walk(at + length, codes + [code], spellings + [name])
                            if fuzzyQueryCount >= fuzzyQueryLimit || fuzzyParseStates >= maxFuzzyParseStates { return }
                        }
                    }
                }

                guard allowCompletion, at < digitPrefix.count,
                      fuzzyQueryCount < fuzzyQueryLimit else { return }
                let tail = String(digitPrefix[at...])
                for code in fuzzySyllableCodes where code.utf8.count > tail.utf8.count && code.hasPrefix(tail) {
                    guard fuzzyQueryCount < fuzzyQueryLimit, fuzzyCompletionStates < maxFuzzyCompletionStates else { return }
                    fuzzyCompletionStates += 1
                    query(codes, spellings, completedTailCode: code)
                    if fuzzyQueryCount >= fuzzyQueryLimit { return }
                }
            }

            walk(0, [], [])
            return found
        }

        func expectedNormalizedOrLocked(_ index: Int, _ numeric: [String]) -> String {
            index < lockedNormalized.count ? lockedNormalized[index] : numeric[index - lockedNormalized.count]
        }

        func fits(_ raw: [String], _ used: Int) -> Bool {
            if raw.count <= locked.count && used > 0 { return false }
            for (index, syllable) in lockedNormalized.enumerated() where index >= raw.count || fuzzy.normalize(raw[index]) != syllable { return false }
            if boundaries.isEmpty { return true }
            var ends = Set<Int>()
            var at = -lockedCode.utf8.count
            for syllable in raw {
                at += syllable.utf8.count
                if at > 0 { ends.insert(at) }
            }
            return !boundaries.contains { $0 >= 1 && $0 < used && !ends.contains($0) }
        }

        func take(_ hits: [Int], _ used: Int, _ limit: Int) {
            var added = 0
            for hit in hits {
                if added >= limit { break }
                let found = match(hit).word
                if seen.insert(found.text).inserted {
                    result.append((found, used))
                    added += 1
                }
            }
        }

        /// Keep exact hits first. When they alone fill this phase's cap, reserve at most two
        /// remaining slots for distinct fuzzy hits; otherwise preserve the original merge path.
        func takeExactFirst(_ exact: [Int], _ fuzzyHits: [Int], _ used: Int, _ limit: Int) {
            guard !fuzzyHits.isEmpty, !fuzzy.isEmpty, limit > 0 else {
                take(exact, used, limit)
                return
            }
            var exactTopTexts = Set<String>()
            for hit in exact {
                let text = match(hit).word.text
                if !seen.contains(text) { exactTopTexts.insert(text) }
                if exactTopTexts.count >= limit { break }
            }
            guard exactTopTexts.count >= limit else {
                take(exact + fuzzyHits, used, limit)
                return
            }

            var reserved: [Int] = []
            var reservedTexts = Set<String>()
            for hit in fuzzyHits {
                let text = match(hit).word.text
                guard !seen.contains(text), !exactTopTexts.contains(text), reservedTexts.insert(text).inserted else { continue }
                reserved.append(hit)
                if reserved.count == 2 { break }
            }
            guard !reserved.isEmpty else {
                take(exact, used, limit)
                return
            }
            take(exact, used, limit - reserved.count)
            take(reserved, used, reserved.count)
        }

        // Every digit used. When that only spells single characters (64 → 你, 米…), 简拼 words
        // (64 → 你好) come after the first few rather than after all of them.
        let whole = codeHits(Array((lockedCode + digits).utf8), initials: false).filter { fits(rawSyllables($0), typed.count) }
        let fuzzyWhole = fuzzyHits(for: typed, used: typed.count, allowCompletion: false)
        let singlesOnly = locked.isEmpty && !whole.isEmpty && whole.allSatisfy { rawSyllables($0).count == 1 }
        let short = locked.isEmpty && typed.count >= 2 ? codeHits(Array(digits.utf8), initials: true) : []
        if singlesOnly && typed.count >= 2 {
            // The first few, and the top character of every syllable the digits spell (586 → 落,
            // 论, 军, 困, 括), so a less used syllable is not pushed behind the 简拼 words. Then the
            // other characters and the 简拼 words by how often they are used, 简拼 counting a little
            // less: 54 lists 及 and 机 before 机构.
            var spelled = Set<String>()
            var isHead = Set<Int>()
            for (i, hit) in whole.enumerated() where spelled.insert(rawSyllables(hit)[0]).inserted || i < Self.singlesBeforeInitials {
                isHead.insert(hit)
            }
            take(whole.filter { isHead.contains($0) }, typed.count, isHead.count)
            let shortcuts = Array(short.lazy.filter { self.rawSyllables($0).count == typed.count }.prefix(Self.initialsLimit))
            var next = 0
            for single in whole where !isHead.contains(single) {
                while next < shortcuts.count && score(shortcuts[next]) - Self.initialsPenalty > score(single) {
                    take([shortcuts[next]], typed.count, 1)
                    next += 1
                }
                take([single], typed.count, 1)
            }
            take(Array(shortcuts[next...]), typed.count, Self.initialsLimit)
        }
        takeExactFirst(whole, fuzzyWhole, typed.count, Self.fullLimit)
        // Then every other character, however many share the digits (5426: jian, lian, jiao…).
        take(whole.filter { rawSyllables($0).count == 1 }, typed.count, whole.count)
        // The last syllable still being typed: complete it from every syllable code it starts.
        var growing: [Int] = []
        if typed.count >= 1 {
            for split in stride(from: typed.count - 1, through: max(0, typed.count - Self.maxCodeLength + 1), by: -1) {
                let tail = String(typed[split...])
                let head = lockedCode + String(typed[..<split])
                for code in syllablesByCode.keys where code.utf8.count > tail.utf8.count && code.hasPrefix(tail) {
                    for hit in codeHits(Array((head + code).utf8), initials: false) {
                        let raw = rawSyllables(hit)
                        if NineKey.code(raw.last!) == code && fits(raw, typed.count) { growing.append(hit) }
                    }
                }
            }
        }
        let fuzzyGrowing = fuzzyHits(for: typed, used: typed.count, allowCompletion: true)
        takeExactFirst(growing.sorted(by: isBetter), fuzzyGrowing, typed.count, Self.fullLimit)
        take(short, typed.count, Self.initialsLimit)
        // A leading part of the digits; the rest stays for the next pick.
        if typed.count >= 2 {
            for used in stride(from: typed.count - 1, through: 1, by: -1) {
                let prefix = Array(typed[..<used])
                let hits = codeHits(Array((lockedCode + String(prefix)).utf8), initials: false).filter { fits(rawSyllables($0), used) }
                let fuzzyPartial = fuzzyHits(for: prefix, used: used, allowCompletion: false)
                takeExactFirst(hits, fuzzyPartial, used, used <= Self.maxCodeLength ? Self.singleLimit : Self.partialLimit)
            }
        }
        // Everything locked and nothing typed after it.
        if typed.isEmpty && !locked.isEmpty {
            let hits = codeHits(Array(lockedCode.utf8), initials: false).filter { rawSyllables($0).count == locked.count && fits(rawSyllables($0), 0) }
            take(hits, 0, Self.fullLimit)
        }
        return result
    }

    /// Syllables a run of digits can start with, longest and most used first, then its letters.
    func nineKeySpellings(_ digits: String) -> [String] {
        if digits.isEmpty { return [] }
        let typed = Array(digits)
        var result: [String] = []
        for length in stride(from: min(Self.maxCodeLength, typed.count), through: 1, by: -1) {
            result += syllablesByCode[String(typed[..<length])] ?? []
        }
        for letter in NineKey.letters(of: typed[0]) where !result.contains(letter) { result.append(letter) }
        return result
    }

    /// The likeliest pinyin for [digits], for showing what is being typed (ni'hao for 64426).
    func nineKeySpell(_ digits: String) -> [String] {
        let typed = Array(digits)
        var result: [String] = []
        var at = 0
        while at < typed.count, let spelling = nineKeySpellings(String(typed[at...])).first {
            result.append(spelling)
            at += spelling.utf8.count
        }
        return result
    }

    /// Code → syllables with it, most used first, by the best single character of each.
    private lazy var syllablesByCode: [String: [String]] = {
        var best: [String: Float] = [:]
        for initial in Set(rawNames.compactMap(\.utf8.first)) {
            for row in dictionary.rows(initials: [initial]) {
                let name = rawNames[Int(dictionary.syllableIds(at: row)[0])]
                if best[name] == nil { best[name] = dictionary.score(at: row) }
            }
        }
        return Dictionary(grouping: best.keys, by: NineKey.code).mapValues { names in
            names.sorted { best[$0]! != best[$1]! ? best[$0]! > best[$1]! : $0 < $1 }
        }
    }()

    private static let maxNineKeyCache = 3000
    private static let fullLimit = 30
    private static let initialsLimit = 10
    /// How much less a 简拼 word counts than a character spelled in full (ln 4: a quarter).
    private static let initialsPenalty = Float(log(4.0))
    private static let singlesBeforeInitials = 6
    private static let partialLimit = 8
    private static let singleLimit = 40
    private static let maxCodeLength = 6

    /// How much less a word read only through a fuzzy rule counts, per syllable (ln 200).
    static let fuzzyPenalty = Float(log(200.0))
    /// A predicted next word under this is a guess no better than chance (ln 1/400).
    private static let minNextWordLogP = Float(log(1.0 / 400))
    private static let minNextWordUnigram: Float = -11
    private static let learnBonus: Float = 4
    private static let maxContextWord = 6
    private static let newWordBase: Float = log(20000)
}

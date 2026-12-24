import Foundation

// Word has only immutable String, [String], Int and Bool fields.
extension Word: @unchecked Sendable {}

/// Scores whole-input readings: ln P of each as a clause, or nil to leave them as decoded.
public protocol SentenceScorer: AnyObject {
    func score(_ texts: [String]) -> [Float]?
}

/// Optional capability used by the serial model owner. Legacy injected scorers remain valid.
public protocol CancellableSentenceScorer: SentenceScorer {
    func score(_ texts: [String], isCancelled: () -> Bool) -> [Float]?
}

/// Turns typed pinyin into candidates: a port of PinyinEngine.kt.
public final class PinyinEngine {
    public static let alternativesLimit = 20
    public static let englishId = -2

    public struct Candidate: Sendable, Equatable {
        public let text: String
        public let consumed: Int
        public let syllables: [String]
        public let parts: [Word]?
        public let spelling: String?
        public let id: Int

        @_spi(Testing) public init(text: String, consumed: Int, syllables: [String], parts: [Word]?, spelling: String?, id: Int) {
            self.text = text
            self.consumed = consumed
            self.syllables = syllables
            self.parts = parts
            self.spelling = spelling
            self.id = id
        }

        public static func == (lhs: Self, rhs: Self) -> Bool {
            guard lhs.text == rhs.text, lhs.consumed == rhs.consumed, lhs.syllables == rhs.syllables,
                  lhs.spelling == rhs.spelling, lhs.id == rhs.id else { return false }
            switch (lhs.parts, rhs.parts) {
            case (nil, nil): return true
            case let (a?, b?):
                return a.elementsEqual(b) {
                    $0.text == $1.text && $0.syllables == $1.syllables && $0.id == $1.id && $0.trade == $1.trade
                }
            default: return false
            }
        }
    }

    struct Syllable {
        let text: String
        let end: Int
    }

    private enum C {
        static let maxSyllableLength = 6
        static let maxInitialsLength = 6
        static let initialWordsLimit = 6
        static let minBeforeInitials = 3
        static let maxBeforeInitials = 5
        static let minLettersNearTop = 3
        static let everydayInitialsAt = 4
        static let maxCandidates = 80
        static let fullMatchLimit = 30
        static let partialMatchLimit = 8
        static let singleSyllableLimit = 40
        static let maxSentences = 6
        /// With a [scorer], the decoder's best this many readings are scored and reordered by
        /// -cost + rerankModelWeight × ln P + rerankCharBonus × characters, as on Android.
        static let rerankReadings = 8
        static let rerankModelWeight: Float = 0.5
        static let rerankCharBonus: Float = 3
        /// Other ways to split the input: only for inputs this short, at most this many splits,
        /// their best words, placed after the first few candidates.
        static let maxSplitLetters = 8
        static let maxSplits = 4
        static let wordsPerSplit = 2
        static let otherSplitsAt = 3
        /// Common words only (ln of a dictionary weight): 余额 and 西安, not 积案 or 堤岸. A word the
        /// user has picked gains from learning and can pass.
        static let minSplitWordScore = Float(log(20000.0))
    }

    private let lexicon: PinyinLexicon
    private let decoder: SentenceDecoder
    /// AI 整句排序: reorders the readings of the whole input when set.
    public var scorer: SentenceScorer?
    /// Asked just before [scorer] runs: false skips it for this input (typing has moved on, or the
    /// keyboard is waiting to commit), so the slow model never holds up typing.
    public var mayScore: () -> Bool = { true }

    public init(lexicon: PinyinLexicon) {
        self.lexicon = lexicon
        decoder = SentenceDecoder(lexicon: lexicon)
    }

    struct PreparedCandidates {
        let base: [Candidate]
        let whole: Bool
        let rerank: RerankInput?
    }

    struct RerankInput: Sendable {
        let hypotheses: [Hypothesis]
        let assembly: Assembly
    }

    struct Hypothesis: Sendable {
        let candidate: Candidate
        let cost: Float
    }

    struct Assembly: Sendable {
        let length: Int
        let typed: String
        let words: [Candidate]
        let initials: [InitialCandidate]
        let otherSplits: [Candidate]
        let whole: Bool
        let hasLanguageModel: Bool
    }

    struct InitialCandidate: Sendable {
        let candidate: Candidate
        let cost: Float
        let everyday: Bool
    }

    public func candidates(_ input: String, before: SentenceDecoder.Context? = nil, taps: SentenceDecoder.Taps? = nil,
                           phasePerformance: RerankPerformance? = nil) -> [Candidate] {
        let prepared = prepareCandidates(input, before: before, taps: taps, allowsRerank: scorer != nil,
                                         phasePerformance: phasePerformance)
        guard let work = prepared.rerank, mayScore(), let scores = scorer?.score(work.hypotheses.map(\.candidate.text)) else {
            return prepared.base
        }
        return Self.rebuildCandidates(work, scores: scores) ?? prepared.base
    }

    func prepareCandidates(_ input: String, before: SentenceDecoder.Context?, taps: SentenceDecoder.Taps?, allowsRerank: Bool,
                           phasePerformance: RerankPerformance? = nil) -> PreparedCandidates {
        let wordsStarted = phasePerformance.map { _ in RerankPerformance.now() }
        let words = wordCandidates(input)
        if let phasePerformance, let wordsStarted { phasePerformance.recordDecodePhase(.fullWordCandidates, from: wordsStarted) }
        let hasModel = lexicon.model != nil
        let rerank = allowsRerank && hasModel
        let limit = hasModel ? (rerank ? C.rerankReadings : C.maxSentences) : 1
        let length = input.utf8.count
        let decodeStarted = phasePerformance.map { _ in RerankPerformance.now() }
        let sentences = decoder.decode(input, before: before, limit: limit, taps: taps)
        if let phasePerformance, let decodeStarted { phasePerformance.recordDecodePhase(.fullSentenceDecode, from: decodeStarted) }
        let hypotheses = sentences.map { Hypothesis(candidate: Self.wholeInput($0, length), cost: $0.cost) }
        let wholeStarted = phasePerformance.map { _ in RerankPerformance.now() }
        let whole = Self.isWholePinyin(input, lexicon)
        if let phasePerformance, let wholeStarted { phasePerformance.recordDecodePhase(.fullIsWholePinyin, from: wholeStarted) }
        let typed = input.replacingOccurrences(of: "'", with: "")
        let initialsStarted = phasePerformance.map { _ in RerankPerformance.now() }
        let initials = initialCandidates(input, before: before)
        if let phasePerformance, let initialsStarted { phasePerformance.recordDecodePhase(.fullInitialCandidates, from: initialsStarted) }
        let splitsStarted = phasePerformance.map { _ in RerankPerformance.now() }
        let otherSplits = otherSplitCandidates(input)
        if let phasePerformance, let splitsStarted { phasePerformance.recordDecodePhase(.fullOtherSplitCandidates, from: splitsStarted) }
        let assembly = Assembly(
            length: length, typed: typed, words: words,
            initials: initials, otherSplits: otherSplits,
            whole: whole, hasLanguageModel: hasModel
        )
        let baseSentences = hypotheses.prefix(C.maxSentences).map(\.candidate)
        let assembleStarted = phasePerformance.map { _ in RerankPerformance.now() }
        let base = Self.assemble(baseSentences, using: assembly)
        if let phasePerformance, let assembleStarted { phasePerformance.recordDecodePhase(.fullAssemble, from: assembleStarted) }
        return PreparedCandidates(
            base: base,
            whole: whole, rerank: rerank && hypotheses.count > 1 ? RerankInput(hypotheses: hypotheses, assembly: assembly) : nil
        )
    }

    static func rebuildCandidates(_ input: RerankInput, scores: [Float]) -> [Candidate]? {
        let hypotheses = input.hypotheses
        guard let ordered = orderHypotheses(costs: hypotheses.map { $0.cost },
                                            lengths: hypotheses.map { $0.candidate.text.count }, scores: scores) else { return nil }
        return assemble(ordered.prefix(C.maxSentences).map { hypotheses[$0].candidate }, using: input.assembly)
    }

    @_spi(Testing) public static func orderHypotheses(costs: [Float], lengths: [Int], scores: [Float]) -> [Int]? {
        guard scores.count == costs.count, lengths.count == costs.count, scores.allSatisfy({ $0.isFinite }) else { return nil }
        let value = costs.indices.map { i in
            -costs[i] + C.rerankModelWeight * scores[i] + C.rerankCharBonus * Float(lengths[i])
        }
        guard value.allSatisfy({ $0.isFinite }) else { return nil }
        return costs.indices.sorted { value[$0] > value[$1] }
    }

    private static func assemble(_ sentences: [Candidate], using assembly: Assembly) -> [Candidate] {
        var ranked = assembly.words
        if let first = sentences.first {
            let corrected = first.spelling?.replacingOccurrences(of: " ", with: "") != assembly.typed
            if (first.parts?.count ?? 0) >= 2 || corrected || assembly.hasLanguageModel {
                ranked = withSentences(sentences, ranked, assembly.length)
            }
        }
        ranked = withInitialWords(ranked, assembly: assembly)
        var seen = Set(ranked.map(\.text))
        let added = assembly.otherSplits.filter { seen.insert($0.text).inserted }
        if added.isEmpty { return ranked }
        let at = min(C.otherSplitsAt, ranked.count)
        return Array(ranked[..<at]) + added + Array(ranked[at...])
    }

    /// [composing] read as 9-key: as a whole sentence first, when nothing is locked or separated,
    /// then as words.
    public func nineKeyCandidates(_ composing: String, before: SentenceDecoder.Context? = nil,
                                 phasePerformance: RerankPerformance? = nil) -> [Candidate] {
        let parseStarted = phasePerformance.map { _ in RerankPerformance.now() }
        let parsed = NineKey.Parsed(composing)
        if let phasePerformance, let parseStarted { phasePerformance.recordDecodePhase(.nineKeyParse, from: parseStarted) }
        let wordsStarted = phasePerformance.map { _ in RerankPerformance.now() }
        let words = lexicon.nineKeyMatches(locked: parsed.locked, digits: parsed.digits, boundaries: parsed.boundaries).map { match in
            Candidate(text: match.word.text, consumed: NineKey.consumed(composing, parsed, digits: match.digits), syllables: match.word.syllables, parts: nil, spelling: nil, id: match.word.id)
        }
        if let phasePerformance, let wordsStarted { phasePerformance.recordDecodePhase(.nineKeyWordCandidates, from: wordsStarted) }
        if !parsed.locked.isEmpty || !parsed.boundaries.isEmpty { return words }
        let limit = lexicon.model == nil ? 1 : C.maxSentences
        let decodeStarted = phasePerformance.map { _ in RerankPerformance.now() }
        let sentences = decoder.decodeNineKey(parsed.digits, before: before, limit: limit)
        if let phasePerformance, let decodeStarted { phasePerformance.recordDecodePhase(.nineKeySentenceDecode, from: decodeStarted) }
        if sentences.isEmpty { return words }
        let assembleStarted = phasePerformance.map { _ in RerankPerformance.now() }
        let result = Self.withSentences(sentences.map { Self.wholeInput($0, composing.utf8.count) }, words, composing.utf8.count)
        if let phasePerformance, let assembleStarted { phasePerformance.recordDecodePhase(.nineKeyAssemble, from: assembleStarted) }
        return result
    }

    /// Other words that read like [part] of a sentence, best first, to swap it for.
    public func alternatives(_ part: Word) -> [Word] {
        lexicon.matches(part.syllables.map { LexiconPiece($0, isPrefix: false) }, limit: Self.alternativesLimit)
            .map(\.word).filter { $0.text != part.text }
    }

    /// [sentence] with its part at [index] replaced by [word]; picking it learns that word.
    public func withPart(_ sentence: Candidate, _ index: Int, _ word: Word) -> Candidate {
        var parts = sentence.parts ?? []
        parts[index] = word
        return Candidate(text: parts.map(\.text).joined(), consumed: sentence.consumed, syllables: parts.flatMap(\.syllables), parts: parts, spelling: sentence.spelling, id: sentence.id)
    }

    static func wholeInput(_ sentence: SentenceDecoder.Sentence, _ length: Int) -> Candidate {
        Candidate(text: sentence.text, consumed: length, syllables: sentence.parts.flatMap(\.syllables), parts: sentence.parts, spelling: sentence.spelling, id: -1)
    }

    private static func withSentences(_ sentences: [Candidate], _ words: [Candidate], _ length: Int) -> [Candidate] {
        let best = sentences[0]
        let top = words.first
        let listed = top != nil && top!.text == best.text && top!.consumed >= length ? words : [best] + words.filter { $0.text != best.text }
        let others = sentences.dropFirst().filter { other in (other.parts?.count ?? 0) >= 2 && !listed.contains { $0.text == other.text } }
        if others.isEmpty { return listed }
        let at = listed.firstIndex { $0.consumed < length } ?? listed.count
        return Array(listed[0..<at]) + others + Array(listed[at...])
    }

    private func initialCandidates(_ input: String, before: SentenceDecoder.Context?) -> [InitialCandidate] {
        let length = input.utf8.count
        guard (2...C.maxInitialsLength).contains(length), !input.contains("'") else { return [] }
        let pieces = input.map { LexiconPiece(String($0), isPrefix: true) }
        return lexicon.matches(pieces, limit: C.initialWordsLimit).map { match in
            let word = match.word
            return InitialCandidate(
                candidate: Candidate(text: word.text, consumed: length, syllables: word.syllables, parts: nil, spelling: nil, id: word.id),
                cost: decoder.wordCost(match, after: before),
                everyday: word.everyday
            )
        }
    }

    private static func withInitialWords(_ words: [Candidate], assembly: Assembly) -> [Candidate] {
        let length = assembly.length
        let entries = assembly.initials.filter { entry in !words.contains { $0.text == entry.candidate.text } }
            .sorted { $0.cost < $1.cost }
        var added = entries.map(\.candidate)
        if added.isEmpty { return words }
        if assembly.whole {
            var words = words
            // wa is 哇 but also 晚安: the best everyday word comes after the first few characters,
            // not after all of them.
            if length == 2, words.count > C.everydayInitialsAt, let everyday = entries.firstIndex(where: \.everyday) {
                words.insert(added.remove(at: everyday), at: C.everydayInitialsAt)
            }
            let at = words.firstIndex { $0.consumed < length } ?? words.count
            return Array(words[0..<at]) + added + Array(words[at...])
        }
        let lastWord = words.lastIndex { $0.consumed >= length && $0.text.count > 1 } ?? -1
        let at = min(max(C.minBeforeInitials, min(C.maxBeforeInitials, lastWord + 1)), words.count)
        if length < C.minLettersNearTop || at < 1 || !assembly.hasLanguageModel {
            return Array(words[0..<at]) + added + Array(words[at...])
        }
        return [words[0], added[0]] + Array(words[1..<at]) + Array(added.dropFirst()) + Array(words[at...])
    }

    static func isWholePinyin(_ input: String, _ lexicon: PinyinLexicon) -> Bool {
        let letters = Array(input.utf8)
        var reachable = [Bool](repeating: false, count: letters.count + 1)
        reachable[0] = true
        for start in letters.indices where reachable[start] {
            let last = min(start + C.maxSyllableLength, letters.count)
            if start + 1 > last { continue }
            for end in (start + 1)...last where lexicon.isSyllable(String(decoding: letters[start..<end], as: UTF8.self)) {
                reachable[end] = true
            }
        }
        return reachable[letters.count]
    }

    /// yue reads as 月 but also as yu e, 余额; xian also as xi an, 西安. A short input that splits
    /// into whole syllables another way gets that reading's best words a few places down, where
    /// they are on the first screen without moving what was first.
    private func otherSplitCandidates(_ input: String) -> [Candidate] {
        let letters = Array(input.utf8)
        guard letters.count >= 3, letters.count <= C.maxSplitLetters, letters.allSatisfy({ $0 >= 97 && $0 <= 122 }) else { return [] }
        let usual = segment(input).map(\.text)
        var splits: [[String]] = []
        var path: [String] = []
        func search(_ position: Int) {
            if splits.count >= C.maxSplits { return }
            if position == letters.count {
                if path.count >= 2 && path != usual { splits.append(path) }
                return
            }
            for end in (position + 1)...min(position + C.maxSyllableLength, letters.count) {
                let piece = String(decoding: letters[position..<end], as: UTF8.self)
                if lexicon.isSyllable(piece) {
                    path.append(piece)
                    search(end)
                    path.removeLast()
                }
            }
        }
        search(0)
        var added: [Candidate] = []
        for split in splits {
            for match in lexicon.matches(split.map { LexiconPiece($0, isPrefix: false) }, limit: C.wordsPerSplit)
            where match.score >= C.minSplitWordScore {
                added.append(Candidate(text: match.word.text, consumed: letters.count, syllables: match.word.syllables, parts: nil, spelling: nil, id: match.word.id))
            }
        }
        return added
    }

    private func wordCandidates(_ input: String) -> [Candidate] {
        let syllables = segment(input)
        if syllables.isEmpty { return [] }
        let letters = Array(input.utf8)
        var seen = Set<String>()
        var result: [Candidate] = []
        for count in stride(from: syllables.count, through: 1, by: -1) {
            let limit = count == syllables.count ? C.fullMatchLimit : (count == 1 ? C.singleSyllableLimit : C.partialMatchLimit)
            let found = lexicon.matches(piecesFor(syllables, count), limit: limit)
            var consumed = syllables[count - 1].end
            if consumed < letters.count && letters[consumed] == 39 { consumed += 1 }
            for match in found {
                if seen.insert(match.word.text).inserted {
                    result.append(Candidate(text: match.word.text, consumed: consumed, syllables: match.word.syllables, parts: nil, spelling: nil, id: match.word.id))
                }
                if result.count >= C.maxCandidates { return result }
            }
        }
        return result
    }

    private func piecesFor(_ syllables: [Syllable], _ count: Int) -> [LexiconPiece] {
        (0..<count).map { i in
            let text = syllables[i].text
            let complete = text.utf8.count >= 2 && lexicon.isSyllable(text)
            return LexiconPiece(text, isPrefix: !complete || i == syllables.count - 1)
        }
    }

    func segment(_ input: String) -> [Syllable] {
        let letters = Array(input.utf8)
        var result: [Syllable] = []
        var start = 0
        while start < letters.count {
            if letters[start] == 39 { start += 1; continue }
            var end = start
            while end < letters.count && letters[end] != 39 { end += 1 }
            let chunk = segmentChunk(letters, start, end)
            result += chunk
            if chunk.last?.end != end { break }
            start = end
        }
        return result
    }

    private func segmentChunk(_ letters: [UInt8], _ start: Int, _ end: Int) -> [Syllable] {
        var best: [Syllable] = []
        var deadEnds = Set<Int>()
        var path: [Syllable] = []
        func search(_ position: Int) -> Bool {
            if position == end {
                best = path
                return true
            }
            if deadEnds.contains(position) { return false }
            for length in stride(from: min(C.maxSyllableLength, end - position), through: 1, by: -1) {
                let piece = String(decoding: letters[position..<(position + length)], as: UTF8.self)
                if lexicon.isSyllable(piece) || lexicon.isSyllablePrefix(piece) {
                    path.append(Syllable(text: piece, end: position + length))
                    if search(position + length) { return true }
                    path.removeLast()
                }
            }
            if (path.last?.end ?? start) > (best.last?.end ?? start) { best = path }
            deadEnds.insert(position)
            return false
        }
        _ = search(start)
        return best
    }
}

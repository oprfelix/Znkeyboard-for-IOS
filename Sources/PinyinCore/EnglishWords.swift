import Foundation

/// English words offered among the candidates when the letters spell one: a port of EnglishWords.kt.
public final class EnglishWords {
    private static let minLength = 3
    private static let promoteAt = 2
    private static let maxRemembered = 500
    /// Also how everyday Chinese is typed short: 第一, 什么事, 来了吗, 听不懂, 不一定, 老师, 他把,
    /// 我们是, 对你说, 告诉他, 他不会.
    /// The Chinese goes first until the English is picked.
    private static let yieldsToChinese: Set<String> = ["diy", "sms", "llm", "tbd", "byd", "laos", "tba",
                                                         "wms", "dns", "gst", "tbh"]
    private let displayed: [String: String]
    private var uses: [String: Int] = [:]
    private var order: [String] = []

    /// One word per line, as it should appear.
    public init(words: String) {
        var map: [String: String] = [:]
        for line in words.split(separator: "\n") where map[line.lowercased()] == nil {
            map[line.lowercased()] = String(line)
        }
        displayed = map
    }

    func merge(_ input: String, _ candidates: [PinyinEngine.Candidate], whole: Bool) -> [PinyinEngine.Candidate] {
        let key = input.lowercased()
        guard input.utf8.count >= Self.minLength, let word = displayed[key] else { return candidates }
        // A complete legal Pinyin reading with Chinese results keeps its best Chinese candidate
        // first, even after repeated English picks. For non-ambiguous input, retain the existing
        // confidence rule and learned promotion.
        let inputSpelling = key.replacingOccurrences(of: "'", with: "")
        let hasCompleteChineseReading = candidates.contains { candidate in
            guard candidate.id != PinyinEngine.englishId,
                  candidate.consumed >= input.utf8.count,
                  let spelling = candidate.spelling else { return false }
            return spelling.replacingOccurrences(of: " ", with: "")
                .replacingOccurrences(of: "'", with: "") == inputSpelling
        }
        let protectsPinyin = whole && hasCompleteChineseReading
        let hasInternalCapital = word.dropFirst().contains(where: \.isUppercase)
        let hasAcronymRun = zip(word.dropFirst(), word.dropFirst().dropFirst()).contains {
            $0.isUppercase && $1.isUppercase
        }
        let trustedSpelling = hasInternalCapital && (!protectsPinyin || hasAcronymRun)
        let learned = (uses[key] ?? 0) >= Self.promoteAt
        let yields = Self.yieldsToChinese.contains(key) && !learned && !candidates.isEmpty
        let first = !yields && (trustedSpelling ||
            (!protectsPinyin && (learned || !whole || candidates.isEmpty)))
        var englishOptions: [PinyinEngine.Candidate] = []
        func appendEnglish(_ text: String) {
            guard !englishOptions.contains(where: { $0.text == text }) else { return }
            if let existing = candidates.first(where: { $0.id == PinyinEngine.englishId && $0.text == text }) {
                englishOptions.append(existing)
            } else {
                englishOptions.append(PinyinEngine.Candidate(text: text, consumed: input.utf8.count,
                                                             syllables: [], parts: nil, spelling: nil,
                                                             id: PinyinEngine.englishId))
            }
        }
        appendEnglish(word)
        // Keep the exact typed spelling selectable as well as the dictionary's standard casing.
        if input != word { appendEnglish(input) }
        let optionTexts = Set(englishOptions.map(\.text))
        var result = candidates.filter { !($0.id == PinyinEngine.englishId && optionTexts.contains($0.text)) }
        result.insert(contentsOf: englishOptions, at: first ? 0 : min(1, result.count))
        return result
    }

    public func picked(_ word: String) {
        let key = word.lowercased()
        if uses[key] == nil { order.append(key) }
        uses[key] = min((uses[key] ?? 0) + 1, Self.promoteAt)
        while uses.count > Self.maxRemembered { uses[order.removeFirst()] = nil }
    }

    public func forget(_ word: String) -> Bool {
        let key = word.lowercased()
        order.removeAll { $0 == key }
        return uses.removeValue(forKey: key) != nil
    }
}

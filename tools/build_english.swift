// Builds english.txt from the common words (english_base.txt), the names, trade and technical
// terms (english_extra.txt) and the inflected forms of both.
//   swift tools/build_english.swift
// Run from the project folder. The forms are checked with macOS's own spelling checker and word
// list, so this runs on a Mac only, and another macOS version may choose a few forms differently.
import AppKit
import NaturalLanguage

let target = "Sources/PinyinCore/Resources/english.txt"
var lines = try String(contentsOfFile: "tools/english_base.txt", encoding: .utf8).split(separator: "\n").map(String.init)
let extra = try String(contentsOfFile: "tools/english_extra.txt", encoding: .utf8)
    .split(separator: "\n").filter { !$0.hasPrefix("#") }
    .flatMap { $0.split(separator: " ").map(String.init) }
    // Only letters can be composed; two are too few to offer a word for.
    .filter { $0.count >= 3 && $0.allSatisfy { $0.isASCII && $0.isLetter } }

var place: [String: Int] = [:]
for (at, line) in lines.enumerated() where place[line.lowercased()] == nil { place[line.lowercased()] = at }
var added = 0, recased = 0
for word in extra {
    if let at = place[word.lowercased()] {
        // A name or an acronym listed in lower case so far.
        if lines[at] == lines[at].lowercased(), word != word.lowercased() { lines[at] = word; recased += 1 }
        continue
    }
    place[word.lowercased()] = lines.count
    lines.append(word); added += 1
}

let checker = NSSpellChecker.shared
let known = NLEmbedding.wordEmbedding(for: .english)!
func isWord(_ word: String) -> Bool {
    known.contains(word)
        && checker.checkSpelling(of: word, startingAt: 0, language: "en_US", wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
}
func forms(_ w: String) -> [String] {
    let vowels = Set("aeiou"), c = Array(w), last = c[c.count - 1], before = c[c.count - 2]
    if last == "y", !vowels.contains(before) {
        let stem = String(w.dropLast())
        return [stem + "ies", stem + "ied", w + "ing", stem + "ier", stem + "ily"]
    }
    if last == "e" {
        let stem = String(w.dropLast())
        return [w + "s", w + "d", stem + "ing", w + "ly"]
    }
    var all = [w + "s", w + "es", w + "ed", w + "ing", w + "ly"]
    if !vowels.contains(last), vowels.contains(before) { all += [w + "\(last)ed", w + "\(last)ing"] }
    return all
}
var inflected = 0
for base in lines where base == base.lowercased() && base.count >= 4 {
    for form in forms(base) where form.count >= 6 && place[form] == nil && isWord(form) {
        place[form] = lines.count
        lines.append(form); inflected += 1
    }
}
try (lines.joined(separator: "\n") + "\n").write(toFile: target, atomically: true, encoding: .utf8)
print("listed \(added), forms \(inflected), capitals \(recased), total \(lines.count)")

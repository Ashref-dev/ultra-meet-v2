import AppKit

/// Spelling fixes applied to every new transcript, local or cloud: the user's own rules first ("Ashraf" → "Achraf"),
/// then close misspellings of their Names and terms ("Gratile" → "Greptile"). A close match is taken only when the
/// heard word is long, starts with the same letter, is one edit away (two for terms of eight letters or more), and is not an English word, so ordinary
/// words are never changed.
enum Corrections {
    static func apply(_ segments: [TranscriptSegment], fixes: [SpellingFix], terms: [String], isWord: (String) -> Bool = Corrections.isEnglishWord) -> [TranscriptSegment] {
        var known: [String: Bool] = [:]
        return segments.map { line in
            var line = line
            line.text = apply(line.text, fixes: fixes, terms: terms) { word in
                if let cached = known[word] { return cached }
                let result = isWord(word)
                known[word] = result
                return result
            }
            return line
        }
    }
    static func apply(_ text: String, fixes: [SpellingFix], terms: [String], isWord: (String) -> Bool = Corrections.isEnglishWord) -> String {
        var result = text
        for fix in fixes where !fix.heard.trimmingCharacters(in: .whitespaces).isEmpty && fix.heard != fix.write {
            result = replacingWord(fix.heard, with: fix.write, in: result)
        }
        let candidates = terms.filter { !$0.contains(" ") && $0.count >= 5 && $0.unicodeScalars.allSatisfy { CharacterSet.letters.contains($0) || $0 == "-" || $0 == "." } }
        guard !candidates.isEmpty else { return result }
        let exact = Set(candidates.map { $0.lowercased() })
        var output = ""
        var index = result.startIndex
        for match in result.matches(of: #/[\p{Latin}]{5,}/#) {
            output += result[index..<match.range.lowerBound]
            let word = String(match.output)
            if !exact.contains(word.lowercased()), let term = closest(word, in: candidates), !isWord(word) { output += term } else { output += word }
            index = match.range.upperBound
        }
        output += result[index...]
        return output
    }
    /// A whole-word, case-insensitive replacement, also for several words ("Ashraf Sekri").
    static func replacingWord(_ heard: String, with write: String, in text: String) -> String {
        let pattern = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: heard) + "(?![\\p{L}\\p{N}])"
        guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return text }
        return expression.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: NSRegularExpression.escapedTemplate(for: write))
    }
    static func closest(_ word: String, in terms: [String]) -> String? {
        let lower = word.lowercased()
        var best: (term: String, distance: Int)?
        for term in terms {
            let target = term.lowercased()
            // Inflections ("agent" for "Agents") are different words, not misspellings.
            guard target.first == lower.first, abs(target.count - lower.count) <= 2, !target.hasPrefix(lower), !lower.hasPrefix(target) else { continue }
            let allowed = target.count >= 8 ? 2 : 1
            let distance = editDistance(lower, target)
            guard distance > 0, distance <= allowed else { continue }
            if best.map({ distance < $0.distance }) ?? true { best = (term, distance) }
        }
        return best?.term
    }
    /// Damerau-Levenshtein distance (adjacent swaps count as one edit).
    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty, !b.isEmpty else { return max(a.count, b.count) }
        var table = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { table[i][0] = i }
        for j in 0...b.count { table[0][j] = j }
        for i in 1...a.count {
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                table[i][j] = min(table[i - 1][j] + 1, table[i][j - 1] + 1, table[i - 1][j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { table[i][j] = min(table[i][j], table[i - 2][j - 2] + 1) }
            }
        }
        return table[a.count][b.count]
    }
    static func isEnglishWord(_ word: String) -> Bool {
        let checker = NSSpellChecker.shared
        return checker.checkSpelling(of: word, startingAt: 0, language: "en", wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
    }
    /// The one word a correction swapped ("Ashraf" for "Achraf"), when the edit changed exactly one word.
    static func swappedWord(from original: String, to corrected: String) -> SpellingFix? {
        let before = original.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: .punctuationCharacters) }
        let after = corrected.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: .punctuationCharacters) }
        guard before.count == after.count else { return nil }
        let changed = zip(before, after).filter { $0.0.lowercased() != $0.1.lowercased() }
        guard changed.count == 1, let pair = changed.first, pair.0.count >= 3, pair.1.count >= 3, !pair.0.contains(where: \.isNumber) else { return nil }
        return SpellingFix(heard: pair.0, write: pair.1)
    }
}

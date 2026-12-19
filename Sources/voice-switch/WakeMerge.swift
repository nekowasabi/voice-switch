import Foundation

package enum WakeMerge {
    package static func afterWake(_ t: Transcript, words: [String]) -> String? {
        let names = Set(words.map(normalize))
        var heard = ""
        var cut: Int?
        for (i, run) in t.runs.enumerated() {
            heard += normalize(run.text)
            if names.contains(heard) { cut = i + 1 }
            if !names.contains(where: { $0.hasPrefix(heard) }) { break }
        }
        guard let cut else { return nil }
        let text = t.runs[cut...].map(\.text).joined()
        return text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "、。,.!?！？")))
    }

    package static func withoutStop(_ text: String, words: [String]) -> String {
        let transcript = Transcript(runs: text.map { (String($0), nil, nil) })
        guard let cut = stopWordIndex(transcript, stopWords: words) else { return text }
        return String(text.prefix(cut)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    package static func merge(prefix: String, transcript: String) -> String {
        if transcript.hasPrefix(prefix) { return transcript }
        if transcript.isEmpty { return prefix }
        let left = letters(prefix)
        let right = letters(transcript, limit: left.count + 1)
        for size in stride(from: min(left.count, right.count), through: 1, by: -1) {
            let tail = left.suffix(size)
            guard let start = tail.first, start.value == right[0].value else { continue }
            if size == 1 && !start.ideograph { continue }
            if size < right.count, right[size - 1].value.first?.isNumber == true,
               right[size].value.first?.isNumber == true { continue }
            if start.value.first?.isASCII == true, start.index != prefix.startIndex {
                let previous = prefix[prefix.index(before: start.index)]
                if previous.isASCII && (previous.isLetter || previous.isNumber) { continue }
            }
            let changes = zip(tail, right).filter { $0.value != $1.value }
            if let (a, b) = changes.first {
                guard changes.count == 1, a.value.first?.isNumber == false, b.value.first?.isNumber == false else { continue }
                // Why: a clipped prefix can end in 資料は where the full recording says 資料を.
                if b.index == right[size - 1].index {
                    guard size >= 4, a.kana, b.kana else { continue }
                } else if !a.ideograph || !b.ideograph { continue }
            }
            return size == left.count ? transcript : prefix[..<start.index] + transcript
        }

        guard prefix.contains(where: { $0.isLetter && !$0.isASCII }),
              prefix.last?.isNumber != true else { return prefix + transcript }
        let words = readings(prefix)
        let head = readings(transcript, limit: words.reduce(0) { $0 + $1.value.count }).map(\.value).joined()
        var suffix = ""
        var cut = prefix.endIndex
        for word in words.reversed() {
            suffix = word.value + suffix
            if suffix.count >= 3, head.hasPrefix(suffix) { cut = word.index }
        }
        return prefix[..<cut] + transcript
    }

    private struct Part {
        let index: String.Index
        let value: String
        var kana: Bool { value.unicodeScalars.first.map { (0x3041...0x3096).contains($0.value) } == true }
        var ideograph: Bool { value.unicodeScalars.first?.properties.isIdeographic == true }
    }

    private static func letters(_ text: String, limit: Int = .max) -> [Part] {
        var letters = [Part]()
        for i in text.indices {
            if letters.count == limit { break }
            let c = text[i]
            if c.isWhitespace || punctuation.contains(c) && !(c == "." && letters.last?.value.first?.isNumber == true) { continue }
            let key = String(c).folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
            letters.append(Part(index: i, value: key.applyingTransform(.hiraganaToKatakana, reverse: true) ?? key))
        }
        return letters
    }

    private static func readings(_ text: String, limit: Int = .max) -> [Part] {
        let range = CFRange(location: 0, length: text.utf16.count)
        guard let tokenizer = CFStringTokenizerCreate(nil, text as CFString, range, kCFStringTokenizerUnitWord,
                                                      Locale(identifier: "ja_JP") as CFLocale) else { return [] }
        var words = [Part]()
        var length = 0
        while length < limit {
            _ = CFStringTokenizerAdvanceToNextToken(tokenizer)
            let location = CFStringTokenizerGetCurrentTokenRange(tokenizer).location
            if location == kCFNotFound { break }
            guard let latin = CFStringTokenizerCopyCurrentTokenAttribute(tokenizer,
                kCFStringTokenizerAttributeLatinTranscription) as? String, !latin.isEmpty else { return [] }
            words.append(Part(index: String.Index(utf16Offset: location, in: text), value: latin))
            length += latin.count
        }
        return words
    }
}

import Foundation

package enum WakeMerge {
    package static func afterWake(_ t: Transcript, words: [String]) -> String? {
        guard let cut = leadingWake(t, wakeWords: words)?.next else { return nil }
        let text = t.runs[cut...].map(\.text).joined()
        return text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "、。,.!?！？")))
    }

    package static func withoutStop(_ text: String, words: [String]) -> String {
        var current = text
        while !current.isEmpty {
            let transcript = Transcript(runs: current.map { (String($0), nil, nil) })
            guard let cut = stopWordIndex(transcript, stopWords: words) else { break }
            let next = String(current.prefix(cut)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard next.count < current.count else { break }
            current = next
        }
        return current
    }

    /// Trims trailing Superwhisper output whose segment start timestamps fall past the body's stop-word cut.
    package static func trimStopTail(_ text: String, segments: [SuperwhisperSegment], bodyDuration: Double) -> String {
        guard !text.isEmpty, !segments.isEmpty, bodyDuration.isFinite, bodyDuration >= 0 else { return text }
        guard let cut = segments.firstIndex(where: { $0.start >= bodyDuration }) else { return text }
        let all = letters(text)
        let tail = letters(segments[cut...].map(\.text).joined())
        // Why: polished text may differ from the raw segments. A matching prefix alone cannot justify deleting the rest.
        guard !tail.isEmpty, all.count >= tail.count,
              all.suffix(tail.count).map(\.value) == tail.map(\.value) else { return text }
        if all.count == tail.count { return cut == 0 ? "" : text }
        return String(text[..<all[all.count - tail.count].index]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Superwhisper's text without the stop word. Its segment times drift by seconds, so a late tail goes only when its
    /// text is also a broken stop word or an echo of the body.
    package static func body(_ text: String, segments: [SuperwhisperSegment], bodyDuration: Double, stopWords: [String]) -> String {
        // Why: cutting by time first removed ップ from ストップ, and the スト left over matched no stop word (2026-12-23).
        let spoken = withoutStop(text, words: stopWords)
        guard spoken == text else { return spoken }
        let trimmed = trimStopTail(text, segments: segments, bodyDuration: bodyDuration)
        let all = letters(text)
        let count = letters(trimmed).count
        guard count < all.count else { return text }
        let kept = all.prefix(count).map(\.value)
        let tail = all.dropFirst(count).map(\.value)
        let words = stopWords.map { letters($0).map(\.value) }.filter { $0.count > 1 }
        // Why: a cut inside an intact quoted 「ストップ」 would leave スト.
        let joined = count > 0 && text.index(after: all[count - 1].index) == all[count].index
        if joined, words.contains(where: { word in
            (1..<word.count).contains { kept.suffix($0).elementsEqual(word.prefix($0)) && tail.starts(with: word.dropFirst($0)) }
        }) { return text }
        let broken = tail.count >= 2 && words.contains { tail.contains($0[$0.count - 1]) && tail.allSatisfy($0.contains) }
        let echo = tail.count >= 2 && kept.suffix(tail.count).elementsEqual(tail)
        return broken || echo ? withoutStop(trimmed, words: stopWords) : text
    }

    package static func merge(prefix: String, transcript: String, complete: Bool = false) -> String {
        if !complete && transcript.hasPrefix(prefix) { return transcript }
        if transcript.allSatisfy({ $0.isWhitespace || $0.isPunctuation }) { return prefix }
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
            if complete {
                var trimmedEnd = transcript.index(after: right[size - 1].index)
                while trimmedEnd < transcript.endIndex, "。！？!?".contains(transcript[trimmedEnd]) {
                    trimmedEnd = transcript.index(after: trimmedEnd)
                }
                let extra = letters(String(transcript[trimmedEnd...]))
                if extra.count >= 2, extra.count <= tail.count,
                   tail.suffix(extra.count).map(\.value) == extra.map(\.value) {
                    return size == left.count ? String(transcript[..<trimmedEnd])
                        : prefix[..<start.index] + String(transcript[..<trimmedEnd])
                }
            }
            return size == left.count ? transcript : prefix[..<start.index] + transcript
        }

        if transcript.hasPrefix(prefix) { return transcript }

        // Why: Superwhisper can drop one interior character near its startup seam (e.g. 今日はどちらへお伺い + 今日は。ちらへお伺いですか).
        if left.count >= 5, right.count >= 4 {
            for size in stride(from: min(left.count, right.count + 1), through: 5, by: -1) {
                let tail = Array(left.suffix(size))
                let headRight = Array(right.prefix(size - 1))
                guard tail[0].value == headRight[0].value,
                      tail[size - 1].value == headRight[size - 2].value else { continue }
                if size - 1 < right.count, right[size - 2].value.first?.isNumber == true,
                   right[size - 1].value.first?.isNumber == true { continue }
                if tail[0].value.first?.isASCII == true, tail[0].index != prefix.startIndex {
                    let previous = prefix[prefix.index(before: tail[0].index)]
                    if previous.isASCII && (previous.isLetter || previous.isNumber) { continue }
                }
                var li = 1
                var ri = 1
                var skipped: Part?
                var matched = true
                while li < size - 1, ri < size - 2 {
                    if tail[li].value == headRight[ri].value {
                        li += 1
                        ri += 1
                    } else if skipped == nil {
                        skipped = tail[li]
                        li += 1
                    } else {
                        matched = false
                        break
                    }
                }
                if matched, skipped == nil, li < size - 1 { skipped = tail[li] }
                guard matched, let dropped = skipped, dropped.value.first?.isNumber != true, dropped.value != "." else { continue }
                return String(prefix[...tail[size - 1].index])
                    + String(transcript[transcript.index(after: headRight[size - 2].index)...])
            }
        }

        // Why: a clipped recording can hallucinate a suffix already covered by the full local transcript.
        let unmatched = complete ? prefix : prefix + transcript
        guard prefix.contains(where: { $0.isLetter && !$0.isASCII }),
              prefix.last?.isNumber != true else { return unmatched }
        let words = readings(prefix)
        let head = readings(transcript, limit: words.reduce(0) { $0 + $1.value.count }).map(\.value).joined()
        var suffix = ""
        var cut = prefix.endIndex
        for word in words.reversed() {
            suffix = word.value + suffix
            if suffix.count >= 3, head.hasPrefix(suffix) { cut = word.index }
        }
        return cut == prefix.endIndex ? unmatched : prefix[..<cut] + transcript
    }

    package static func retry(prefix: String, transcript: String, full: String) -> String {
        let candidate = merge(prefix: full, transcript: transcript, complete: true)
        let head = normalize(prefix)
        let body = normalize(transcript)
        let result = normalize(candidate)
        guard result.hasPrefix(head) else { return prefix + transcript }
        if result.hasSuffix(body) { return candidate }
        // Why: Superwhisper can drop one interior character near its startup seam (e.g. 今日はどちらへお伺い + 今日は。ちらへお伺いですか).
        // Require the deletion to sit inside the shared overlap AND before a matching suffix so missing names/words outside the seam are kept.
        if body.count >= 5, result.count >= body.count + 1,
           let overlap = Optional(head.count + body.count - result.count), overlap >= 4 {
            let suffixMatch = merge(prefix: prefix, transcript: transcript, complete: false)
            if suffixMatch != prefix + transcript { return suffixMatch }
        }

        // Why: the mic may omit the prefix's final kana. Require a shared phrase and the entire remaining transcript.
        let overlap = head.count + body.count - result.count
        if overlap >= 4, let last = head.last, ("ぁ"..."ゖ").contains(last),
           body == head.dropLast().suffix(overlap) + result.dropFirst(head.count) { return candidate }

        // Why: the mic may start mid-word. Discard only stray kana corroborated by an overlapping phrase.
        for count in 1...2 {
            let clipped = body.prefix(count)
            guard clipped.count == count, clipped.allSatisfy({ ("ぁ"..."ゖ").contains($0) || ("ァ"..."ヶ").contains($0) }) else { break }
            if count == 1, result == head, body.count == 1, transcript.hasSuffix("?") || transcript.hasSuffix("？") { return candidate }
            if overlap - count >= 4, result.hasSuffix(body.dropFirst(count)) { return candidate }
        }
        return prefix + transcript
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

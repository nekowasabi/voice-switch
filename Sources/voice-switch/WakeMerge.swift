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
            // Why: a word said twice (費用が) also matches the end. The transcript starts at the longer overlap.
            if let cut = readingCut(prefix, transcript), cut < start.index { return prefix[..<cut] + transcript }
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
        return readingCut(prefix, transcript).map { prefix[..<$0] + transcript } ?? unmatched
    }

    /// The first word of the prefix from which its whole rest reads like the start of the transcript.
    private static func readingCut(_ prefix: String, _ transcript: String) -> String.Index? {
        let words = readings(prefix)
        let head = readings(transcript, limit: words.reduce(0) { $0 + $1.value.count }).map(\.value).joined()
        var suffix = ""
        var cut: String.Index?
        for word in words.reversed() {
            suffix = word.value + suffix
            if suffix.count >= 3, head.hasPrefix(suffix) { cut = word.index }
        }
        return cut
    }

    package static func retry(prefix: String, transcript: String, full: String) -> String {
        let candidate = merge(prefix: full, transcript: transcript, complete: true)
        let head = normalize(prefix)
        let body = normalize(transcript)
        let result = normalize(candidate)
        guard result.hasPrefix(head) else { return bridge(prefix, transcript, full) ?? prefix + transcript }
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
        return bridge(prefix, transcript, full) ?? prefix + transcript
    }

    /// Switches from the prefix to the transcript once, at speech both share and the full recognition heard once.
    /// Every letter it drops is either repeated by the kept side or short garble where one recording was cut.
    private static func bridge(_ prefix: String, _ transcript: String, _ full: String) -> String? {
        let left = letters(prefix)
        let a = Array(left.suffix(24)), b = letters(transcript, limit: 24)
        // Why: both recordings start together, so the prefix ends near the same letter count in the full text.
        let f = Array(letters(full, limit: left.count + 48).dropFirst(max(0, left.count - 48)))
        guard let run = sharedRun(a, b), let first = f.first, let last = f.last else { return nil }
        let shared = Array(a[run.a..<run.a + run.count])
        guard occurrences(of: shared, in: a).count == 1, occurrences(of: shared, in: b).count == 1 else { return nil }
        let heard = occurrences(of: shared, in: f)
        // Why: the full recognition can spell X as エックス. The letters before it still show the speech was said once.
        let core = Array(shared.prefix { !$0.exact })
        let coreHeardOnce = core.count >= 4 && occurrences(of: core, in: f).count == 1
        if heard.isEmpty, !coreHeardOnce {
            let anchor = sound(prefix[shared[0].index...shared[run.count - 1].index])
            guard !anchor.isEmpty, sound(full[first.index...last.index]).components(separatedBy: anchor).count == 2 else { return nil }
        } else if heard.count > 1 { return nil }

        guard let start = coveredHead(prefix, a, transcript, b, f, run) else { return nil }
        let end = run.a + run.count, next = run.b + run.count
        let tail = Array(a[end...]), rest = Array(b[next...])
        func join(_ tailKept: Int, _ added: String = "", _ dropped: Int = 0) -> String? {
            let kept = a[end + tailKept - 1]
            let at = next + dropped
            if at < b.count, kept.exact, b[at].exact { return nil }
            // Punctuation between the seam and the next letter is the transcript's own.
            let start = added.isEmpty ? transcript.index(after: b[at - 1].index) : b[at].index
            return prefix[...kept.index] + added + String(transcript[start...])
        }
        if tail.isEmpty { return join(0) }
        guard !rest.isEmpty else { return nil }

        // The prefix repeats the start of the rest, up to two kana that only one side has.
        let clipped = !startsSentence(prefix, start) && !holds(f, shared.suffix(3) + rest.prefix(3))
        for extra in 0...(clipped ? 2 : 0) where tail.count - extra >= 2 {
            if tail.prefix(extra).allSatisfy(\.kana), values(rest).starts(with: values(tail.dropFirst(extra))) {
                return join(tail.count, "", tail.count - extra)
            }
            if rest.prefix(extra).allSatisfy(\.kana), values(rest.dropFirst(extra)).starts(with: values(tail)) { return join(0) }
        }
        let tailText = prefix[tail[0].index...], restText = String(transcript[rest[0].index...].prefix(48))
        let tailReading = readings(String(tailText)).map(\.value).joined()
        var reading = ""
        for word in readings(restText, limit: tailReading.count) {
            reading += word.value
            if reading == tailReading { return join(0) }
        }

        guard tail.count <= 4, !tail.contains(where: \.exact) else { return nil }
        let spoken = values(shared.suffix(3) + tail)
        if let at = f.indices.first(where: { values(f[$0...].prefix(spoken.count)) == spoken }) {
            // The full text confirms the tail, so it stays. Only letters between it and the transcript can be missing.
            guard tail.count == 1, tail[0].kana, rest.count >= 4 else { return nil }
            let from = at + spoken.count
            for gap in 0...3 where values(f.dropFirst(from + gap).prefix(4)) == values(rest.prefix(4)) {
                let missing = f[from..<from + gap]
                if missing.contains(where: \.exact) { return nil }
                return join(1, missing.map { String(full[$0.index]) }.joined())
            }
            return nil
        }
        // Why: a cut word is misheard together with the particle after it (マーチで for マージの).
        let garble = hiragana.contains(prefix[tail[tail.count - 1].index]) ? tail.dropLast() : tail[...]
        if let cut = garble.last,
           !similar(sound(prefix[garble[0].index...cut.index]), sound(restText), exact: !garble.allSatisfy(\.kana)) { return nil }
        return join(0)
    }

    /// Whether the full recognition heard these letters as they are.
    private static func holds(_ full: [Part], _ spoken: some Collection<Part>) -> Bool {
        full.indices.contains { full[$0...].prefix(spoken.count).map(\.value) == spoken.map(\.value) }
    }

    /// Why: a transcript that starts where a sentence starts was not clipped, so kana only one side has can be a negation
    /// (行きたくないです / 行きたいです) and the transcript a new statement.
    private static func startsSentence(_ prefix: String, _ index: String.Index) -> Bool {
        prefix[..<index].last { !$0.isWhitespace }.map(punctuation.contains) ?? true
    }

    /// Where the transcript starts in the prefix, if the prefix holds everything it says before the shared run,
    /// up to two misheard letters.
    private static func coveredHead(_ prefix: String, _ a: [Part], _ transcript: String, _ b: [Part], _ f: [Part],
                                    _ run: (a: Int, b: Int, count: Int)) -> String.Index? {
        var i = run.a, j = run.b, skips = 2
        while j > 0, let skip = (0...skips).first(where: { i > $0 && a[i - 1 - $0].value == b[j - 1].value }),
              a[i - skip..<i].allSatisfy(\.kana) {
            i -= skip + 1
            j -= 1
            skips -= skip
        }
        if j == 0 {
            let start = a[i].index
            if skips < 2, startsSentence(prefix, start) || holds(f, b.prefix(run.b + 3)) { return nil }
            return i == 0 || !a[i - 1].exact || !a[i].exact ? start : nil
        }
        let head = readings(String(transcript[..<b[run.b].index])).map(\.value).joined()
        var reading = ""
        for word in readings(String(prefix[..<a[run.a].index])).reversed() where reading.count < head.count {
            reading = word.value + reading
            if reading == head { return word.index }
        }

        let garble = b[..<j]
        // Why: a clipped microphone starts mid-sentence. A different first word of a sentence is a new sentence.
        guard j <= 2, i > j, !garble.contains(where: \.exact),
              !prefix[a[i - j - 1].index..<a[i].index].contains(where: { "、。，．,.！？!?\n".contains($0) }) else { return nil }
        let start = a[i - j].index
        if holds(f, b.prefix(j + 1)) { return nil }
        // One kana is the end of a cut reading (よ要 for 必要), not a letter that makes another name (ゆみ / まゆみ).
        if j == 1, garble[0].kana {
            let reading = sound(transcript[...garble[0].index])
            return !reading.isEmpty && sound(prefix[...a[i].index]).suffix(8).contains(reading) ? start : nil
        }
        guard run.b + run.count - j >= 6 else { return nil }
        // Why: a recording that starts inside a word spells the rest as another word (止まりました for まとまりました).
        let heard = readings(String(transcript[...b[run.b + run.count - 1].index])).map(\.value).joined().lowercased()
        let said = readings(String(prefix[...a[run.a + run.count - 1].index])).map(\.value).joined().lowercased()
        if !heard.isEmpty, said.hasSuffix(heard) { return start }
        // Why: a noun in place of another noun (兄が / 姉が) is a new statement unless it is a homophone (認識の / 式の).
        guard hiragana.contains(prefix[a[i - 1].index]) else {
            let clipped = readings(String(transcript[..<b[j].index])).map(\.value).joined()
            return hiragana.contains(prefix[a[i].index]) && !clipped.isEmpty
                && readings(String(prefix[..<a[i].index])).map(\.value).joined().hasSuffix(clipped) ? start : nil
        }
        return similar(String(sound(transcript[..<b[j].index]).reversed()), String(sound(prefix[..<a[i].index]).reversed())) ? start : nil
    }

    private static let hiragana: ClosedRange<Character> = "ぁ"..."ゖ"

    private static func values(_ parts: some Sequence<Part>) -> [String] { parts.map(\.value) }

    /// The longest run of four or more letters in both.
    private static func sharedRun(_ a: [Part], _ b: [Part]) -> (a: Int, b: Int, count: Int)? {
        var best = (a: 0, b: 0, count: 0), unique = true
        for i in a.indices {
            for j in b.indices {
                let count = zip(a[i...], b[j...]).prefix { $0.value == $1.value }.count
                if count > best.count { (best, unique) = ((i, j, count), true) } else if count == best.count { unique = false }
            }
        }
        return best.count >= 4 && unique ? best : nil
    }

    /// Places where at least three quarters of the letters agree, so a repetition with one misheard letter still counts.
    private static func occurrences(of run: [Part], in text: [Part]) -> [Int] {
        guard text.count >= run.count else { return [] }
        return (0...text.count - run.count).filter { at in
            zip(run, text[at...]).filter { $0.value == $1.value }.count * 4 >= run.count * 3
        }
    }

    /// Rough pronunciation: consonants that recognizers confuse and long vowels are folded.
    private static func sound(_ text: Substring) -> String { sound(String(text)) }
    private static func sound(_ text: String) -> String {
        [("sh", "s"), ("ch", "s"), ("ts", "s"), ("j", "s"), ("z", "s"), ("g", "k"), ("d", "t"), ("b", "h"), ("p", "h"),
         ("w", "h"), ("f", "h"), ("ou", "o"), ("oo", "o"), ("uu", "u")]
            .reduce(readings(text).map(\.value).joined()) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }

    /// Whether at least 60% (or all) of the garble's sounds match the start of the other text.
    private static func similar(_ garble: String, _ text: String, exact: Bool = false) -> Bool {
        let other = Array(text.prefix(2 * garble.count))
        var row = Array(0...other.count)
        for (i, x) in garble.enumerated() {
            var diagonal = row[0]
            row[0] = i + 1
            for (j, y) in other.enumerated() {
                (diagonal, row[j + 1]) = (row[j + 1], min(diagonal + (x == y ? 0 : 1), row[j] + 1, row[j + 1] + 1))
            }
        }
        return !garble.isEmpty && row.min()! * 5 <= (exact ? 0 : garble.count * 2)
    }

    private struct Part {
        let index: String.Index
        let value: String
        var kana: Bool { value.unicodeScalars.first.map { (0x3041...0x3096).contains($0.value) } == true }
        var ideograph: Bool { value.unicodeScalars.first?.properties.isIdeographic == true }
        /// Digits and Latin letters carry meaning one by one, so they are never garble and never split.
        var exact: Bool { value.first.map { $0.isNumber || $0.isASCII } == true }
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
        // Why: the tokenizer reads 二つ as futatsu but 2つ as 2tsu.
        let text = text.replacing(#/[一二三四五六七八九](?=つ)/#) { match in
            String("一二三四五六七八九".prefix { $0 != match.output.first }.count + 1)
        }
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

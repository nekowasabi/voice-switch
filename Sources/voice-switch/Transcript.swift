// Transcript helpers — pure Swift, shared by macOS and Windows.
import Foundation

let punctuation = Set("、。,.!?！？「」")

public func normalize(_ s: String) -> String {
    // Recognizers capitalize Latin words ("ST") while configs are typed in lowercase.
    String(s.filter { !$0.isWhitespace && !punctuation.contains($0) }).lowercased()
}

func explicitDeliveryHold(_ instruction: String) -> Bool {
    let hold = #"^いいえ|保留(?:に)?して(?!いた|いる|います)|(?:送り|貼り|入れ)ません|"#
        + #"(?:(?:送信|転送|送付|入力|貼り付け)(?:する)?|送る)(?:こと|の(?:方|ほう)?)?(?:だけ)?[はをも]?(?:一旦|いったん|まだ|しばらく)?"#
        + #"(?:(?:いた)?しません|保留(?!中|の|解除)|見送(?:ります|って|る)|止めて|とめて|待って|お待ち(?:ください|下さい))"#
    return normalize(instruction).range(of: hold, options: .regularExpression) != nil
}

/// Inspect only unquoted instructions. A quoted denial can be the literal message.
public func withdrawsDelivery(_ instruction: String) -> Bool {
    if explicitDeliveryHold(instruction) { return true }
    let pattern = #"(?:送ら|貼ら|入れ|貼り付け)(?:な[いく]|ず)|(?:送信|転送|入力|貼り付け)(?:は|を)?(?:しな[いく]|せず|するな|禁止|不要)"#
        + #"|送るな|貼るな|入れるな|キャンセル|取り?消|やめ[てる]|中止|やっぱり|(?:じゃ|では)な[いく]|訂正"#
    return instruction.filter { !$0.isWhitespace }.range(of: pattern, options: .regularExpression) != nil
}

/// Normalizes text for stop-word matching by folding full-width Katakana (ァ..ヶ) to Hiragana (ぁ..ゖ).
private func normalizeStop(_ s: String) -> String {
    let base = normalize(s)
    var scalars = String.UnicodeScalarView()
    scalars.reserveCapacity(base.unicodeScalars.count)
    for u in base.unicodeScalars {
        if (0x30A1...0x30F6).contains(u.value), let h = UnicodeScalar(u.value - 0x60) {
            scalars.append(h)
        } else {
            scalars.append(u)
        }
    }
    return String(scalars)
}

func editDistance(_ lhs: String, _ rhs: String) -> Int {
    let a = Array(lhs), b = Array(rhs)
    var previous = Array(0...b.count)
    for (i, character) in a.enumerated() {
        var current = [i + 1] + Array(repeating: 0, count: b.count)
        for (j, other) in b.enumerated() {
            current[j + 1] = min(current[j] + 1, previous[j + 1] + 1, previous[j] + (character == other ? 0 : 1))
        }
        previous = current
    }
    return previous[b.count]
}

public struct Transcript: Sendable {
    /// Runs of recognized text (about one character each for ja_JP) with seconds from the start of the audio.
    public var runs: [(text: String, start: Double?, end: Double?)]
    public init(runs: [(text: String, start: Double?, end: Double?)]) {
        self.runs = runs
    }

    public var text: String { normalize(runs.map(\.text).joined()) }

    public var beginsWithQuote: Bool {
        for run in runs {
            if let first = run.text.first(where: { !$0.isWhitespace }) {
                return "「『“\"".contains(first)
            }
        }
        return false
    }
}

/// Seconds into the audio where a trailing stop word starts, or nil when the transcript does not end with one.
/// "…思っています入力ストップ" stops; "入力ストップです" does not.
public func stopWordStart(_ t: Transcript, stopWords: [String]) -> Double? {
    guard let i = stopWordIndex(t, stopWords: stopWords) else { return nil }
    guard i > 0 else { return 0 }
    guard let start = t.runs[i].start, start.isFinite, start >= 0 else { return nil }
    let begin = max(start, t.runs[i - 1].end ?? 0)
    return begin.isFinite ? begin : nil
}

public func hasUnclosedQuote(_ text: String) -> Bool {
    var depth = 0
    var quoted = false
    for c in text {
        if "「『“".contains(c) { depth += 1 }
        if "」』”".contains(c) { depth = max(0, depth - 1) }
        if c == "\"" { quoted.toggle() }
    }
    return depth != 0 || quoted
}

func stopWordMatchIndex(_ t: Transcript, stopWords: [String]) -> Int? {
    let words = Set(stopWords.map(normalizeStop).filter { !$0.isEmpty })
    var suffix = ""
    var match: Int?
    for (i, run) in t.runs.enumerated().reversed() {
        if match != nil {
            // "ここに入力。ストップ" has a separate command. Keep the preceding verb.
            if let last = run.text.last(where: { !$0.isWhitespace }), "。.!?！？".contains(last) { break }
            if let end = run.end, let next = t.runs[i + 1].start, next - end >= 0.25 { break }
        }
        let part = normalizeStop(run.text)
        guard !part.isEmpty else { continue }
        suffix = part + suffix
        // Why: "ストップ" can also end "入力ストップ". Cutting the shorter match leaves "入力" in the body.
        if words.contains(suffix) { match = i }
        if !words.contains(where: { $0.count > suffix.count && $0.hasSuffix(suffix) }) { break }
    }
    return match
}

public func stopWordRejectedByQuote(_ t: Transcript, stopWords: [String]) -> Bool {
    guard let i = stopWordMatchIndex(t, stopWords: stopWords) else { return false }
    let command = t.runs[i...].map(\.text).joined()
    let body = t.runs[..<i].map(\.text).joined()
    return command.contains(where: "「」『』“”\"".contains) || hasUnclosedQuote(body)
}

func stopWordIndex(_ t: Transcript, stopWords: [String]) -> Int? {
    guard let i = stopWordMatchIndex(t, stopWords: stopWords) else { return nil }
    let command = t.runs[i...].map(\.text).joined()
    let body = t.runs[..<i].map(\.text).joined()
    // Normalization erases quote marks and the boundary between "work" and "ed".
    guard !command.contains(where: "「」『』“”\"".contains) else { return nil }
    guard !hasUnclosedQuote(body) else { return nil }
    if let previous = body.last, let first = command.first {
        if first.isASCII && first.isLetter && previous.isASCII && (previous.isLetter || previous.isNumber) { return nil }
        if (first == "ス" || first == "す"), normalizeStop(command) == "すとっぷ",
           previous == "を" || ("ァ"..."ヶ").contains(previous) { return nil }
    }
    return i
}

/// Stop words still said at the end of a recording, and what the recognizer that heard them wrote before them.
public struct SpokenStop: Sendable {
    public let words: [String]
    public let before: String

    public init(words: [String] = [], before: String = "") {
        self.words = words
        self.before = before
    }

    public func removed(from text: String) -> String { withoutSpokenStop(text, words: words, after: before) }
}

/// The text in front of the stop word that `text` ends with, joined to it or not. nil when it does not end with one.
/// Kana stays apart: folded, "行きますトップ" would end in "すとっぷ".
public func textBeforeStop(_ text: String, words: [String]) -> String? {
    let text = normalize(text)
    return words.map(normalize).filter { !$0.isEmpty && text.hasSuffix($0) }.map(\.count).max().map { String(text.dropLast($0)) }
}

/// `text` without the stop words said at its very end: "…かぎかっこ閉じストップ。" keeps "…かぎかっこ閉じ".
/// `before` is what the recognizer that heard the stop word wrote ahead of it. Where `text` reads the same up to there, the rest
/// is that stop word, even one letter off ("ストック") or right behind "を". Elsewhere only an exact spelling goes: guessing
/// there could eat the body.
public func withoutSpokenStop(_ text: String, words: [String], after before: String = "") -> String {
    let separators = CharacterSet(charactersIn: "、,").union(.whitespacesAndNewlines)
    let text = stopWordRemainder(text, words: words, after: before).map { text[..<$0].trimmingCharacters(in: separators) } ?? text
    // Why: a word of marks alone overlaps the separators below, and the regex then takes exponential time.
    let forms = words.filter { !normalize($0).isEmpty }.sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern(for:))
    guard !forms.isEmpty,
          let said = text.range(of: "(?:(?:\(forms.joined(separator: "|")))[\\s、。,.!?！？]*)+$", options: [.regularExpression, .caseInsensitive]) else { return text }
    let body = text[..<said.lowerBound]
    // The word boundaries stopWordIndex keeps: "work" + "ed", "ノン" + "ストップ", "音楽をストップ".
    if let previous = body.last, let first = text[said].first {
        if first.isASCII && previous.isASCII && (previous.isLetter || previous.isNumber) { return text }
        if !first.isASCII && (previous == "を" || ("ァ"..."ヶ").contains(previous)) { return text }
    }
    return body.trimmingCharacters(in: separators)
}

/// Wrong letters in `heard` as a stop word, or nil when it is another word. Both are folded by `normalizeStop`.
private func stopWordErrors(_ heard: String, words: [String]) -> Int? {
    if words.contains(heard) { return 0 }
    // Why: one letter is half of "ed", and "Add" is a word of its own.
    return words.contains { $0.count > 2 && editDistance($0, heard) == 1 } ? 1 : nil
}

/// The last two letters in front of a stop word. "行きますトップ" and "行きまストップ" are the same sounds, so the す of ます may
/// have gone to the stop word.
private func stopWordPlaces(_ before: String, words: [String]) -> [String] {
    let before = normalizeStop(before)
    guard !before.isEmpty else { return [] }
    return Array(Set([before] + words.compactMap { $0.first.map { before + String($0) } }).map { String($0.suffix(2)) })
}

/// Where the stop word starts in `text`, judged by the two letters before it and at most one wrong letter in it.
private func stopWordRemainder(_ text: String, words: [String], after before: String) -> String.Index? {
    let spelled = words.map(normalize), words = words.map(normalizeStop).filter { !$0.isEmpty }
    let places = stopWordPlaces(before, words: words)
    guard let longest = words.map(\.count).max() else { return nil }
    // Why: folded, the end of "行きますトップ" reads "すとっぷ", and cutting there would eat the す.
    func joinsKana(_ text: String) -> Bool { text.range(of: "^\\p{Hiragana}\\p{Katakana}", options: .regularExpression) != nil }
    var best: (index: String.Index, errors: Int)?
    for index in text.indices.reversed() where !normalizeStop(String(text[index])).isEmpty {
        let rest = normalizeStop(String(text[index...]))
        if rest.count > longest + 1 { break }
        let body = normalizeStop(String(text[..<index]))
        guard places.contains(where: body.hasSuffix), !joinsKana(normalize(String(text[index...]))) || spelled.contains(where: joinsKana),
              let errors = stopWordErrors(rest, words: words) else { continue }
        if errors <= best?.errors ?? 1 { best = (index, errors) }
    }
    return best?.index
}

/// What `text` says behind the stop word that followed `before`, or nil where it holds no stop word.
func textBehindStop(_ text: String, words: [String], after before: String) -> String? {
    let words = words.map(normalizeStop).filter { !$0.isEmpty }
    let places = stopWordPlaces(before, words: words), text = normalizeStop(text)
    guard let longest = words.map(\.count).max() else { return nil }
    var best: (rest: Substring, errors: Int)?
    for index in text.indices where places.contains(where: text[..<index].hasSuffix) {
        for end in 1...(longest + 1) {
            guard let stop = text.index(index, offsetBy: end, limitedBy: text.endIndex) else { break }
            guard let errors = stopWordErrors(String(text[index..<stop]), words: words) else { continue }
            if errors < best?.errors ?? 2 || (errors == best?.errors && errors > 0) { best = (text[stop...], errors) }
        }
    }
    let exact = words.compactMap { text.range(of: $0, options: .backwards)?.upperBound }.max()
    return (best?.rest ?? exact.map { text[$0...] }).map(String.init)
}

/// Whether `heard` is a wake word, only the beginning of one, or one with words behind it.
func startsWake(_ heard: String, wakeWords: [String]) -> Bool {
    let heard = normalizeStop(heard)
    return !heard.isEmpty && wakeWords.map(normalizeStop).contains { !$0.isEmpty && (heard.hasPrefix($0) || $0.hasPrefix(heard)) }
}

/// Whether `heard` is the stop word again, or only the end of it.
func onlyStopWord(_ heard: String, words: [String]) -> Bool {
    let words = words.map(normalizeStop).filter { !$0.isEmpty }
    var heard = normalizeStop(heard)
    while let word = words.first(where: heard.hasSuffix) { heard.removeLast(word.count) }
    return heard.isEmpty || words.contains { $0.hasSuffix(heard) } || stopWordErrors(heard, words: words) != nil
}

func leadingWake(_ t: Transcript, wakeWords: [String]) -> (next: Int, end: Double?, word: String)? {
    let targets = Set(wakeWords.map(normalize))
    let longest = targets.map(\.count).max() ?? 0
    var next = 0 // first run not yet consumed by a wake word
    var wakeEnd: Double?
    var lastWord = ""
    while true {
        var acc = ""
        var matched: Int?
        var word = ""
        var i = next
        while i < t.runs.count, acc.count <= longest {
            let part = normalize(t.runs[i].text)
            i += 1
            guard !part.isEmpty else { continue }
            acc += part
            if targets.contains(acc) { matched = i; word = acc }
        }
        guard let matched else { break }
        wakeEnd = t.runs[matched - 1].end ?? wakeEnd
        next = matched
        lastWord = word
    }
    guard next > 0 else { return nil }
    return (next, wakeEnd, lastWord)
}

/// Where to cut the audio so it starts after any leading wake words, plus the normalized text heard after them.
/// nil if the transcript does not start with a wake word or has nothing after it.
/// longerWords is every configured wake word: a word that starts any of them needs a pause before the body.
func dictationStart(_ t: Transcript, wakeWords: [String], longerWords: [String]) -> (cutAt: Double, rest: String)? {
    guard let (next, wakeEnd, lastWord) = leadingWake(t, wakeWords: wakeWords) else { return nil }
    let longer = Set(longerWords.map(normalize))
    let rest = normalize(t.runs[next...].map(\.text).joined())
    guard !rest.isEmpty else { return nil }
    // A wake word that also starts a longer one ("音声" / "音声入力") is an ordinary noun too: "音声認識" is not a wake.
    // Read it as a wake only when a pause follows it: a "、" run, or a gap of 150 ms or more before the next run.
    // Why: Apple Speech heard 音声入出力の設定 as 音声入力の設定. A topic needs the same boundary as a short prefix.
    let topic = rest.hasPrefix("という") || rest.hasPrefix("について")
        || (rest.hasPrefix("の") && (rest == "の" || rest.dropFirst().unicodeScalars.first?.properties.isIdeographic == true))
    if topic || longer.contains(where: { $0.count > lastWord.count && $0.hasPrefix(lastWord) }) {
        let after = t.runs[next]
        let comma = t.runs[next - 1].text.last(where: { !$0.isWhitespace }).map(punctuation.contains) == true
            || after.text.first(where: { !$0.isWhitespace }).map(punctuation.contains) == true
        let gap = (after.start ?? 0) - (wakeEnd ?? .infinity)
        guard comma || gap >= 0.15 else { return nil }
    }
    // The run right after the wake word is often the pause ("、"), so cutting at its start keeps the first syllable whole.
    guard let cutAt = t.runs[next].start ?? wakeEnd else { return nil }
    return (cutAt, rest)
}

import Foundation

let config = try ConfigFile(path: "config.example.macos-wake-merge.json", strict: true).cfg
precondition(config.macOS?.wakeMerge == true)
var seg = Segmenter(cfg: config)
func phrase(_ text: String) -> Transcript {
    Transcript(runs: text.enumerated().map { (String($0.element), Double($0.offset) / 10, Double($0.offset + 1) / 10) })
}
func duringSpeech(_ text: String) -> WakeVerdict? {
    seg.confirmedProbe(wakeVerdict(phrase(text), sets: wakeSets(seg.cfg), tailSilentFrames: 0, closed: false))
}
for text in ["音声入力に", "音声入力につい", "音声入力という", "音声入力力", "音声入力の設定"] {
    precondition(duringSpeech(text) == nil, text)
}
precondition(duringSpeech("音声入力はい")?.start?.rest == "はい")
let withAction = #"{"wakeWords":["音声入力"],"command":"false","macOS":{"wakeMerge":true,"actions":[{"name":"memo","wakeWords":["メモ"],"command":"false"}]},"dictation":{"superwhisperMode":"input"}}"#
seg = Segmenter(cfg: try JSONDecoder().decode(Config.self, from: Data(withAction.utf8)))
let voiced = [Float](repeating: 0.1, count: frameLen)
for _ in 0..<10 { _ = seg.push(voiced) }
precondition(seg.probe() != nil)
precondition(duringSpeech("メモ明日の予定") == nil)
for _ in 0..<2 { _ = seg.push([Float](repeating: 0, count: frameLen)) }
precondition(seg.probe() != nil)
precondition(duringSpeech("メモ明日の予定")?.action?.name == "memo")
print("PASS wake context and action separation")

let path = CommandLine.arguments.dropFirst().first ?? ".claude/skills/verify-wake-merge/features/merge.md"
let table = try String(contentsOfFile: path, encoding: .utf8)
let fixtures = table.split(separator: "\n").compactMap { row -> (String, String, String, String)? in
    let fields = row.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    guard fields.count == 5, fields.first?.first == "M" else { return nil }
    return (fields[0], fields[2] == "（空）" ? "" : fields[2], fields[3], fields[4])
}
precondition(fixtures.map { $0.0 } == (1...10).map { "M\($0)" })
let extra = [
    ("empty-brackets", "15番の田中さんに連絡して", "《》", "15番の田中さんに連絡して"),
    ("unstable-tail", "明日の会議の資料は", "の会議の資料を作って", "明日の会議の資料を作って"),
    ("kanji-number", "第十五回", "第十六回の案内", "第十五回第十六回の案内"),
    ("digit-tail", "受付番号は1", "受付番号は2です", "受付番号は1受付番号は2です"),
    ("adjacent", "何度も", "もっと話す", "何度ももっと話す"),
    ("word-fragments", "a team ", "amber lights", "a team amber lights"),
    ("adjacent-latin", "a cat ", "the voice", "a cat the voice"),
    ("kanji-reading", "橘", "たちばなさん", "たちばなさん"),
    ("unsafe-punctuation", "15.0", "150件", "15.0150件"),
    ("whole-number", "数値は12", "123です", "数値は12123です"),
    ("missing-prefix", "", "確認してください", "確認してください"),
    ("missing-right", "メモして", "", "メモして"),
    ("missing-both", "", "", ""),
    ("missing-both-middle", "明日", "資料を作って", "明日資料を作って"),
    ("punctuation", "明日は、東京です。", "東京ですか？", "明日は、東京ですか？"),
    ("kana-edge", "今日はとうきょう", "東京に行く", "今日は東京に行く"),
    ("reverse-kanji", "今日の会議", "かいぎの日です", "今日のかいぎの日です"),
    ("honorary", "連絡先は鈴木さん", "鈴木さんです。", "連絡先は鈴木さんです。"),
    ("latin", "Next is apple", "Apple Watch.", "Next is Apple Watch."),
    ("number", "15番に", "15番に電話して", "15番に電話して"),
    ("longer-reading", "1つ目の案は費用が安いです。 2つ目の案は費用が", "費用が安いです。二つ目の案は費用が高いです。", "1つ目の案は費用が安いです。二つ目の案は費用が高いです。"),
    ("whole-numeric", "123", "1234番の予定", "1234番の予定"),
    ("numeric-conflict", "第1回", "第2回の予定", "第1回第2回の予定"),
    ("repeat", "ゆっくりゆっくり", "ゆっくり話して", "ゆっくりゆっくり話して"),
    ("katakana", "明日のカイギ", "会議の話", "明日の会議の話"),
    ("mixed-kana", "次のミーティング", "みーてぃんぐの準備", "次のみーてぃんぐの準備"),
    ("width", "次のＡＰＩ", "APIを更新", "次のAPIを更新"),
    ("number-boundary", "123", "345を記録", "123345を記録"),
    ("digit-suffix", "計15", "5番の話", "計155番の話"),
    ("long", "前半を録音", "録音した" + String(repeating: "お知らせ", count: 1000), "前半を録音した" + String(repeating: "お知らせ", count: 1000)),
]
let initial = Transcript(runs: ["音声", "入力", "、", "今日の", "音声入力を試す", "。"].map { ($0, nil, nil) })
precondition(WakeMerge.afterWake(initial, words: ["音声", "音声入力"]) == "今日の音声入力を試す")
precondition(WakeMerge.afterWake(initial, words: ["開始"]) == nil)
precondition(WakeMerge.afterWake(phrase("音声入力、音声入力、明日の会議"), words: ["音声入力"]) == "明日の会議")
precondition(WakeMerge.merge(prefix: "明日の会議の資料を作って", transcript: "え?", complete: true) == "明日の会議の資料を作って")
precondition(WakeMerge.merge(prefix: "明日の会議の資料を作って", transcript: "作って。", complete: true) == "明日の会議の資料を作って。")
let earlier = "明日の会議の資料を作って"
let later = "来週の予定を教えてください。よろしくお願いします。"
for retry in ["あ、おめでとう。", later] {
    precondition(WakeMerge.retry(prefix: earlier, transcript: later, full: retry) == earlier + later)
}
precondition(WakeMerge.retry(prefix: earlier, transcript: "え?", full: earlier) == earlier)
precondition(WakeMerge.retry(prefix: "明日の", transcript: earlier, full: earlier) == earlier)
let stops = ["入力ストップ", "ストップ"]
precondition(WakeMerge.withoutStop("そのまま。入力ストップ！", words: stops) == "そのまま。")
precondition(WakeMerge.withoutStop("「入力ストップ」", words: stops) == "「入力ストップ」")
precondition(WakeMerge.withoutStop("入力ストップです", words: stops) == "入力ストップです")
// Segments and results of real recordings (2026-12-23). Superwhisper's times drift, so sweep every possible stop-word cut.
let spoken: [(id: String, segments: [(Double, String)], expected: String)] = [
    ("1798002672", [(3.52, "。これ"), (3.6, "を"), (3.68, "や"), (4, "り"), (4.08, "ま"), (4.16, "しょう"), (4.4, "。スト"), (5.68, "ップ。")], "。これをやりましょう。"),
    ("1798002574", [(3.2, "約"), (3.6, "が"), (3.68, "適"), (4, "用"), (6.08, "され"), (6.16, "ます。")], "約が適用されます。"),
    ("1798002501", [(2.08, "が"), (2.16, "、ど"), (7.76, "の"), (8, "ように"), (8.64, "調"), (8.72, "べ"), (8.8, "て"), (8.88, "ください。")], "が、どのように調べてください。"),
    ("quoted", [(0, "例は「スト"), (1, "ップ」")], "例は「ストップ」"),
    ("particle", [(0, "行く"), (1, "と")], "行くと"),
]
for (id, parts, expected) in spoken {
    let segments = parts.map { SuperwhisperSegment(start: $0.0, end: $0.0, text: $0.1) }
    let text = parts.map(\.1).joined()
    for tenth in 0...100 {
        let actual = WakeMerge.body(text, segments: segments, bodyDuration: Double(tenth) / 10, stopWords: stops)
        precondition(actual == expected, "\(id) cut=\(tenth) got \(actual)")
    }
}
func tail(_ body: String, _ extra: String) -> String {
    WakeMerge.body(body + extra, segments: [.init(start: 0, end: 2, text: body), .init(start: 3, end: 4, text: extra)],
                   bodyDuration: 2.5, stopWords: stops)
}
precondition(tail("本文です。", "トップップ。") == "本文です。")
precondition(tail("本文です。ストップ。", "トップップ。") == "本文です。")
precondition(tail("自己満足しがちなんだ。人間は。", "んだ。人間は。") == "自己満足しがちなんだ。人間は。")
let tale = "昔々あるところにおじいさんとおばあさんが住んでいました。"
let retries = [
    ("retry-keep-digit", "部屋番号は", "7", "部屋番号は", "部屋番号は7"),
    ("retry-keep-name", "担当は", "林", "担当は", "担当は林"),
    ("retry-no-digit-elision", "計12", "312件", "計12件", "計12312件"),
    ("retry-wrong-tail", "明日の会議の", "資料を作って。", "明日の会議の資料を探して。", earlier + "。"),
    ("retry-wrong-start", "明日の会議の", "資料を作って。", "本日の会議の資料を作って。", earlier + "。"),
    ("retry-clipped-start", "明日の会議の", "資料を作って。", "会議の資料を作って。", earlier + "。"),
    ("retry-no-tail", "明日の会議の", "資料を作って。", "明日の会議の", earlier + "。"),
    ("retry-unrelated", "明日の会議の", "資料を作って。", "テストの音声です。", earlier + "。"),
    ("retry-overlap", earlier + "、来週の予定を。", "で、" + later, earlier + "、" + later, earlier + "、" + later),
    ("retry-clipped-kana", earlier + "来週の予定。", "グッ" + later, earlier + later, earlier + later),
    ("retry-preserve-number", "本日の予定", "12本日の予定です", "本日の予定です", "本日の予定12本日の予定です"),
    ("retry-missing-kana", earlier + "、来週の予定を。", "来週の予定教えてください。よろしくお願いします。", earlier + "、" + later, earlier + "、" + later),
    ("retry-short-overlap", "君のことは、", "こと細かに聞いた。", "君のことは、細かに聞いた。", "君のことは、こと細かに聞いた。"),
    ("retry-missing-digit", "参加者番号7、", "参加者番号8を呼んで。", "参加者番号7、8を呼んで。", "参加者番号7、参加者番号8を呼んで。"),
    ("retry-missing-name", "前の受付担当は林。", "受付担当は鈴木に変わった。", "前の受付担当は林。鈴木に変わった。", "前の受付担当は林。受付担当は鈴木に変わった。"),
    ("retry-changed-tail", "来週の予定を、", "来週の予定表に書いて。", "来週の予定を紙に書いて。", "来週の予定を、来週の予定表に書いて。"),
    // Seams of real recordings (2026-12-23): the prefix ends in a misheard word and the transcript starts clipped.
    ("seam-lost-word", "調査が先にまとまりました。 Xの結果は。", "xの結果次第、続けてお送りします。", "調査が先にまとまりました。 Xの結果は届き次第続けてお送りします。",
     "調査が先にまとまりました。 Xの結果は届き次第、続けてお送りします。"),
    ("seam-garbled-head", tale, "本当おばあさんが住んでいました。", tale, tale),
    ("seam-one-kanji", "エックスの結果は届き次第を後で。", "側届き次第を後でお送りします。", "エックスの結果がお届き次第を後でお送りします。", "エックスの結果は届き次第を後でお送りします。"),
    ("seam-clipped-words", "充電器は特に買う必要がありません。おすすめは。", "よ要がありません。すめは背面の端子につなぐ方法です。",
     "充電器は特に買う必要がありません。お勧めは背面の端子につなぐ方法です。", "充電器は特に買う必要がありません。おすすめは背面の端子につなぐ方法です。"),
    ("seam-misheard-tail", "おはようございます。自動マーチで。", "自動マージの横展開をしましょう。", "おはようございます。自動マーチの展開をしましょう。", "おはようございます。自動マージの横展開をしましょう。"),
    // Recorded with record_merge.py (2026-12-23): the transcript starts inside a word and spells its rest as another word.
    ("seam-clipped-homophone", "パラレル側の調査が先にまとまりました。 Xの。", "止まりました。xの結果は届き次第、続けてお送りします。",
     "パラレル側の調査が先にまとまりました。 Xの結果は届き次第続けてお送りします。", "パラレル側の調査が先にまとまりました。 Xの結果は届き次第、続けてお送りします。"),
    ("seam-clipped-homophone-spelled", "パラレル側の調査が先にまとまりました。 Xの。", "止まりました。xの結果は届き次第、続けてお送りします。",
     "パラレル側の調査が先にまとまりました。エックスの結果は届き次第続けてお送りします。", "パラレル側の調査が先にまとまりました。 Xの結果は届き次第、続けてお送りします。"),
    ("seam-keep-other-name", "佐藤さんは来週から参加します。", "父さんは来週から参加します。", "佐藤さんは来週から参加します。父さんは来週から参加します。",
     "佐藤さんは来週から参加します。父さんは来週から参加します。"),
    // Two statements that share words must both stay, even when the full recognition dropped one.
    ("seam-keep-next", tale, "おじいさんを山へしばかりに、おばあさんは川へ洗濯に出かけました。", tale + "おじいさんの山でし刈りにおばあさんは川へ洗濯に出かけました。",
     tale + "おじいさんを山へしばかりに、おばあさんは川へ洗濯に出かけました。"),
    ("seam-keep-similar", "明日の会議は中止です。", "来週の会議は中止です。", "明日の会議は中止です。", "明日の会議は中止です。来週の会議は中止です。"),
    ("seam-keep-negation", "明日の会議には行きたくないです。", "明日の会議には行きたいです。", "明日の会議には行きたいです。", "明日の会議には行きたくないです。明日の会議には行きたいです。"),
    ("seam-keep-negation-both", "窓を開けてもいいです。", "窓を開けなくてもいいです。", "窓を開けてもいいです。窓を開けなくてもいいです。", "窓を開けてもいいです。窓を開けなくてもいいです。"),
    ("seam-keep-negation-inside", "あと今日は寒くないです。", "今日は寒いです。", "あと今日は寒いです。", "あと今日は寒くないです。今日は寒いです。"),
    ("seam-keep-short", "みんなで確認してください。", "ね、確認してください。", "ね、確認してください。", "みんなで確認してください。ね、確認してください。"),
]
let results = (fixtures + extra).map { id, prefix, transcript, expected in
    (id, WakeMerge.merge(prefix: prefix, transcript: transcript), expected)
} + retries.map { id, prefix, transcript, full, expected in
    (id, WakeMerge.retry(prefix: prefix, transcript: transcript, full: full), expected)
}
var failures = 0
for (id, actual, expected) in results {
    if actual == expected {
        print("PASS", id)
    } else {
        failures += 1
        print("FAIL", id, actual.prefix(80), "expected", expected.prefix(80))
    }
}
print("total=\(results.count) failures=\(failures)")
exit(failures == 0 ? 0 : 1)

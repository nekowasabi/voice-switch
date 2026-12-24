import Foundation

// The text left after the stop words said at its end are taken out (stopWords of the user's config).
let words = ["ed", "入力ストップ", "ストップ"]
let rows: [(String, String)] = [
    ("鍵括弧おはようございます。鍵括弧閉じストップストップ。", "鍵括弧おはようございます。鍵括弧閉じ"),
    ("今日はいい天気ですね。ストップ。", "今日はいい天気ですね。"),
    ("試してみてほしい、ストップ。", "試してみてほしい"),
    ("よろしくお願いします。入力ストップ。", "よろしくお願いします。"),
    ("ストップ、ストップ!", ""),
    ("The work is done. Ed.", "The work is done."),
    // Not an exact stop word at the end: nothing is guessed.
    ("今日はいい天気です。ストック。", "今日はいい天気です。ストック。"),
    ("ストップと言ったら止まる。", "ストップと言ったら止まる。"),
    ("これはノンストップ", "これはノンストップ"),
    ("音楽をストップ。", "音楽をストップ。"),
    ("It worked", "It worked"),
]
// (text, what the recognizer that heard the stop word wrote before it, wanted)
let placed: [(String, String, String)] = [
    // The same words up to the stop word: one wrong letter is still the stop word.
    ("公園まで散歩に行きますトップ。", "公園まで散歩に行きます", "公園まで散歩に行きます"),
    ("丸括弧散歩に、ストック。", "カッコ散歩に", "丸括弧散歩に"),
    ("よろしくお願いします。入力トップ。", "よろしくお願いします", "よろしくお願いします。"),
    ("公園まで散歩に行きますトップ。", "公園まで散歩に行きま", "公園まで散歩に行きます"),
    // A pause parted the stop word from "を" and from a katakana word.
    ("昨日は新しい音楽をストップ。", "昨日は新しい音楽を", "昨日は新しい音楽を"),
    ("昨日は新しいサーバーストップ。", "昨日は新しいサーバー", "昨日は新しいサーバー"),
    ("散歩に行きますストップ、トップ。", "散歩に行きますストップ", "散歩に行きます"),
    // The stop word itself is missing from the text, so its last word belongs to the body.
    ("売上は業界トップ。", "売上は業界トップ", "売上は業界トップ。"),
    ("余った分はストック。", "余った分はストック", "余った分はストック。"),
    ("聞いていた音楽をストップ。", "聞いていた音楽をストップ", "聞いていた音楽をストップ。"),
    // Other words before it, or too far from the stop word: nothing is guessed.
    ("売上は業界トップ。", "散歩に行きます", "売上は業界トップ。"),
    ("散歩に行きますロック。", "散歩に行きます", "散歩に行きますロック。"),
    ("散歩に行きます。以上。", "散歩に行きます", "散歩に行きます。以上。"),
    ("It works. Add.", "It works", "It works. Add."),
    ("トップ。", "", "トップ。"),
]
var failures = 0
for (text, before, wanted) in placed {
    let got = withoutSpokenStop(text, words: words, after: before)
    if got != wanted { failures += 1; print("FAIL \(text) after \(before): \(got), wanted \(wanted)") }
}
for (text, wanted) in rows {
    let got = withoutSpokenStop(text, words: words)
    if got != wanted { failures += 1; print("FAIL \(text): \(got), wanted \(wanted)") }
}
if withoutSpokenStop("おわり。ストップ。", words: []) != "おわり。ストップ。" { failures += 1; print("FAIL no stop words changes nothing") }
print(failures == 0 ? "PASS spoken stop (\(rows.count + placed.count + 1) rows)" : "FAIL spoken stop: \(failures)")
exit(failures == 0 ? 0 : 1)

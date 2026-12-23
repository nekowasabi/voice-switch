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
var failures = 0
for (text, wanted) in rows {
    let got = withoutSpokenStop(text, words: words)
    if got != wanted { failures += 1; print("FAIL \(text): \(got), wanted \(wanted)") }
}
if withoutSpokenStop("おわり。ストップ。", words: []) != "おわり。ストップ。" { failures += 1; print("FAIL no stop words changes nothing") }
print(failures == 0 ? "PASS spoken stop (\(rows.count + 1) rows)" : "FAIL spoken stop: \(failures)")
exit(failures == 0 ? 0 : 1)

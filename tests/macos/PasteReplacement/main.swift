import Foundation

// What a paste writes for a spoken text, dictation.transcriptReplacements, trimBracketPunctuation, trimSymbolPunctuation and spokenSymbols.
var failures: [String] = []
var rows = 0

func check(_ name: String, _ spoken: String, _ rules: [String: String]?, trim: Bool? = nil, trimSymbols: Bool? = nil, symbols: Bool? = nil, _ want: String) {
    rows += 1
    let got = replaceForPaste(spoken, PasteRules(replacements: rules, trimBracketPunctuation: trim, trimSymbolPunctuation: trimSymbols, spokenSymbols: symbols))
    if got != want { failures.append("\(name): pasted \(got), expected \(want)") }
}

let brackets = ["まるかっこ": "(", "まるかっことじ": ")"]
check("every occurrence", "スラックとスラック", ["スラック": "Slack"], "SlackとSlack")
check("the longest spoken form wins", "まるかっこ例まるかっことじ", brackets, "(例)")
check("a replacement is not replaced again", "甲乙", ["甲": "乙", "乙": "丙"], "乙丙")
check("a value holding its own key ends", "犬", ["犬": "犬小屋"], "犬小屋")
check("an identity entry protects a longer word", "ハイクオリティなハイク", ["ハイク": "Haiku", "ハイクオリティ": "ハイクオリティ"], "ハイクオリティなHaiku")
check("blank keys and values are ignored", "そのまま", ["": "x", " ": "x", "そのまま": "", "まま": " "], "そのまま")
check("lines, spaces and emoji stay", "一行目\n 👨‍👩‍👧 スラック", ["スラック": "Slack"], "一行目\n 👨‍👩‍👧 Slack")
check("no dictionary", "そのまま", nil, "そのまま")
check("no text", "", brackets, "")

let pauses = "まるかっこ、今のは考えないようにしよう。まるかっことじ。"
check("absent keeps the punctuation", pauses, brackets, "(、今のは考えないようにしよう。)。")
check("false keeps the punctuation", pauses, brackets, trim: false, "(、今のは考えないようにしよう。)。")
check("pauses around a spoken bracket go", pauses, brackets, trim: true, "(今のは考えないようにしよう)")
check("a run of marks goes", "まるかっこ。、例、。まるかっことじ。。次", brackets, trim: true, "(例)次")
check("the comma between two quotes stays", "「A」、「B」", nil, trim: true, "「A」、「B」")
check("marks outside and inside a bracket stay", "はい、そう。「一、二。三」と、言う。", nil, trim: true, "はい、そう。「一、二。三」と、言う。")
check("brackets the recognizer wrote, any kind", "（、例。）。『。例、』【、例。】", nil, trim: true, "（例）『例』【例】")
check("nested brackets", "「、（。例。）。」。", nil, trim: true, "「（例）」")

// Only the opening names are registered; the spellings below are what the recognizer wrote on 2026-12-23.
let names = ["まるかっこ": "(", "鍵かっこ": "「", "二重かぎかっこ": "『", "てんてんてん": "…", "てん": "・", "スラック": "Slack"]
func symbols(_ name: String, _ spoken: String, _ want: String) { check(name, spoken, names, trim: true, symbols: true, want) }
check("absent keeps the second name as it was", "鍵かっこ例鍵かっこ", names, "「例「")
check("without the trim the punctuation stays", "鍵かっこ、例、鍵かっこ。", names, symbols: true, "「、例、」。")
symbols("the name said again closes", "鍵かっこ、こんにちは、鍵かっこ。", "「こんにちは」")
symbols("閉じ still closes", "丸括弧、こんにちは、丸括弧閉じ、", "(こんにちは)、")
symbols("another spelling of the name", "丸カッコ。今のは考えないようにしよう。丸カッコ閉じ。", "(今のは考えないようにしよう)")
symbols("a third spelling", "鍵括弧おはようございます。鍵括弧閉じ", "「おはようございます」")
symbols("閉じ heard as と字", "鍵かっこ、本字は、鍵かっこと字", "「本字は」")
symbols("と between two quotes stays", "鍵かっこA鍵かっこと鍵かっこB鍵かっこ", "「A」と「B」")
symbols("a text goes on after と", "鍵かっこA鍵かっこと言った。", "「A」と言った。")
symbols("a particle at the end stays", "鍵かっこA鍵かっこと", "「A」と")
symbols("a longer particle at the end stays", "鍵かっこA鍵かっことか", "「A」とか")
symbols("nested brackets", "鍵かっこA丸括弧B丸括弧C鍵かっこ", "「A(B)C」")
symbols("the longer name wins", "二重鍵括弧例二重鍵括弧閉じ", "『例』")
symbols("a bracket left open stays open", "鍵かっこ、おはようございます。", "「おはようございます。")
symbols("a mark that is no bracket", "点点点、てんてんてん", "…、…")
symbols("a short name has homophones", "開店のてん", "開店の・")
symbols("words are not matched by reading", "すらっくとスラック", "すらっくとSlack")

let marks = ["ダッシュ": "——", "てんてんてん": "…", "鍵かっこ": "「", "スラック": "Slack"]
check("absent keeps the punctuation around a dash", "ダッシュ、何も考えていない", marks, trim: true, "——、何も考えていない")
check("false keeps it too", "ダッシュ、何も考えていない", marks, trimSymbols: false, "——、何も考えていない")
check("a pause after a dash goes", "ダッシュ、何も考えていない。", marks, trimSymbols: true, "——何も考えていない。")
check("a pause before a dash goes", "考えたこともなかった。ダッシュ、", marks, trimSymbols: true, "考えたこともなかった——")
check("both sides of an ellipsis", "こんにちは。てんてんてん。", marks, trimSymbols: true, "こんにちは…")
check("symbols in a row", "はい、てんてんてん、ダッシュ、次", marks, trimSymbols: true, "はい…——次")
check("words and brackets are not symbols here", "鍵かっこ、スラック、例", marks, trimSymbols: true, "「、Slack、例")
check("a symbol the recognizer wrote stays", "はい、…、次", marks, trimSymbols: true, "はい、…、次")
check("every setting together", "鍵かっこ、てんてんてん、こんにちは。鍵かっこ", marks, trim: true, trimSymbols: true, symbols: true, "「…こんにちは」")

if failures.isEmpty {
    print("PASS paste replacement (\(rows) rows)")
} else {
    failures.forEach { print("FAIL \($0)") }
    exit(1)
}

import Foundation

// What a paste writes for a spoken text and dictation.transcriptReplacements.
var failures: [String] = []
var rows = 0

func check(_ name: String, _ spoken: String, _ rules: [String: String]?, _ want: String) {
    rows += 1
    let got = replaceForPaste(spoken, rules)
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

if failures.isEmpty {
    print("PASS paste replacement (\(rows) rows)")
} else {
    failures.forEach { print("FAIL \($0)") }
    exit(1)
}

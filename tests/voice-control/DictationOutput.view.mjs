export const title = "録音した言葉が必ず出力される"
const starts = { manual: "トグルキーで開始", wake: "起動語で開始", auto: "自動で開始" }
const ends = { key: "トグルキーで終了", stop: "停止語で終了", quiet: "無操作で終了" }
const outs = { pasted: "貼り付け済み", history: "履歴に保存", lost: "出力なし" }
const mode = v => (v.mode === "paste" ? "自動貼り付けモード" : "貼り付けなしモード")
export function state(v) {
  if (v.phase === "idle") return "待機（" + mode(v) + "）"
  const how = starts[v.start] + (v.direct ? "・Superwhisperが直接録音" : "")
  if (v.phase === "recording") return "録音中: " + how + "（" + mode(v) + "）"
  if (v.phase === "done") return "完了: " + starts[v.start] + "→" + ends[v.end] + "→" + outs[v.out]
  const step = { running: "Superwhisperが処理中", finishing: "終了キーを受け付けた" }[v.phase] ?? "受け渡し前"
  return step + ": " + how + "→" + ends[v.end] + "（" + mode(v) + "）"
}
export function step(label, from, to) {
  const action = label.replace(/\(.*/, "") // everystate labels a parameterised action as Name("arg")
  if (action === "ManualStart") return "トグルキーを押す [voice-switchが録音していないとき]"
  if (action === "SessionStart" || action === "WakeStart" || action === "AutoStart") return to.start === "wake" ? "起動語を言う" : "話し始める"
  if (action === "RepeatKey") return "トグルキーを連打する [押下は飲み込まれる]"
  if (action === "Close") return "録音を閉じる"
  if (action === "ManualEnd") return "トグルキーをもう一度押す"
  if (["End", "KeyEnd", "StopWordEnd", "QuietEnd"].includes(action)) return { key: "トグルキーを押す", stop: "停止語を言う", quiet: "黙る、または上限時間になる" }[to.end]
  if (action === "Dispatch") return to.phase === "done" ? "モードが違うので受け渡しをやめる"
    : from.mode !== to.mode ? "貼り付けなしモードに切り替えて受け渡す" : "Superwhisperに受け渡す"
  if (action === "DirectFinish" || action === "Finish") return to.out === "pasted" ? "結果を貼り付ける"
    : to.out === "history" ? "結果を履歴に保存する" : "結果を受け取れない"
  if (action === "Drift") return "モードが途中で変わる"
  if (action === "Mash") return "受け渡し中にトグルキーを押す"
  if (action === "Busy") return "前の録音がまだ処理中"
  return "次の録音へ"
}

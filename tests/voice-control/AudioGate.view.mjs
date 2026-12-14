export const title = "自動録音の開始と話者照合"

const signals = {
  missing: "参照音を取得できない",
  quiet: "参照音が無音",
  echo: "再生音のみと判定",
  double: "同時発話と判定",
}

const phases = {
  idle: "待機",
  blocked: "起動を見送り",
  opened: "録音中・確認待ち",
  listening: "録音中・確認待ち",
  confirmed: "録音中・確認済み",
  cooldown: "別人と判定・再開待ち",
  review: "録音後の確認",
  pass: "次の処理へ",
  drop: "通常の引き渡しを中止",
}

export function state(v) {
  if (v.phase === "opened" && v.suppressed) return "再生音だけで録音開始"
  if (v.phase === "pass" && v.enrolled && v.speaker !== "accept") return "本人確認を経ずに次の処理へ"
  const label = v.phase === "candidate" ? signals[v.signal] : phases[v.phase]
  return v.suppressed && (v.vad !== "silence" || v.body !== "silence") ? label + "（消音漏れ）" : label
}

export function step(action, from, to) {
  switch (to.phase) {
    case "candidate": return "音声を検出"
    case "blocked": return to.suppressed ? "再生音を抑制" : "直近の発声なし"
    case "opened":
      if (to.suppressed) return "起動抑制を通過"
      return to.signal === "double" ? "エコー除去後の音声を使用" : "生音を使用 [発声あり、または検出器なし]"
    case "listening": return "確認を継続"
    case "confirmed": return "単語と必要な話者照合を確認"
    case "cooldown": return "話者が不一致"
    case "review": return "録音終了"
    case "drop": return "話者を確認できないか単語が不一致"
    case "pass":
      if (to.speaker === "reject") return "話者の不一致を無視"
      if (to.enrolled && to.speaker !== "accept") return "話者の判定不能を無視"
      return "単語の条件を通過 [話者一致または未登録]"
    case "idle": return from.phase === "cooldown" ? "待ち時間終了" : "次の発話を待つ"
  }
}

export const title = "声で指定した欄への入力と送信"
const phases = {
  heard: "指示を認識",
  refused: "操作せず終了",
  lookup: "指定アプリのウィンドウと欄を検索",
  activate: "指定欄を前面へ",
  write: "書き込み前の照合",
  readback: "入力後の本文と宛先を照合",
  saved: "履歴から本文を回収可能",
  confirm: "送信直前にフォーカスを再確認",
  draft: "本文のみ入力",
  posted: "送信キーを一度だけ操作",
  ignored: "再送せず終了",
}

export const state = ({ phase }) => phases[phase]

export function step(action, from, to) {
  switch (action) {
    case "Claim":
      if (to.phase === "refused") return "話者不一致や重複などを除外"
      if (to.phase === "saved") return "撤回、認識の不一致、録音打ち切り、キー未設定"
      return "履歴に登録"
    case "Lookup":
      if (to.phase === "saved") return "安全な空欄を一つに絞れない"
      return to.phase === "activate" ? "送信も指示" : "入力のみ指示"
    case "Activate": return "前面化を試行"
    case "Write": return to.phase === "saved" ? "照合または書き込みに失敗" : "指定欄に本文を入力"
    case "Readback":
      if (to.phase === "saved") return "読み返しに失敗または不一致"
      return to.phase === "confirm" ? "一致して送信希望" : "一致して入力完了"
    case "Post": return to.phase === "posted" ? "指定欄のまま" : "送信を中止"
    case "Fail":
      if (from.phase === "write") return "照合または書き込みに失敗"
      return from.phase === "confirm" ? "送信を中止" : "前面化に失敗"
    case "Retry": return "同じ依頼の再試行を拒否"
    case "Done": return "終了"
  }
}

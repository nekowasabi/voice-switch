export const title = "Jevの判定とMuseへの振り分け";

export function state(v) {
  switch (v.phase) {
    case "said": return "発話を受け取る";
    case "filed": return v.saved ? "メモに保存" : "振り分けを見送る";
    case "review": return "本人の確認待ち";
    case "route": return "送り先を探す";
    case "candidate":
      if (v.choice === "muse") return "Museが候補";
      return v.choice === "named" ? "指名した相手が候補" : "種別ごとの登録先が候補";
    case "pending": return v.check === "switched" ? "本人が変更した宛先で待機" : "送信の猶予中";
    case "finished": return v.sent === "none" ? "自動送信を中止" : "候補の宛先に送信";
  }
}

export function step(action, from, to) {
  switch (action) {
    case "Classify":
      if (to.saved) return "明確なメモ";
      if (to.phase === "route") return "依頼の候補を検出";
      if (to.phase === "review") return "意図や宛先が不明または撤回済み";
      return "画面向けの話や依頼のない発話";
    case "Select":
      if (to.choice === "none") return "送り先が定まらない";
      if (to.choice === "muse") return "指名がなくMuseを使える";
      return to.choice === "named" ? "指名が一意" : "種別ごとの登録先を使う";
    case "Check":
      return to.phase === "pending" ? "送信条件を満たす" : "種別が不明か送信条件を満たさない";
    case "Restore": return to.check === "switched" ? "明示した変更を復元" : "以前の既定宛先は確認が必要";
    case "Finish":
      return to.sent === "none" ? "取り消しや宛先変更" : "猶予が終わり宛先も一致";
    case "Done": return "完了";
  }
}

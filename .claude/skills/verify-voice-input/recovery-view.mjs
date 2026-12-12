export const title = "ウェイク入力で保護した原文を回収する";
export const state = ({phase, cleared, newer, copy}) => {
  if (phase === "waiting") return cleared ? "処理中に消去済み" : "整文を待つ";
  if (phase === "skip") return "原文の案内なし";
  if (copy === "other") return "別の行の本文を誤って取得";
  if (phase === "selected") return copy === "none" ? "コピーなし" : "選んだ原文を取得";
  if (cleared) return newer ? "消去後に新しい行" : "原文の行は消去済み";
  return newer ? "原文の後に新しい行" : "原文の行を表示";
};
export const step = (action, from) => {
  if (action === "Record") {
    if (from.cleared) return "結果が届く";
    if (!from.sample[3]) return "原文保護の対象外";
    return from.sample[2] === "empty-final" ? "整文が空で確定" : "整文の変更を検出";
  }
  if (action === "Clear") return "履歴を消す";
  if (action === "Another") return "別の発話を保存";
  return action === "Select" ? "原文の行を選ぶ" : "終了";
};

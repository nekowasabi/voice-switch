export const title = "整文保護中の録音の選択";
export const state = ({stage}) => ({
  interim: "原文が書き込まれる", waiting: "変換を待つ", withheld: "配送を見送る",
  polished: "確定した変換を使う", original: "原文を使う",
})[stage];
export const step = (action, from, to) => {
  if (action === "Finish") return from.sample[4] === "changed" ? "別の録音に入れ替わる" : "変換結果が届く";
  if (action === "Done") return "終了";
  if (["ready", "partial", "missing"].includes(from.sample[4])) return "新規の録音が複数ある";
  if (to.stage === "waiting") return "変換前の原文を保留する";
  if (!from.sample[1]) return "空の表示名を誤って許可する";
  return ["protected", "automatic"].includes(from.sample[1]) && !from.sample[2] && !from.sample[3]
    ? "対象のモードで変換待ちがない" : "処理中にモードが変わる";
};

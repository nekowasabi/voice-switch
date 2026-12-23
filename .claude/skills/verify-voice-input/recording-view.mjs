export const title = "整文保護中の録音の選択";
export const state = ({stage}) => ({
  interim: "原文が書き込まれる", waiting: "変換を待つ", withheld: "配送を見送る",
  polished: "確定した変換を使う", original: "原文を使う",
})[stage];
export const step = (action, from, to) => {
  const [mode, requested, current, folder, own, expected] = [1, 2, 3, 4, 5, 6].map((i) => from.sample[i]);
  if (action === "Finish") return folder === "changed" ? "別の録音に入れ替わる" : "変換結果が届く";
  if (action === "Done") return "終了";
  if (["ready", "partial", "missing"].includes(folder)) return "新規の録音が複数ある";
  if (to.stage === "withheld") return "貼り付け用と違うモードで録音された";
  if (to.stage === "waiting") return "変換前の原文を保留する";
  if (expected !== "any" && mode !== expected) return "違うモードの録音を誤って使う";
  if (!mode) return "空の表示名を誤って許可する";
  return ["protected", "automatic"].includes(mode) && !requested && !current && !own
    ? "対象のモードで変換待ちがない" : "変換の途中で原文を使う";
};

export const title = "同じ録音を別の宛先へ送り直さない"
const labels = {
  checking: "現在の録音を照合", ready: "結果を確認", claimed: "録音IDを確保",
  written: "本文を入力済み", stored: "結果を記録", discarded: "操作を中止", done: "処理終了",
}
export const state = v => v.phase === "done" && v.listed ? "振り分け対象" : labels[v.phase]
export function step(action, from, to) {
  if (action === "Complete") return to.phase === "discarded" ? "確認失敗" : "現在の判定だけを採用"
  if (action === "Claim") return to.invalidated ? "録音が無効" : to.route === "automatic" ? "履歴のみ" : "未処理の録音"
  if (action === "Attempt") return to.phase === "written" ? "指定欄への入力成功" : "貼り付け完了または操作失敗"
  if (action === "Finish") return "再照合後に送信または見送り"
  if (action === "List") return to.listed ? "未配送の履歴" : "宛先を確定済み"
  return "同じ録音を維持"
}

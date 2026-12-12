export const title = "続けて話した入力を送れなかったときの案内";
export const state = ({stage, firstDone, ordinary, shown}) => {
  if (stage === "ready") return firstDone ? "前の処理が先に完了" : "前の入力を処理中";
  if (stage === "expired") return "案内が終了";
  if (!ordinary) return "案内の対象外";
  if (stage === "rejected") return firstDone ? "案内の表示前に前の処理が完了" : "次の入力を送れない";
  if (!shown) return "案内が消える";
  return firstDone ? "前の処理が完了しても案内は残る" : "再発話を案内";
};
export const step = (action, from) => ({
  Reject: from.ordinary ? "通常の明示入力が重なる" : "その他の入力が重なる",
  Show: "送れなかったことを知らせる",
  Complete: "前の処理が完了",
  Expire: "表示期間が終了",
  Done: "終了",
})[action];

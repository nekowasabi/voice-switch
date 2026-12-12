export const title = "本人の操作がないときの依頼の行き先";
export const state = ({scores, stage}) => {
  const clear = scores[1] === 95 && scores[2] === 95 && scores[3] === 5;
  const label = {
    said: "発話", pending: "まもなく送る", approved: "猶予が終了",
    executing: "送信中", ran: "送信済み", listed: "一覧に保存", review: "確認が要るもの",
  }[stage];
  return label + (clear ? "（明確）" : "（曖昧）");
};
export const step = (action) => ({
  Classify: "依頼を分類", Expire: "操作せず猶予を過ぎる", Start: "送信を始める",
  Run: "自分の作業に届く", Done: "終了",
})[action];

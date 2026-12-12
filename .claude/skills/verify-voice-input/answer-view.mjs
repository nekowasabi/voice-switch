export const title = "不正な回答と送り先の変更を確認に回す";
export const state = ({sample, stage}) => {
  if (stage === "input") return sample[1] === "changed" ? "送り先が変更された依頼" : "振り分けの回答";
  const valid = sample[2] >= 0 && sample[3] <= 100 && sample[1] !== "changed";
  if (stage === "pending") return valid ? "猶予中" : "誤って猶予中";
  if (stage === "auto") return valid ? "自動送信" : "誤送信";
  if (stage === "memo") return valid ? "メモに保存" : "不正な回答でメモに保存";
  return {held: "変更により保留", review: "本人の選択を待つ", refresh: "再判定",
          listed: "一覧に保存", manual: "本人が選んで送信"}[stage];
};
export const step = (action) => ({
  Read: "回答を確認", Refresh: "画面への話と再判定", Changed: "変更を検出",
  Restart: "元の設定で再起動", Expire: "猶予が終了", Confirm: "送り先を選ぶ", Done: "終了",
})[action];

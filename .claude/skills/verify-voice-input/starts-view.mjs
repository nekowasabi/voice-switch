export const title = "送信開始の記録";
export const state = ({stage, observed}) => {
  if (stage === "executing") return Object.values(observed).at(-1) === "timer" ? "タイマーで開始" : "手動で開始";
  return {pending: "猶予中", review: "確認待ち", unknown: "成否不明", failed: "失敗",
          done: "完了", dismissed: "取消済み"}[stage];
};
export const step = (action, from) => ({
  Expire: "猶予が満了", Send: "送る", Retry: "やり直す", Switch: "送り先を変更",
  Fail: "送信失敗", Restart: "送信中に再起動", Dismiss: "取り消す", Done: "終了",
  Finish: from.stage === "executing" ? "送信成功" : "送信済みにする",
})[action];

// Read by the /statechart skill: what the user sees in each state, in their words.
export const title = "通話中の一時停止";

export const state = (v) => {
  if (v.launching) return "起動中";
  if (!v.userWants) return v.alerted && v.userOn ? "開始に失敗したと表示" : "自分で一時停止";
  if (v.mic) return "指定マイクの接続中は停止";
  if (v.meet === "blocked") return "通話のため停止";
  if (!v.running) return "マイクを開けず再試行中";
  return v.meet === "overridden" ? "通話中でも待ち受け" : "待ち受け中";
};

export const group = (v) => (v.launching ? "準備" : v.running ? "聞いている" : "聞いていない");
export const colors = { 準備: "tan", 聞いている: "teal", 聞いていない: "orange" };

export const step = (action, from, to) => {
  if (action === "Launch") return !to.userWants ? "マイクを開けない" : to.meet === "blocked" ? "起動が済む［通話中］" : "起動が済む";
  if (action === "Relaunch") return "固まったアプリが自分で再起動する";
  if (action === "Toggle") return !to.userOn ? "一時停止を選ぶ" : to.userWants ? "再開を選ぶ" : "再開を選ぶがマイクを開けない";
  if (action === "SelectDevice") return from.userWants && !to.userWants ? "マイクの切り替えに失敗する" : "マイクを選び直す";
  if (action === "PauseMic") return to.mic ? "指定マイクをつなぐ" : "指定マイクを外す";
  if (action === "PollApply") return to.meet === "blocked" ? "通話に気づく" : "通話の終わりに気づく";
  if (action === "Restart") return to.running ? "入力を開き直す" : "入力の開き直しに失敗する";
  if (action.startsWith("Retry")) return "再試行で開ける";
  if (action === "PollRead") return "2秒ごとの確認が通話の有無を読む";
  if (action === "Call") return to.inCall ? "通話が始まる" : "通話が終わる";
  return action;
};

export const title = "発話の最初の判定を数える";
export const state = ({first, held}) => {
  const count = stage => Object.values(first).filter(value => value === stage).length;
  return ["自動候補 " + count("pending"), "確認 " + count("review"),
          "後から保留 " + held.length, "初回不明 " + count("unknown")].join("、");
};
export const step = (action, from, to) => {
  if (action === "Done") return "集計終了";
  return ["自動候補", "送信中", "処理終了", "確認待ち", "取消", "自動候補", "再記録",
          "保留へ移行", "再記録", "処理終了", "一覧", "非表示", "途中からの記録", "確認待ち"][to.n - 1];
};

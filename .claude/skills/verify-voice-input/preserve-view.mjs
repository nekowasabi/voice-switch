export const title = "辞書置換のあとの本文照合";
export const state = ({stage, cursor}) =>
  stage === "original" ? "原文を使う" :
  stage === "polished" ? "整文を使う" :
  cursor === 1 ? "照合を始める" : "一致した部分を読み終える";
export const step = (action, from, to) =>
  action === "Consume" ? "同じ文字か登録済みの置換を読む" :
  action === "Done" ? "終了" :
  to.cursor > Object.keys(to.pair[1]).length && to.cursor > Object.keys(to.pair[2]).length
    ? "両方とも末尾まで一致" : "差分が残った";

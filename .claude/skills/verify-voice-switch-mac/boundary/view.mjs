export const title = "Mac で 1 つの発話が境界をまたぐ流れ";
const U = (v) => v.utt === "talking" ? "話している"
  : v.utt === "noText" ? "文字にならない（記録なし）"
  : v.utt === "routing" ? "ペインに送るか判定中（記録前）"
  : v.utt === "sticky" ? "追従先に貼る途中（記録前）"
  : v.utt === "acting" ? "アクションを実行する前（記録はアクション）"
  : v.landed === "action" ? "アクションが動いた（記録はアクション）"
  : v.landed === "pane" ? "ペインに送った（記録はペイン）"
  : v.landed === "historyOnly" ? "履歴だけに保存（記録は履歴）"
  : "欄に貼った（記録は貼り付け）";
const R = (v) => ({ none: v.journal === "history" ? "分類待ち" : "一覧に出ない",
  pending: "まもなく送る", review: "確認が要るもの", notRequest: "依頼ではない", executing: "送信中",
  ran: v.sent > 1 ? "送った（2 回）" : "送った", failed: "失敗（確認に出る）", unknown: "送ったか不明", dismissed: "送らない" })[v.req];
export const state = (v) => ({ 設定: v.cfgFile === "good" ? "設定ファイルは正しい" : "設定ファイルが壊れている（前の設定で動く）", 発話: U(v), 依頼: R(v) });
const L = { YouBreakConfig: "あなたが設定ファイルを壊す", YouFixConfig: "あなたが設定ファイルを直す", AppReloadsConfig: null,
  NoText: "Superwhisper が 30 秒で答えない、または空", TextNoPane: "文字になり、合うペインが無い",
  TextPaneMatch: "文字になり、合うペインがある", TextControlled: "文字になる [自動の録音のとき]",
  TextSticky: "文字になる [追従モードのとき]", StickyLands: "追従先に貼れる", StickyFails: "追従先に貼れない",
  TextAction: "文字になる [アクションのとき]", ActionRuns: "アクションが動く", ActionNotSent: "外へ出る前にアクションが失敗する",
  PaneTakesIt: "tmux がペインに送る", PaneFails: "tmux が失敗し、Superwhisper の貼り付けが残る",
  JevSure: "Jev が確かな依頼と答える", JevUnsure: "Jev が迷う、または答えない", JevNotRequest: "Jev が依頼ではないと答える",
  GraceEnds: "猶予が切れる", YouCancel: "あなたが送らないを押す", YouSend: "あなたが送るを押す",
  SendOk: "送り先が成功を返す", SendFails: "送り先が失敗を返す", CrashBefore: "アプリが落ちる", CrashAfter: "アプリが落ちる",
  YouRetry: "あなたがやり直すを押す", Done: null };
export const step = (a) => (a in L ? L[a] : a);

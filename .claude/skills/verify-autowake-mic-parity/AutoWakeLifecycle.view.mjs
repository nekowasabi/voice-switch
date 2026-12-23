export const title = "オートウェイク開始から出力までの状態遷移 マイク性能差と観測契約";

export const colors = {
  "開始と録音": "blue",
  "停止候補": "orange",
  "ゲートと配信": "purple",
  "正常終了": "teal",
  "マイク差と観測の異常": "pink",
};

export const group = (v) => {
  if (v.fault !== "none") return "マイク差と観測の異常";
  if (v.phase === "stopping") return "停止候補";
  if (v.phase === "post_gate" || v.phase === "deliver_merge" || v.phase === "deliver_handoff") return "ゲートと配信";
  if (v.phase === "done_paste" || v.phase === "done_history" || v.phase === "done_dropped") return "正常終了";
  return "開始と録音";
};

export const state = (v) => {
  if (v.fault === "stop_vad_missed") return "停止語を見逃し / VAD高止まり";
  if (v.fault === "stop_resumed_drop") return "停止語を棄却 / 旧再開時刻ガード";
  if (v.fault === "silero_tail_resumed_drop") return "停止語を棄却 / Silero語尾揺らぎ";
  if (v.fault === "mid_speech_probe_storm") return "発話中に停止照会を連打";
  if (v.fault === "short_tail_stop_missed") return "短い末尾の停止語を見逃し";
  if (v.fault === "silero_stale_queue") return "Silero失敗後に滞留";
  if (v.fault === "early_silence") return "早期無音終了 / 発話中に切断";
  if (v.fault === "gate_false_drop") return "誤破棄 / 固定振幅と高ノイズ床";
  if (v.fault === "merge_garbled") return "重複文章で出力 / マージ欠落";
  if (v.fault === "quote_stop_bypass") return "引用中の停止語で誤切断";
  if (v.fault === "wait_body_hang") return "本文待ちで無期限延長";
  if (v.fault === "silero_permanent_degrade") return "Silero縮退が次回録音へ持ち越し";
  if (v.fault === "pending_blocks_limit") return "照会保留で上限終了を阻害";
  if (v.fault === "stop_tail_hallucination") return "停止語音声の幻覚重複が末尾に残存";

  switch (v.phase) {
    case "idle":
      return "待機";
    case "listening":
      return "自動録音開始 / 確認待ち";
    case "recording":
      return v.capture === "direct" ? "直接録音並走中" : "確認済み録音中";
    case "stopping":
      if (v.resumed === "suspect") return "停止候補 / 再開疑いで保留";
      return "停止候補を表示中";
    case "post_gate":
      return "終了後ゲート";
    case "deliver_merge":
      return "直接録音を結合中";
    case "deliver_handoff":
      return "ファイル引き渡し中";
    case "done_paste":
      return "ペースト出力";
    case "done_history":
      return "履歴に保存";
    case "done_dropped":
      return "破棄または取消";
    default:
      return v.phase;
  }
};

export const step = (action) => {
  switch (action) {
    case "AutoWakeStart":
      return "発声で自動開始";
    case "ConfirmAuto":
      return "単語一致で確認";
    case "StartDirect":
      return "直接録音を開始";
    case "ObsWindowGap":
      return "30msと32msの窓待ち";
    case "ObsWindowResume":
      return "次のSilero窓が完成";
    case "StartStopProbe":
      return "停止語照会を開始";
    case "FinishStopProbe":
      return "停止語照会が完了";
    case "SpeakStopWord":
      return "停止語を発話";
    case "SpeakShortStop":
      return "短い無強調停止語を発話";
    case "SpeakQuotedStop":
      return "引用中の停止語を発話";
    case "SpeakCorrection":
      return "訂正発話を開始";
    case "DetectStopCandidate":
      return "停止語を検出";
    case "SuspectTransient":
      return "再開疑いで一時保留";
    case "ClearSuspect":
      return "単発雑音として復帰";
    case "ConfirmCorrection":
      return "訂正を確認し継続";
    case "ConfirmStopWord":
      return "停止語を確定";
    case "StopMissedByHighVAD":
      return "VAD高止まりで見逃し";
    case "StopDroppedByResumedAt":
      return "再開判定で停止語を棄却";
    case "SileroTailResumedDrop":
      return "Silero語尾揺らぎで棄却";
    case "MidSpeechProbeStorm":
      return "energySilent進行で連打";
    case "ShortTailStopMissed":
      return "短い末尾を破棄または混入";
    case "SileroStaleQueue":
      return "推論例外で滞留";
    case "QuoteStopBypass":
      return "引用保護を迂回し誤切断";
    case "WaitBodyHang":
      return "Sileroのみで無音時計停止";
    case "SileroFailTransient":
      return "Silero一時失敗が発生";
    case "PendingBlocksLimit":
      return "pendingで上限終了を停止";
    case "EndByEarlySilence":
      return "発話中に無音終了";
    case "EndByNormalSilence":
      return "無音または不発後に終了";
    case "EndByFinishKey":
      return "終了キー";
    case "EndByMaxSeconds":
      return "最大時間";
    case "CancelOrReplace":
      return "別人や取消や置換";
    case "GatePassToMerge":
      return "ゲート通過 / 結合へ";
    case "GatePassToHandoff":
      return "ゲート通過 / 引き渡しへ";
    case "GateFalseDropByLevel":
      return "振幅判定で誤破棄";
    case "MergeDeliver":
      return "結合結果を出力";
    case "MergeGarbled":
      return "欠落で単純連結";
    case "MergeStopHallucination":
      return "停止語音声の誤認識を除去できず結合";
    case "HandoffDeliver":
      return "引き渡し結果を出力";
    case "Done":
      return null;
    case "ResetToIdle":
      return "待機状態へ復帰";
    default:
      return action;
  }
};
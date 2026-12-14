export const title = "指定欄の発話が確定するまでの音声認識"

export function state(v) {
    if (v.phase === "recording") return "録音中"
    if (v.phase === "stop") {
        if (v.wordEnd < 60) return "語末が不明または訂正が残る"
        return v.quiet < 9 ? "停止候補・続きの発声を待つ" : "無音を確認"
    }
    if (v.phase === "waiting") return v.prepared ? "先に音声認識のみ実行" : "話者照合を待つ"
    if (v.phase === "verify") return "終了時の音声と言語を照合"
    if (v.phase === "cancelled") return "取消し"
    return "確定した認識結果を使用"
}

export function step(action, from, to) {
    if (action === "Pause") return to.phase === "stop" ? "停止語を認識" : "無音が続く"
    if (action === "Resume" && from.wordEnd < 60) return "停止候補を破棄"
    return { Silence: "30ミリ秒ずつ待つ", Resume: "発話再開", Cut: "録音終了", Cancel: "取消し・世代更新",
        Verify: "完全一致時のみ再利用", Rearm: "次の録音" }[action]
}

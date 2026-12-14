export const title = "指定欄の発話が確定するまでの音声認識"

export function state(v) {
    if (v.phase === "recording") return "録音中"
    if (v.phase === "waiting") return v.prepared ? "先に音声認識のみ実行" : "話者照合を待つ"
    if (v.phase === "verify") return "終了時の音声と言語を照合"
    if (v.phase === "cancelled") return "取消し"
    return "確定した認識結果を使用"
}

export function step(action) {
    return { Pause: "無音が続く", Resume: "発話再開", Cut: "録音終了", Cancel: "取消し・世代更新",
        Verify: "完全一致時のみ再利用", Rearm: "次の録音" }[action]
}

export const title = "再生音がある自動録音の引き渡し"

export function state(v) {
    if (v.phase === "wake") return "起動語の受付"
    if (v.phase === "drop") return "引き渡さない"
    if (v.phase === "handoff") return v.played && (!v.independent || v.voice !== "pass" || v.words !== "pass")
        ? "確認できずに引き渡した" : "話者確認など残りの判定へ"
    if (v.played && !v.independent) return "再生と別の音が続くか確認"
    const word = v.words === "pass" ? "単語一致" : v.words === "error" ? "終了時に再検査" : "単語を照合中"
    return (v.played ? "再生あり・" : "再生なし・") + word
}

export function step(action, from, to) {
    if (action === "Wake") return "声を確認して起動"
    if (action === "Rearm") return "次の録音"
    if (action === "Frame") return from.played && to.independent ? "独立した音を検出" : "再生音を検出"
    if (action === "Probe") return to.words === "pass" ? "単語一致" : "認識器が応答しない"
    if (to.phase === "drop") return "不一致または再生中の検査失敗"
    return from.played ? "音声と単語を確認" : "不一致なし"
}

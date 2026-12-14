export const title = "再生音の参照が消えたときの判定"

export function state(v) {
    if (!v.muted) return "通常の音声判定を使用"
    if (v.reason === "echo") return "回り込みの音量を記憶"
    if (!v.remaining) return "最後の抑制フレーム"
    return v.quiet ? "無音が続く間は抑制" : "同じ水準の音を抑制"
}

export function step(action, from, to) {
    if (to.reason === "echo") return "参照音とマイク音が一致"
    if (to.reason === "reset") return "録音機器を変更"
    if (to.reason === "user") return "発声を検知または音量が上昇"
    if (!to.muted) return "抑制を解除"
    if (!to.remaining) return "無音が300ミリ秒または抑制が1.5秒に到達"
    return to.quiet ? "無音を観測" : "参照音を取得できず音量は同程度"
}

export const title = "再生音の参照が途切れた後の反射判定"

export function state(v) {
    if (!v.remaining) return "反射の記憶なし"
    if (v.decision === "echo") return "一致した回り込みを抑制"
    return v.unrelated ? "一致しない音を保持" : "反射の時間差を保持"
}

export function step(action) {
    return { Observe: "再生音と反射を確認", Voice: "独立した発話", Silence: "無音・参照なし",
        Mismatch: "異なる音", Periodic: "母音など周期的な音", SharpEcho: "反射の時間差と鋭い相関が一致",
        Clear: "期限切れ・解除", Reset: "機器切り替え" }[action]
}

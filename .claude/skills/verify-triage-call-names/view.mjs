export const title = "呼びかけと送り先"
export function state(v) {
    if (v.phase === "said") return "依頼を受け付ける"
    if (v.phase === "stalled") return "候補が一致せず停止"
    if (v.phase === "review") return "確認待ち"
    if (v.wanted !== v.saved || v.saved !== v.row) return v.phase === "sent" ? "別の候補に送信" : "別の候補で猶予中"
    return v.phase === "sent" ? "選んだ相手に送信" : "選んだ相手で猶予中"
}
export function step(action, from, to) {
    if (action === "Classify") return to.phase === "review" ? "判断を保留" : "送り先を表示"
    if (action === "SwitchDestination") return "送り先を変更"
    if (action === "GraceExpire") return "猶予が終了"
    return "完了"
}

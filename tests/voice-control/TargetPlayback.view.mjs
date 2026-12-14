export const title = "指定欄への操作前に再生音と話者を確認"

export function state(v) {
    if (v.phase === "eligible") return "宛先と本文の照合へ"
    if (v.phase === "held") return "入力・送信を見送る"
    if (v.source === "unverified") return "音源を確認できない"
    const part = v.phase === "address" ? "宛先の発話" : "本文の発話"
    return v.played ? part + "・再生音あり" : part
}

export function step(action, from, to) {
    if (action === "Finish") {
        if (to.phase === "eligible") return "操作の条件を満たした"
        return to.lost ? "音源が不明" : "登録話者を確認できない"
    }
    return { Render: "再生音を検出", Silence: "無音", Gap: "参照が途切れた区間に発声", Addressed: "宛先を認識",
        Rearm: "次の発話または開始キー" }[action]
}

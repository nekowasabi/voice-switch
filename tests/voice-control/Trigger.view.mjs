export const title = "起動語と停止語による録音と HUD の変化"
const candidate = v => v.check === "heard" || v.check === "ready"

function fault(v) {
    if (v.cause === "oldKey") return "前の録音の終了キーで停止"
    if (v.mode === "wait" && v.hud !== "wait") return "起動語の受理を表示しない"
    if (v.cause === "shortcut" && v.mode === "record") return "開始キーより前の音を本文に使用"
    if (v.cause === "onset" && v.mode !== "preview") return "発声の候補だけで自動録音を確定"
    if (v.cause === "generation") return "古いマイクの判定を使用"
    if (v.cause === "prefix" || v.cause === "midword") return "語末の確認前に起動"
    if (v.hud === "processing" && v.mode !== "ended") return "停止確定前に処理中を表示"
    if (v.mode !== "ended") return
    if (v.cause === "ready") return v.samples === 1 ? undefined : "本文の切り取り位置がずれた"
    return {
        session: "別の録音の判定で停止", sequence: "更新前の判定で停止",
        speech: "発声再開後に停止", quoted: "引用で誤停止", cancel: "取り消し後に停止を確定",
    }[v.cause]
}

export function state(v) {
    const problem = fault(v)
    if (problem) return problem
    if (v.mode === "idle") {
        if (v.probe === "held") return "起動語の後の間を待つ"
        if (v.probe === "obsolete") return "マイク切替前の判定待ち"
        return "起動語を待ち受け"
    }
    if (v.mode === "wait") return "起動して白いマイクで本文待ち"
    if (v.mode === "preview") return "声を検出して灰色の波形を表示"
    if (v.mode === "pending") return "自動録音中で単語と話者の確認待ち"
    if (v.mode === "ended") return "停止確定で処理中の表示"
    if (v.hud === "stopping") return "停止候補を橙の四角で示して録音継続"
    return v.mode === "record" ? "音声入力の赤い点" : "自動録音は確認後に青い点"
}

export function step(action, from, to) {
    if (fault(to)) return "判定を反映"
    if (action === "Probe") return "起動語の早期判定を開始"
    if (action === "Preview") return "発声の候補を検出"
    if (action === "Shortcut") return "開始キーで新しい本文を待つ"
    if (action === "FinishKey") return from.mode === "wait" ? "終了キーで空の録音を破棄" : "終了キーで録音を確定"
    if (action === "ConfirmAuto") return "自動録音を確認"
    if (action === "Escape") return "取り消しを受け付ける"
    if (action === "Silence") return "判定待ちの無音が続く"
    if (action === "Submit" && !candidate(from))
        return from.check === "running" ? "新しい判定に差し替え" : "停止語の判定を開始"
    if (action === "Resume" && !candidate(from)) return "発声再開で前の判定を無効化"
    if (action === "Result" && !candidate(to))
        return to.check === "quoted" ? "停止語の後に本文が続く" : "停止語に該当しない"
    if (action === "Cut" && from.mode === to.mode)
        return from.late !== to.late ? "古い判定を破棄" : "停止を見送る"
    if (to.probe === "obsolete") return "早期判定中にマイクを変更"
    if (from.probe === "obsolete") return "旧世代の判定を破棄"
    if (to.probe === "held" && action === "Wake") return "長い語と先頭が一致または発声中"
    if (action === "Wake" && from.mode === to.mode && from.probe !== "held") return "起動語に該当しない"
    if (from.probe === "held" && from.mode === to.mode && to.probe === "none") return "発声再開またはマイク変更"
    if (to.mode === "idle") {
        if (from.mode === "ended") return "表示終了"
        if (candidate(from)) return "取り消しまたはマイク変更"
        return from.mode === "wait" || from.mode === "record" ? "無音・取り消し・マイク変更" : "無音またはマイク変更"
    }
    if (to.mode === "ended") return "現在の録音で停止を確定"
    if (to.mode === "wait") return from.mode === "idle" && from.probe === "held" ? "十分な無音を確認" : "起動語が単独で確定"
    if (candidate(to)) return "停止語を検出"
    if (candidate(from)) return "発話が続くか判定を更新"
    if (action === "Wake") return "起動語に本文が続く"
    return to.mode === "pending" ? "自動録音の開始条件を満たす" : "本文が始まる"
}

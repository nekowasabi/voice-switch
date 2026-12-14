export const title = "発話時の入力欄とペインの固定"

const states = {
    idle: "待ち受け", recording: "発話を録音", check: "入力先を照合",
    tmuxPaste: "記録したペインを確認", tmuxEnter: "ペインに貼り付け済み",
    activate: "記録したアプリを前面へ", wait: "入力欄のフォーカスを確認",
    post: "貼り付け直前に再確認", enter: "入力欄に貼り付け済み",
    done: "完了", withheld: "貼り付け後の送信を中止", fallback: "貼り付けを見送り本文を保持",
}

export const state = v => states[v.pc]
export function step(action, from, to) {
    if (to.pc === "withheld") return "送信の撤回または録音の無効化"
    if (to.pc === "fallback") {
        if (action === "Check") return "保護された欄またはペインを特定できない"
        if (action === "TmuxPaste") return "対象が閉じた"
        return "入力先が変わった"
    }
    if (action === "Check") return to.kind === "tmux" ? "ペインが一意" : "通常の入力欄"
    return {
        SwitchApp: "アプリを切替", FocusField: "別の入力欄に移動", SwitchPane: "ペインを切替",
        ClosePane: "ペインを閉じる", Finished: "終了",
        Wake: "起動語で入力先を記録", TextReady: "本文が確定",
        TmuxPaste: "指定IDに貼り付け", TmuxEnter: "許可された場合のみReturn",
        Activate: "前面化を要求", Wait: "前面の欄が一致",
        Post: "直前まで一致", Enter: "対象が変わらず許可された場合のみReturn",
    }[action]
}

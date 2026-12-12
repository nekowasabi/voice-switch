/// Every HUD glyph, drawn as a vector path so the HUD no longer depends on emoji artwork. Windows DictationHud.cs
/// mirrors these names and shapes; only the drawing code differs per platform.
public enum HUDLabel: String, CaseIterable, Sendable {
    case followup, waiting, recording, autoRecording, processing, done, failed, saved, paused, resumed
}

/// The listener's dictation phase. `stopping`: a stop word was heard and the dictation is waiting the moment that confirms it.
/// `autoRecording`: an automatic (no wake word) recording, drawn blue so it reads apart from one the user started.
public enum DictationPhase: CaseIterable, Sendable { case idle, waiting, recording, autoRecording, stopping, ended, followup }

/// What superwhisper is doing with a recording, beside the listener's own phase.
public enum DeliveryState: CaseIterable, Sendable { case recording /* superwhisper's own mic recording */, processing, done, failed, saved }

// Why: the earlier handoff can still change the HUD after the next recording was dropped.
package func menuBarStatus(listening: Bool, reviewCount: Int, retry: Bool) -> (title: String, accessibility: String) {
    let warning = retry ? " 続けて話した分は未送信。\(listening ? "処理後" : "再開後")にもう一度" : ""
    let title = (listening ? "🔔" : "🔕") + (reviewCount == 0 ? "" : " \(reviewCount)")
    let status = listening ? "voice-switch: 待ち受け中" : "voice-switch: 停止中"
    return (title + warning, status + (reviewCount == 0 ? "" : "、確認が要る依頼 \(reviewCount) 件") + warning)
}

/// What the HUD shows: a glyph and the seconds until it hides on its own (nil holds until the next state), or nil when hidden.
/// A notice (pause/resume) shows for 1 s over whatever the phase and delivery would show.
public func hudView(phase: DictationPhase, delivery: DeliveryState?, notice: HUDLabel?) -> (label: HUDLabel, expiry: Double?)? {
    if let notice { return (notice, 1) }
    return switch (phase, delivery) {
    case (.waiting, _): (.waiting, nil)
    // The same glyph a confirmed stop shows, so the user sees the stop word land the moment it is recognized.
    case (.stopping, _): (.processing, nil)
    case (.autoRecording, _): (.autoRecording, nil)
    case (.recording, _), (_, .recording?): (.recording, nil)
    case (_, .processing?): (.processing, nil)
    case (_, .failed?): (.failed, 3)
    case (_, .done?): (.done, 1)
    case (_, .saved?): (.saved, 1.5)
    // A short recording dropped before its handoff never reports a delivery.
    case (.ended, nil): (.processing, 1.5)
    case (.followup, nil): (.followup, nil)
    case (.idle, nil): nil
    }
}

import Foundation

package struct MacDictationSession {
    private var clock = 0
    private var followupUntil = 0
    private var otherSpeakerCooldownUntil = 0
    private var samplesSinceStopCheck = 0
    package private(set) var recent: [Float] = []
    // Voiced frames are joined across gaps up to the hangover, which the VAD alone splits into short runs.
    private var speechFrames = 0
    private var gapFrames = 0
    private var phraseEnergy = 0
    private var phraseHAL = 0
    private var phraseVoice = 0
    private var phraseJointVoice = 0
    private var phrasePeak: Float = 0
    // The last reason this phrase did not open a session, or empty once logged.
    package var phraseOutcome = ""
    // A phrase started while another app held the mic still belongs to that app if it releases the mic mid-phrase.
    package var phraseForOtherApp = false
    // The voice activity gate can need more than one sentence to reach minVoiceSeconds.
    private var phraseHeldByVoice = false
    private var heldPhrase: (samples: [Float], until: Int)?

    package init() {}

    package var inFollowupWindow: Bool { clock < followupUntil }
    package var inOtherSpeakerCooldown: Bool { clock < otherSpeakerCooldownUntil }

    package mutating func advance(sampleCount: Int) {
        clock += sampleCount
    }

    package mutating func armOtherSpeakerCooldown(ms: Int = 1500) {
        otherSpeakerCooldownUntil = clock + Int(rate) * ms / 1000
    }

    package mutating func clearOtherSpeakerCooldown() {
        otherSpeakerCooldownUntil = 0
    }

    package mutating func armFollowup(isAutomatic: Bool, hasAction: Bool, options: NoWakeWordConfig?) {
        if !isAutomatic && !hasAction, let options, options.followup == true, options.valid {
            followupUntil = clock + Int(rate) * (options.followupMs ?? 8000) / 1000
        }
    }

    package mutating func clearFollowup() {
        followupUntil = 0
    }

    package mutating func advanceStopCheck(sampleCount: Int) {
        samplesSinceStopCheck += sampleCount
    }

    package mutating func resetStopCheck() {
        samplesSinceStopCheck = 0
    }

    package func stopCutCount(_ cut: Int, sampleCount: Int) -> Int {
        min(cut + samplesSinceStopCheck, sampleCount)
    }

    package var hasSpeech: Bool { speechFrames > 0 }

    package mutating func noteSpeech(energy: Bool, hal: Bool, voice: Bool, rms: Float) {
        if !hasSpeech {
            phraseEnergy = 0
            phraseHAL = 0
            phraseVoice = 0
            phraseJointVoice = 0
            phrasePeak = 0
            phraseForOtherApp = false
        }
        speechFrames += 1
        gapFrames = 0
        if energy { phraseEnergy += 1 }
        if hal { phraseHAL += 1 }
        if voice { phraseVoice += 1 }
        if voice && hal { phraseJointVoice += 1 }
        phrasePeak = max(phrasePeak, rms)
    }

    package mutating func noteGap(rms: Float) {
        gapFrames += 1
        phrasePeak = max(phrasePeak, rms)
    }

    package func phraseGapExpired(hangoverMs: Int?) -> Bool {
        gapFrames > frames(ms: hangoverMs ?? 300)
    }

    /// Require 90 ms of agreement on the same frames. Separate bursts of HAL and Silero are not joint evidence.
    package func heardVoice(halRequired: Bool) -> Bool {
        let need = frames(ms: 90)
        return hasSpeech && (halRequired ? phraseJointVoice : phraseVoice) >= need
    }

    /// Gate for opening an automatic dictation: 90 ms of Silero(+HAL) voice when Silero is available,
    /// falling back to `minSpeechMs` of energy/HAL speech otherwise.
    package func readyForAutomaticStart(halRequired: Bool, sileroAvailable: Bool, minSpeechMs: Int?) -> Bool {
        if sileroAvailable { return heardVoice(halRequired: halRequired) }
        return hasReachedMinimumSpeech(minSpeechMs)
    }

    /// A bare word can leave HAL on. During the chime, require voice and energy together so a
    /// short reply is not lost to the entire 600 ms mute window.
    package static func startsBody(energy: Bool, hal: Bool, voice: Bool?, chime: Bool) -> Bool {
        if chime { return energy && voice == true }
        return energy || (hal && voice != false)
    }

    package func hasReachedMinimumSpeech(_ minSpeechMs: Int?) -> Bool {
        speechFrames >= frames(ms: minSpeechMs ?? 300)
    }

    package mutating func clearSpeech() {
        speechFrames = 0
    }

    package mutating func clearRecentSpeech() {
        recent.removeAll()
        clearSpeech()
    }

    package mutating func appendRecent(_ samples: [Float], prerollMs: Int?) {
        recent += samples
        // A live phrase is kept so an automatic session that starts late still records it from the beginning.
        // ponytail: capped at 10 s of audio; a longer phrase keeps only its tail.
        let keep = hasSpeech ? Int(rate) * 10 : frames(ms: prerollMs ?? 300) * frameLen + frameLen
        if recent.count > keep { recent.removeFirst(recent.count - keep) }
    }

    package func phraseLog(outcome: String, threshold: Float) -> String {
        let ms = { (n: Int) in n * frameLen * 1000 / Int(rate) }
        let level = String(format: "peakRms=%.4f threshold=%.4f", locale: Locale(identifier: "en_US_POSIX"), phrasePeak, threshold)
        return "voice: phrase voicedMs=\(ms(speechFrames)) energyMs=\(ms(phraseEnergy)) halMs=\(ms(phraseHAL)) \(level) -> \(outcome)"
    }

    package mutating func holdPhraseForVoice() {
        phraseHeldByVoice = true
    }

    package mutating func finishIdlePhrase() {
        // ponytail: one held phrase for 5 s; a third sentence before the gate opens drops the first.
        if phraseHeldByVoice { heldPhrase = (recent, clock + Int(rate) * 5) }
        clearSpeech()
        phraseHeldByVoice = false
    }

    package mutating func takeHeldPhrase() -> [Float] {
        let samples = heldPhrase.flatMap { clock < $0.until ? $0.samples : nil } ?? []
        heldPhrase = nil
        phraseHeldByVoice = false
        return samples
    }
}

import Foundation

public struct PlaybackEchoConfig: Equatable, Sendable {
    public var blockSize: Int
    public var fftSize: Int
    public var partitions: Int
    public var maxDelaySamples: Int
    public var stepSize: Float
    public var regularization: Float
    public var leak: Float
    public var dtdCorrThreshold: Float
    public var dtdRatioThreshold: Float
    public var dtdHangoverFrames: Int
    public var resOverSub: Float
    public var resMinGain: Float
    public var silenceRefRms: Float
    public var silenceHangoverFrames: Int
    public var enabled: Bool

    public init(
        blockSize: Int = 256,
        fftSize: Int = 512,
        partitions: Int = 16,
        maxDelaySamples: Int = 4800,
        stepSize: Float = 0.35,
        regularization: Float = 0.25,
        leak: Float = 0.9985,
        dtdCorrThreshold: Float = 0.45,
        dtdRatioThreshold: Float = 1.6,
        dtdHangoverFrames: Int = 10,
        resOverSub: Float = 4.0,
        resMinGain: Float = 0.01,
        silenceRefRms: Float = 0.001,
        silenceHangoverFrames: Int = 10,
        enabled: Bool = true
    ) {
        self.blockSize = blockSize
        self.fftSize = fftSize
        self.partitions = partitions
        self.maxDelaySamples = maxDelaySamples
        self.stepSize = stepSize
        self.regularization = regularization
        self.leak = leak
        self.dtdCorrThreshold = dtdCorrThreshold
        self.dtdRatioThreshold = dtdRatioThreshold
        self.dtdHangoverFrames = dtdHangoverFrames
        self.resOverSub = resOverSub
        self.resMinGain = resMinGain
        self.silenceRefRms = silenceRefRms
        self.silenceHangoverFrames = silenceHangoverFrames
        self.enabled = enabled
    }

    public static let `default` = PlaybackEchoConfig()
}

public struct EchoFrameResult: Sendable {
    public let cleaned: [Float]
    public let vadAudio: [Float]
    public let playbackActive: Bool
    public let playbackSuppressed: Bool
    public let doubleTalk: Bool
    public let refRms: Float
    public let micRms: Float
    public let residualRms: Float
    public let erleDb: Float
    public let delaySamples: Int

    package var speechInput: (detection: [Float], recording: [Float]) {
        guard playbackSuppressed else { return (vadAudio, cleaned) }
        // Why: dropping the frame shifts the speech timestamps used to cut a stop word.
        let silence = [Float](repeating: 0, count: cleaned.count)
        return (silence, silence)
    }

    public init(
        cleaned: [Float],
        vadAudio: [Float],
        playbackActive: Bool,
        playbackSuppressed: Bool,
        doubleTalk: Bool,
        refRms: Float,
        micRms: Float,
        residualRms: Float,
        erleDb: Float,
        delaySamples: Int
    ) {
        self.cleaned = cleaned
        self.vadAudio = vadAudio
        self.playbackActive = playbackActive
        self.playbackSuppressed = playbackSuppressed
        self.doubleTalk = doubleTalk
        self.refRms = refRms
        self.micRms = micRms
        self.residualRms = residualRms
        self.erleDb = erleDb
        self.delaySamples = delaySamples
    }
}

/// Partitioned Block Frequency-Domain Adaptive Filter (PBFDAF) with GCC delay tracking
/// and 50% overlap-add spectral residual echo suppression, implemented in pure Swift.
public struct PlaybackEchoCanceller: Sendable {
    public var config: PlaybackEchoConfig
    package private(set) var independent = false

    private let blockSize: Int
    private let fftSize: Int
    private let halfBins: Int
    private let partitions: Int
    private let historyCap = 12800 // 800 ms at 16 kHz
    private let gccSize = 8192     // 512 ms FFT for linear cross-correlation

    private var refHistory: [Float] = []
    private var micHistory: [Float] = []
    private var micPending: [Float] = []
    private var refPending: [Float] = []
    private var outCleaned: [Float] = []
    private var outVad: [Float] = []

    // Overlap-save / Overlap-add buffers
    private var refDelayedOverlap: [Float]
    private var resOverlap: [Float]
    private var estOverlap: [Float]
    private var olaTail: [Float]

    // Frequency-domain state: [partition][bin]
    private var xSpecRe: [[Float]]
    private var xSpecIm: [[Float]]
    private var wRe: [[Float]]
    private var wIm: [[Float]]
    private var totalPower: [Float]
    private var echoSmoothPower: [Float]
    private var xHead = 0

    // Delay tracking
    private static let reflectionSpan = 1440  // 90 ms at 16 kHz, beyond the direct path
    private var echoLags: [Int] = []
    private var recentOffsets: [Int] = []
    private var roomOffsets: [Int] = []
    private var remainingEchoSamples = 0
    private var unrelatedSamples = 0
    private var matchedDelay: Int?
    private var currentDelay = 0
    private var delayLocked = false
    private var candidateDelay = 0
    private var candidateHits = 0
    private var framesSinceGcc = 0

    // Hangover / DTD state
    private var activeHangover = 0
    private var dtdHangover = 0
    private var blocksSinceLock = 0
    private var refEnvPow: Float = 0
    private var gap = ReferenceGap()

    private static let fft512 = Radix2FFT(size: 512)
    private static let fft8192 = Radix2FFT(size: 8192)
    private static let playbackMatch: Float = 0.85
    private static let speechFloor: Float = 0.005
    private static let hann512: [Float] = (0..<512).map { i in
        Float(0.5 - 0.5 * cos(2.0 * Double.pi * Double(i) / 512.0))
    }

    public init(config: PlaybackEchoConfig = .default) {
        self.config = config
        self.blockSize = config.blockSize
        self.fftSize = config.fftSize
        self.halfBins = config.fftSize / 2 + 1
        self.partitions = config.partitions
        self.refDelayedOverlap = [Float](repeating: 0, count: config.blockSize)
        self.resOverlap = [Float](repeating: 0, count: config.blockSize)
        self.estOverlap = [Float](repeating: 0, count: config.blockSize)
        self.olaTail = [Float](repeating: 0, count: config.blockSize)
        self.xSpecRe = [[Float]](repeating: [Float](repeating: 0, count: config.fftSize / 2 + 1), count: config.partitions)
        self.xSpecIm = [[Float]](repeating: [Float](repeating: 0, count: config.fftSize / 2 + 1), count: config.partitions)
        self.wRe = [[Float]](repeating: [Float](repeating: 0, count: config.fftSize / 2 + 1), count: config.partitions)
        self.wIm = [[Float]](repeating: [Float](repeating: 0, count: config.fftSize / 2 + 1), count: config.partitions)
        self.totalPower = [Float](repeating: 1e-4, count: config.fftSize / 2 + 1)
        self.echoSmoothPower = [Float](repeating: 0, count: config.fftSize / 2 + 1)
    }

    public mutating func reset() {
        independent = false
        refHistory.removeAll(keepingCapacity: true)
        micHistory.removeAll(keepingCapacity: true)
        micPending.removeAll(keepingCapacity: true)
        refPending.removeAll(keepingCapacity: true)
        outCleaned.removeAll(keepingCapacity: true)
        outVad.removeAll(keepingCapacity: true)
        refDelayedOverlap = [Float](repeating: 0, count: blockSize)
        resOverlap = [Float](repeating: 0, count: blockSize)
        estOverlap = [Float](repeating: 0, count: blockSize)
        olaTail = [Float](repeating: 0, count: blockSize)
        for p in 0..<partitions {
            for k in 0..<halfBins {
                xSpecRe[p][k] = 0
                xSpecIm[p][k] = 0
                wRe[p][k] = 0
                wIm[p][k] = 0
            }
        }
        totalPower = [Float](repeating: 1e-4, count: halfBins)
        echoSmoothPower = [Float](repeating: 0, count: halfBins)
        xHead = 0
        echoLags = []
        recentOffsets = []
        roomOffsets = []
        remainingEchoSamples = 0
        unrelatedSamples = 0
        matchedDelay = nil
        currentDelay = 0
        delayLocked = false
        candidateDelay = 0
        candidateHits = 0
        framesSinceGcc = 0
        activeHangover = 0
        dtdHangover = 0
        blocksSinceLock = 0
        refEnvPow = 0
        gap = ReferenceGap()
    }

    package mutating func resetForMissingReference() {
        // Why: a stalled tap invalidates samples and filter weights, but not the level of the echo just heard.
        let recent = gap
        reset()
        gap = recent
    }

    package mutating func resetForOutputChange() {
        // Why: Only the recent render can still reach the mic. Never carry mic samples or filter weights across devices.
        let keep = delayLocked && activeHangover > 0 ? config.maxDelaySamples : 0
        let previous = Array(refHistory.suffix(keep))
        reset()
        refHistory = previous
    }

    private struct ReferenceGap {
        var peak: Float = 0
        var remaining = 0
        var quiet = 0
        var holding = false

        mutating func suppress(_ frame: EchoFrameResult, matched: Bool, audible: Bool, voice: Bool) -> Bool {
            let count = frame.cleaned.count
            guard !voice, count > 0 else { self = ReferenceGap(); return false }
            quiet = frame.micRms < speechFloor ? min(4800, quiet + count) : 0
            // Why: the tap can pad a stalled callback with silence. A spurious double-talk estimate then erased the last match.
            if frame.playbackActive && (audible || frame.playbackSuppressed) && (!holding || matched) {
                guard frame.playbackSuppressed && matched else { self = ReferenceGap(); return false }
                if audible { peak = max(peak, frame.micRms) }
                remaining = quiet < 4800 ? 24000 : 0
                holding = false
                return false
            }
            // Why: stopping reference callbacks during a sentence used to expose the video as a new voice.
            // Release on a 3 dB rise, 300 ms of silence, or 1.5 s without a fresh match at 16 kHz.
            guard remaining > 0, peak >= speechFloor, frame.micRms * frame.micRms <= 2 * peak * peak else {
                self = ReferenceGap()
                return false
            }
            remaining = quiet >= 4800 ? 0 : remaining - count
            holding = true
            return true
        }
    }

    public mutating func process(mic: [Float], ref: [Float], voice: Bool = false) -> EchoFrameResult {
        independent = false
        remainingEchoSamples = max(0, remainingEchoSamples - mic.count)
        if remainingEchoSamples == 0 { roomOffsets = [] }
        let frame = cancel(mic: mic, ref: ref)
        let audible = frame.refRms >= config.silenceRefRms
        // Why: a quiet word can begin while the last playback samples are still reaching the mic.
        // Do not use a constant input level or a prediction beyond the last real reference as evidence.
        let overlap = frame.playbackActive && !audible && !frame.playbackSuppressed && delayLocked
            && refHistory.suffix(matchedDelay ?? 0).contains { abs($0) > config.silenceRefRms }
            && mic.contains { $0 > Self.speechFloor } && mic.contains { $0 < -Self.speechFloor }
        if voice || (independent && !audible && Self.rms(frame.vadAudio) >= Self.speechFloor) {
            remainingEchoSamples = 0
        }
        // Why: a missing reference cannot prove a new voice. Retain possible speech for a recording already in progress.
        if !audible && !voice { independent = false }
        guard gap.suppress(frame, matched: delayLocked && matchedDelay != nil, audible: audible || overlap, voice: voice)
                || (remainingEchoSamples > 0 && ref.count == mic.count && !frame.playbackActive && repeatedEcho(frame)) else {
            return frame
        }
        independent = false
        return EchoFrameResult(cleaned: frame.cleaned, vadAudio: frame.vadAudio, playbackActive: true,
                               playbackSuppressed: true, doubleTalk: false, refRms: frame.refRms,
                               micRms: frame.micRms, residualRms: frame.residualRms, erleDb: frame.erleDb, delaySamples: frame.delaySamples)
    }

    private mutating func cancel(mic: [Float], ref: [Float]) -> EchoFrameResult {
        let count = mic.count
        let micRms = Self.rms(mic)
        let refRms = Self.rms(ref)
        guard config.enabled, count > 0, ref.count == count else {
            return EchoFrameResult(
                cleaned: mic, vadAudio: mic, playbackActive: false, playbackSuppressed: false,
                doubleTalk: false, refRms: refRms, micRms: micRms, residualRms: micRms, erleDb: 0, delaySamples: 0
            )
        }

        refHistory.append(contentsOf: ref)
        if refHistory.count > historyCap {
            refHistory.removeFirst(refHistory.count - historyCap)
        }
        micHistory.append(contentsOf: mic)
        if micHistory.count > historyCap {
            micHistory.removeFirst(micHistory.count - historyCap)
        }
        let rPow = refRms * refRms
        refEnvPow = max(rPow, refEnvPow * 0.96)

        if refRms >= config.silenceRefRms {
            activeHangover = config.silenceHangoverFrames
        } else if activeHangover > 0 {
            activeHangover -= 1
        }

        if refRms >= config.silenceRefRms, delayLocked, matchedDelay != nil, echoLags.count > 1 {
            recentOffsets = Self.reflectionOffsets(echoLags)
            for offset in roomOffsets where !recentOffsets.contains(offset) { recentOffsets.append(offset) }
            remainingEchoSamples = 24000 // 1.5 s at 16 kHz
            unrelatedSamples = 0
        }
        let window = 2400
        if refHistory.count > micHistory.count && micHistory.count - count >= config.maxDelaySamples {
            refHistory.removeFirst(refHistory.count - micHistory.count)
        }
        if activeHangover == 0 {
            let tail = refHistory.count > micHistory.count && micRms >= Self.speechFloor
                && nearEndEvidence(win: min(count, window)) == .none
            matchedDelay = nil
            micPending.removeAll(keepingCapacity: true)
            refPending.removeAll(keepingCapacity: true)
            outCleaned.removeAll(keepingCapacity: true)
            outVad.removeAll(keepingCapacity: true)
            resOverlap = [Float](repeating: 0, count: blockSize)
            estOverlap = [Float](repeating: 0, count: blockSize)
            olaTail = [Float](repeating: 0, count: blockSize)
            dtdHangover = 0
            return EchoFrameResult(
                cleaned: mic, vadAudio: mic, playbackActive: tail, playbackSuppressed: tail,
                doubleTalk: false, refRms: refRms, micRms: micRms, residualRms: micRms, erleDb: 0, delaySamples: currentDelay
            )
        }

        framesSinceGcc += 1

        let gccInterval = delayLocked ? 25 : 3
        if refRms >= config.silenceRefRms, framesSinceGcc >= gccInterval,
           micHistory.count >= window + config.maxDelaySamples {
            framesSinceGcc = 0
            if let lag = gccLag(win: window) { updateDelay(lag) }
        }

        let evidence = micRms >= Self.speechFloor ? nearEndEvidence(win: min(count, window)) : .none
        micPending.append(contentsOf: mic)
        refPending.append(contentsOf: ref)

        let continuing = dtdHangover > 0
        var anyDoubleTalk = false
        while micPending.count >= blockSize && refPending.count >= blockSize {
            let mBlock = Array(micPending.prefix(blockSize))
            let rBlock = Array(refPending.prefix(blockSize))
            micPending.removeFirst(blockSize)
            refPending.removeFirst(blockSize)

            let refOffsetFromEnd = refPending.count + blockSize + currentDelay
            let dBlock: [Float]
            if refHistory.count >= refOffsetFromEnd + blockSize {
                let start = refHistory.count - refOffsetFromEnd
                dBlock = Array(refHistory[start ..< start + blockSize])
            } else {
                dBlock = rBlock
            }

            let dt = processBlock(micBlock: mBlock, delayedRefBlock: dBlock, evidence: evidence, continuing: continuing)
            if dt { anyDoubleTalk = true }
        }

        let cleaned: [Float]
        let vadAudio: [Float]
        if outCleaned.count >= count {
            cleaned = Array(outCleaned.prefix(count))
            vadAudio = Array(outVad.prefix(count))
            outCleaned.removeFirst(count)
            outVad.removeFirst(count)
        } else {
            let pad = count - outCleaned.count
            cleaned = [Float](repeating: 0, count: pad) + outCleaned
            vadAudio = [Float](repeating: 0, count: pad) + outVad
            outCleaned.removeAll(keepingCapacity: true)
            outVad.removeAll(keepingCapacity: true)
        }

        let resRms = Self.rms(cleaned)
        let erle: Float = (micRms > 1e-6 && resRms > 1e-7)
            ? max(-20, min(60, 20 * log10(micRms / resRms)))
            : 0
        let suppressed = !anyDoubleTalk

        return EchoFrameResult(
            cleaned: cleaned,
            vadAudio: vadAudio,
            playbackActive: true,
            playbackSuppressed: suppressed,
            doubleTalk: anyDoubleTalk,
            refRms: refRms,
            micRms: micRms,
            residualRms: resRms,
            erleDb: erle,
            delaySamples: currentDelay
        )
    }

    private static func reflectionOffsets(_ lags: [Int]) -> [Int] {
        guard let first = lags.first else { return [] }
        return lags.dropFirst().map { abs($0 - first) }.filter { $0 >= 160 } // At least 10 ms apart at 16 kHz.
    }

    // Why: the timing between the direct and reflected copies can survive a stalled reference.
    // A periodic voice also correlates at that lag. Check for a sharp peak at both one and four samples away.
    private mutating func repeatedEcho(_ frame: EchoFrameResult) -> Bool {
        guard frame.micRms >= Self.speechFloor else { return false }
        let start = micHistory.count - Self.reflectionSpan
        func correlation(_ lag: Int) -> Float {
            var left: Float = 0, right: Float = 0, dot: Float = 0
            for i in start..<micHistory.count {
                let j = i - lag
                let x = micHistory[i] - 2 * micHistory[i - 1] + micHistory[i - 2]
                let y = micHistory[j] - 2 * micHistory[j - 1] + micHistory[j - 2]
                left += x * x
                right += y * y
                dot += x * y
            }
            return left * right > 1e-12 ? abs(dot) / sqrt(left * right) : 0
        }
        for offset in recentOffsets where start >= offset + 6 {
            let peak = correlation(offset)
            if peak >= 0.22,
               peak - (correlation(offset - 4) + correlation(offset + 4)) / 2 >= 0.11,
               peak - (correlation(offset - 1) + correlation(offset + 1)) / 2 >= 0.06 {
                unrelatedSamples = 0
                return true
            }
        }
        unrelatedSamples += frame.cleaned.count
        if unrelatedSamples >= 2 * Self.reflectionSpan { remainingEchoSamples = 0 }
        return false
    }

    private mutating func gccLag(win: Int) -> Int? {
        let rLen = min(gccSize, min(refHistory.count, win + config.maxDelaySamples + Self.reflectionSpan))
        let mSlice = Array(micHistory.suffix(win))
        let rSlice = Array(refHistory.suffix(rLen))

        var mRe = [Float](repeating: 0, count: gccSize)
        var mIm = [Float](repeating: 0, count: gccSize)
        var rRe = [Float](repeating: 0, count: gccSize)
        var rIm = [Float](repeating: 0, count: gccSize)

        for i in 0..<win {
            let prev = i > 0 ? mSlice[i - 1] : 0
            mRe[i] = mSlice[i] - 0.95 * prev
        }
        for i in 0..<rLen {
            let prev = i > 0 ? rSlice[i - 1] : 0
            rRe[i] = rSlice[i] - 0.95 * prev
        }

        Self.fft8192.forward(re: &mRe, im: &mIm)
        Self.fft8192.forward(re: &rRe, im: &rIm)

        var pRe = [Float](repeating: 0, count: gccSize)
        var pIm = [Float](repeating: 0, count: gccSize)
        for k in 0..<gccSize {
            let re = mRe[k] * rRe[k] + mIm[k] * rIm[k]
            let im = mIm[k] * rRe[k] - mRe[k] * rIm[k]
            let mag = sqrt(re * re + im * im)
            let w = sqrt(mag) + 1e-6
            pRe[k] = re / w
            pIm[k] = im / w
        }
        Self.fft8192.inverse(re: &pRe, im: &pIm)

        let baseShift = rLen - win
        var bestLag = 0
        var bestVal: Float = 0
        var absSum: Double = 0
        var count = 0
        for lag in 0...min(config.maxDelaySamples, rLen - 1) {
            let idx = (lag - baseShift + gccSize) % gccSize
            let v = abs(pRe[idx])
            absSum += Double(v)
            count += 1
            if v > bestVal {
                bestVal = v
                bestLag = lag
            }
        }
        let meanAbs = Float(absSum / Double(max(1, count)))
        let confidence = meanAbs > 0 ? bestVal / meanAbs : 0

        guard confidence >= 3.5 else { return nil }
        if confidence > 5 {
            // Why: the loudest path alone can leave delayed copies that sound like a second speaker.
            let left = max(0, bestLag - Self.reflectionSpan)
            let right = min(bestLag + Self.reflectionSpan, rLen - 1)
            var lags = [bestLag]
            while lags.count < 4 {
                var next: Int?
                var peak = bestVal * 0.2
                for lag in left...right {
                    let value = abs(pRe[(lag - baseShift + gccSize) % gccSize])
                    if value > peak && lags.allSatisfy({ abs($0 - lag) >= 16 }) {
                        next = lag
                        peak = value
                    }
                }
                guard let next else { break }
                lags.append(next)
            }
            if lags.count > 1 {
                // Why: a 30 ms probe can miss a reflection that was clear in the 150 ms delay estimate.
                if win > Self.reflectionSpan { roomOffsets = Self.reflectionOffsets(lags) }
                echoLags = lags
            }
        }
        return bestLag
    }

    private mutating func updateDelay(_ bestLag: Int) {
        // Require 2 consistent GCC hits before initial lock (or re-lock) so startup noise never locks a bogus delay.
        if !delayLocked {
            if abs(bestLag - candidateDelay) <= 128 && candidateHits >= 1 {
                currentDelay = max(0, bestLag - blockSize * 2)
                delayLocked = true
                candidateHits = 0
                blocksSinceLock = 0
                resetFilterOnRelock()
            } else {
                candidateDelay = bestLag
                candidateHits = 1
            }
        } else if abs(bestLag - (currentDelay + blockSize * 2)) > 512 {
            if abs(bestLag - candidateDelay) <= 128 {
                candidateHits += 1
                if candidateHits >= 2 {
                    currentDelay = max(0, bestLag - blockSize * 2)
                    candidateHits = 0
                    blocksSinceLock = 0
                    resetFilterOnRelock()
                }
            } else {
                candidateDelay = bestLag
                candidateHits = 1
            }
        } else {
            // Keep locked delay fixed so PBFDAF weights stay aligned and track minor drift smoothly
            candidateHits = 0
        }
    }

    private mutating func resetFilterOnRelock() {
        // Why: A delay change invalidates render history and weights. Pending microphone samples still carry speech.
        for p in 0..<partitions {
            for k in 0..<halfBins {
                wRe[p][k] = 0; wIm[p][k] = 0
                xSpecRe[p][k] = 0; xSpecIm[p][k] = 0
            }
        }
        refDelayedOverlap = [Float](repeating: 0, count: blockSize)
        echoSmoothPower = [Float](repeating: 0, count: halfBins)
    }

    private enum NearEndEvidence { case none, mixed, independent }

    // Why: Check the actual reference while the adaptive filter catches up with volume or delay changes.
    private mutating func nearEndEvidence(win: Int) -> NearEndEvidence {
        func correlation(_ lag: Int, count: Int) -> Float? {
            var dot = 0.0, micPower = 0.0, refPower = 0.0, coveredPower = 0.0
            for i in 1...count {
                let mic = Double(micHistory[micHistory.count - i])
                let j = refHistory.count - i - lag
                let ref = j >= 0 ? Double(refHistory[j]) : 0
                if ref != 0 { coveredPower += mic * mic }
                dot += mic * ref
                micPower += mic * mic
                refPower += ref * ref
            }
            guard refPower > 0, micPower > 0 else { return nil }
            let full = Float(abs(dot) / sqrt(micPower * refPower))
            // Why: Ignore padding only after a full-frame match. A single click otherwise always scores 1.
            guard delayLocked, lag == matchedDelay, full >= config.dtdCorrThreshold, coveredPower > 0 else { return full }
            return Float(abs(dot) / sqrt(coveredPower * refPower))
        }
        let cached = matchedDelay ?? 0
        let previous = correlation(cached, count: win)
        // Zero padding in a known echo path cannot establish a new voice. Keep ongoing speech.
        if previous == nil && delayLocked && dtdHangover == 0 { return .none }
        var best = previous ?? 0
        if best >= Self.playbackMatch {
            matchedDelay = cached
            return .none
        }
        if matchesReflections(win) { return .none }
        if let lag = gccLag(win: win), let current = correlation(lag, count: win) {
            if current >= Self.playbackMatch || matchesReflections(win) {
                matchedDelay = lag
                return .none
            }
            // Why: a vowel can match a different delayed vowel for one frame. Verify the new path across both frames.
            if delayLocked, matchedDelay != nil, dtdHangover > 0, abs(lag - cached) > 512,
               current >= config.dtdCorrThreshold, micHistory.count >= 2 * win {
                best = max(best, correlation(lag, count: 2 * win) ?? current)
            } else {
                best = max(best, current)
            }
        }
        return best < config.dtdCorrThreshold ? .independent : .mixed
    }

    private func matchesReflections(_ win: Int) -> Bool {
        guard !echoLags.isEmpty else { return false }
        func matches(_ count: Int) -> Bool {
            guard micHistory.count >= count else { return false }
            var error = Array(micHistory.suffix(count))
            let power = error.reduce(Float(0)) { $0 + $1 * $1 }
            guard power > 1e-8 else { return false }
            for lag in echoLags { removeReference(lag, from: &error) }
            return error.reduce(Float(0)) { $0 + $1 * $1 } < power * (1 - Self.playbackMatch * Self.playbackMatch)
        }
        // Why: a new reflection can span multiple frames. During speech a longer window masks quiet consonants.
        return matches(min(win, 480)) || (dtdHangover == 0 && matches(1200))
    }

    private func removeReference(_ lag: Int, from error: inout [Float], pending: Int = 0,
                                 power: Double = 0, threshold: Float = 0) {
        let first = refHistory.count - pending - error.count - lag
        guard first >= 0 else { return }
        var refPower = 0.0, dot = 0.0
        for i in error.indices {
            let ref = Double(refHistory[first + i])
            refPower += ref * ref
            dot += Double(error[i]) * ref
        }
        guard refPower > 1e-8, dot * dot > refPower * power * Double(threshold * threshold) else { return }
        // Why: regularize the recorded signal with residual power so a loud near voice cannot drive the echo gain.
        let gain = Float(dot / (refPower + power))
        for i in error.indices { error[i] -= gain * refHistory[first + i] }
    }

    private func suppressResidualEcho(_ error: inout [Float], power: Double) {
        guard delayLocked, let matchedDelay else { return }
        // Why: sample clocks can drift by a fraction of a sample. The residual then straddles adjacent taps.
        for offset in [0, -1, 1] where matchedDelay + offset >= 0 {
            removeReference(matchedDelay + offset, from: &error, pending: refPending.count, power: power, threshold: 0.30)
        }
        guard let direct = echoLags.first, abs(direct - matchedDelay) <= 16 else { return }
        for lag in echoLags where abs(lag - matchedDelay) >= 16 {
            removeReference(lag, from: &error, pending: refPending.count, power: power, threshold: 0.35)
        }
    }

    private mutating func processBlock(micBlock: [Float], delayedRefBlock: [Float], evidence: NearEndEvidence, continuing: Bool) -> Bool {
        var refTime = [Float](repeating: 0, count: fftSize)
        var refIm = [Float](repeating: 0, count: fftSize)
        for i in 0..<blockSize {
            refTime[i] = refDelayedOverlap[i]
            refTime[blockSize + i] = delayedRefBlock[i]
        }
        refDelayedOverlap = delayedRefBlock

        Self.fft512.forward(re: &refTime, im: &refIm)
        for k in 0..<halfBins {
            xSpecRe[xHead][k] = refTime[k]
            xSpecIm[xHead][k] = refIm[k]
        }

        // Sum instantaneous power across all partitions for stable NLMS normalization
        var instTotalPwr = [Float](repeating: 0, count: halfBins)
        var estRe = [Float](repeating: 0, count: fftSize)
        var estIm = [Float](repeating: 0, count: fftSize)
        for p in 0..<partitions {
            let slot = (xHead - p + partitions) % partitions
            for k in 0..<halfBins {
                let xr = xSpecRe[slot][k], xi = xSpecIm[slot][k]
                let wr = wRe[p][k], wi = wIm[p][k]
                estRe[k] += wr * xr - wi * xi
                estIm[k] += wr * xi + wi * xr
                instTotalPwr[k] += xr * xr + xi * xi
            }
        }
        for k in 0..<halfBins {
            totalPower[k] = 0.85 * totalPower[k] + 0.15 * instTotalPwr[k]
        }
        for k in 1..<(fftSize / 2) {
            estRe[fftSize - k] = estRe[k]
            estIm[fftSize - k] = -estIm[k]
        }
        var estTime = estRe
        var estTimeIm = estIm
        Self.fft512.inverse(re: &estTime, im: &estTimeIm)

        var errBlock = [Float](repeating: 0, count: blockSize)
        var micPow: Double = 0
        var estPow: Double = 0
        var errPow: Double = 0
        var micEstDot: Double = 0
        for i in 0..<blockSize {
            let m = micBlock[i]
            let yHat = estTime[blockSize + i]
            let e = m - yHat
            errBlock[i] = e
            micPow += Double(m) * Double(m)
            estPow += Double(yHat) * Double(yHat)
            errPow += Double(e) * Double(e)
            micEstDot += Double(m) * Double(yHat)
        }
        // 1) Keep unrelated speech out of the echo estimate, including when headphones leave no echo to lock on.
        let micMeanPow = Float(micPow / Double(blockSize))
        let estMeanPow = Float(estPow / Double(blockSize))
        let corr: Float = (micPow > 1e-10 && estPow > 1e-10)
            ? Float(micEstDot / sqrt(micPow * estPow))
            : 0
        if delayLocked { blocksSinceLock += 1 }
        let converged = delayLocked && blocksSinceLock >= 8 && estMeanPow > 1e-7
        let echoOnly = converged && abs(corr) >= Self.playbackMatch
        let nearEnd = evidence == .independent && !echoOnly
        if nearEnd { independent = true }
        let freezeAdapt = nearEnd || (micMeanPow > refEnvPow * 0.50 && refEnvPow > 1e-7)
            || (converged && errPow > micPow * 1.15 && corr < config.dtdCorrThreshold)

        // 2) PBFDAF weight update
        var errTime = [Float](repeating: 0, count: fftSize)
        var errIm = [Float](repeating: 0, count: fftSize)
        for i in 0..<blockSize {
            errTime[blockSize + i] = errBlock[i]
        }
        Self.fft512.forward(re: &errTime, im: &errIm)

        let effStep = freezeAdapt ? config.stepSize * 0.05 : config.stepSize
        var meanTotalPwr: Float = 0
        for k in 0..<halfBins { meanTotalPwr += totalPower[k] }
        meanTotalPwr /= Float(halfBins)
        let pwrFloor = max(config.regularization, meanTotalPwr * 0.05)

        var gradTime = [Float](repeating: 0, count: fftSize)
        var gradIm = [Float](repeating: 0, count: fftSize)
        for p in 0..<partitions {
            let slot = (xHead - p + partitions) % partitions
            for k in 0..<halfBins {
                let norm = effStep / (max(totalPower[k], pwrFloor) + config.regularization)
                let xr = xSpecRe[slot][k], xi = xSpecIm[slot][k]
                let er = errTime[k], ei = errIm[k]
                gradTime[k] = norm * (xr * er + xi * ei)
                gradIm[k] = norm * (xr * ei - xi * er)
            }
            for k in 1..<(fftSize / 2) {
                gradTime[fftSize - k] = gradTime[k]
                gradIm[fftSize - k] = -gradIm[k]
            }
            Self.fft512.inverse(re: &gradTime, im: &gradIm)
            for i in blockSize..<fftSize { gradTime[i] = 0 }
            for i in 0..<fftSize { gradIm[i] = 0 }
            Self.fft512.forward(re: &gradTime, im: &gradIm)
            for k in 0..<halfBins {
                wRe[p][k] = wRe[p][k] * config.leak + gradTime[k]
                wIm[p][k] = wIm[p][k] * config.leak + gradIm[k]
            }
        }
        xHead = (xHead + 1) % partitions

        // Why: The adaptive filter needs the original error to learn a speaker volume change.
        suppressResidualEcho(&errBlock, power: errPow)
        outCleaned.append(contentsOf: errBlock)

        // 3) 50% Overlap-Add (OLA) Residual Echo Suppression (RES) for VAD audio
        var resTime = [Float](repeating: 0, count: fftSize)
        var resIm = [Float](repeating: 0, count: fftSize)
        var estWinTime = [Float](repeating: 0, count: fftSize)
        var estWinIm = [Float](repeating: 0, count: fftSize)
        for i in 0..<blockSize {
            resTime[i] = resOverlap[i] * Self.hann512[i]
            resTime[blockSize + i] = errBlock[i] * Self.hann512[blockSize + i]
            estWinTime[i] = estOverlap[i] * Self.hann512[i]
            estWinTime[blockSize + i] = estTime[blockSize + i] * Self.hann512[blockSize + i]
        }
        resOverlap = errBlock
        for i in 0..<blockSize {
            estOverlap[i] = estTime[blockSize + i]
        }

        Self.fft512.forward(re: &resTime, im: &resIm)
        Self.fft512.forward(re: &estWinTime, im: &estWinIm)

        let alpha = freezeAdapt ? config.resOverSub * 0.30 : config.resOverSub
        let minG = evidence != .none && !echoOnly ? max(config.resMinGain, 0.85) : config.resMinGain
        for k in 0..<halfBins {
            let ePwr = resTime[k] * resTime[k] + resIm[k] * resIm[k]
            let echoPwr = estWinTime[k] * estWinTime[k] + estWinIm[k] * estWinIm[k]
            echoSmoothPower[k] = max(echoPwr, echoSmoothPower[k] * 0.80)
            let effEcho = max(echoPwr, echoSmoothPower[k] * 0.90)
            let gain: Float
            if ePwr > 1e-12 {
                let g = (ePwr - alpha * effEcho) / (ePwr + 1e-12)
                gain = max(minG, min(1.0, g))
            } else {
                gain = minG
            }
            resTime[k] *= gain
            resIm[k] *= gain
        }
        for k in 1..<(fftSize / 2) {
            resTime[fftSize - k] = resTime[k]
            resIm[fftSize - k] = -resIm[k]
        }
        Self.fft512.inverse(re: &resTime, im: &resIm)

        var vadBlock = [Float](repeating: 0, count: blockSize)
        var vadPow: Double = 0
        // VAD trails the input by one block, so retain the voice tail during hangover.
        let preLockGain: Float = (!delayLocked && !nearEnd && dtdHangover == 0) ? 0.1 : 1.0
        for i in 0..<blockSize {
            let v = (olaTail[i] + resTime[i]) * preLockGain
            vadBlock[i] = v
            vadPow += Double(v) * Double(v)
            olaTail[i] = resTime[blockSize + i]
        }
        outVad.append(contentsOf: vadBlock)

        // 4) Use the filter's power tests only when playback partially explains the mic.
        let vadRms = Float(sqrt(vadPow / Double(blockSize)))
        let strongNearEnd = refEnvPow > 1e-6 && micMeanPow > refEnvPow * 1.5
        let gainJump = micMeanPow > estMeanPow * config.dtdRatioThreshold
        let floor: Float = gainJump && dtdHangover == 0 ? 0.008 : Self.speechFloor
        let mixedVoice = converged && (abs(corr) < config.dtdCorrThreshold || vadRms >= floor)
        let rawDt = nearEnd || (evidence == .mixed && !echoOnly && (strongNearEnd || mixedVoice))
        if rawDt {
            // Why: an isolated reflection needs one short hold. Only a continuing voice can extend a quiet syllable.
            if !continuing && (matchedDelay != nil || refHistory.count > micHistory.count) {
                dtdHangover = min(2, config.dtdHangoverFrames)
            } else {
                let quiet = errPow < Double(blockSize) * 0.02 * 0.02
                dtdHangover = delayLocked && continuing && quiet ? config.dtdHangoverFrames * 3 : config.dtdHangoverFrames
            }
        } else if dtdHangover > 0 {
            dtdHangover -= 1
        }
        return dtdHangover > 0
    }

    static func rms(_ xs: [Float]) -> Float {
        guard !xs.isEmpty else { return 0 }
        var sum = 0.0
        for x in xs { sum += Double(x) * Double(x) }
        return Float(sqrt(sum / Double(xs.count)))
    }
}

private struct Radix2FFT: Sendable {
    let size: Int
    let log2Size: Int
    let bitRev: [Int]
    let twiddles: [[(cos: Float, sin: Float)]]

    init(size: Int) {
        self.size = size
        var lg = 0
        var s = size
        while s > 1 { s >>= 1; lg += 1 }
        self.log2Size = lg

        var rev = [Int](repeating: 0, count: size)
        for i in 0..<size {
            var x = i, r = 0
            for _ in 0..<lg { r = (r << 1) | (x & 1); x >>= 1 }
            rev[i] = r
        }
        self.bitRev = rev

        var stages: [[(cos: Float, sin: Float)]] = []
        var len = 2
        while len <= size {
            let angle = -2.0 * Double.pi / Double(len)
            stages.append((0..<(len / 2)).map { k in
                (Float(cos(angle * Double(k))), Float(sin(angle * Double(k))))
            })
            len *= 2
        }
        self.twiddles = stages
    }

    func forward(re: inout [Float], im: inout [Float]) {
        transform(re: &re, im: &im, inverse: false)
    }

    func inverse(re: inout [Float], im: inout [Float]) {
        transform(re: &re, im: &im, inverse: true)
        let invN = 1.0 / Float(size)
        for i in 0..<size {
            re[i] *= invN
            im[i] *= invN
        }
    }

    private func transform(re: inout [Float], im: inout [Float], inverse: Bool) {
        for i in 0..<size {
            let j = bitRev[i]
            if i < j {
                re.swapAt(i, j)
                im.swapAt(i, j)
            }
        }
        let sign: Float = inverse ? -1.0 : 1.0
        var len = 2
        var stage = 0
        while len <= size {
            let half = len / 2
            let tw = twiddles[stage]
            for start in stride(from: 0, to: size, by: len) {
                for k in 0..<half {
                    let c = tw[k].cos
                    let s = tw[k].sin * sign
                    let a = start + k
                    let b = a + half
                    let tr = re[b] * c - im[b] * s
                    let ti = re[b] * s + im[b] * c
                    re[b] = re[a] - tr
                    im[b] = im[a] - ti
                    re[a] += tr
                    im[a] += ti
                }
            }
            len *= 2
            stage += 1
        }
    }
}

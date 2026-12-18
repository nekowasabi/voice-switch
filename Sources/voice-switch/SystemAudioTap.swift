#if os(macOS)
import CoreAudio
import Foundation
import os

struct VoiceActivitySubscriptions {
    private var devices = Set<AudioDeviceID>()

    mutating func watch(_ id: AudioDeviceID, refresh: @escaping @Sendable () -> Bool) -> OSStatus {
        let snapshot: @Sendable () -> Void = {
            // Why: a missed read may never get another edge. Retry once after one microphone frame.
            if !refresh() { DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(30)) { _ = refresh() } }
        }
        if !devices.contains(id) {
            var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVoiceActivityDetectionState,
                                                      mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
            let result = AudioObjectAddPropertyListenerBlock(id, &address, .main) { _, _ in snapshot() }
            guard result == noErr else { return result }
            devices.insert(id)
        }
        // Why: notifications only report transitions. Speech may have started before registration or while paused.
        snapshot()
        return noErr
    }
}

/// Captures system-wide playback audio via CoreAudio Process Tap (macOS 14.2+/26+)
/// and exposes a 16 kHz mono ring buffer synchronized with the microphone frame loop.
final class SystemAudioTap: Sendable {
    enum Reset: Sendable { case clear, outputChanged }

    struct Frame: Sendable {
        let samples: [Float]?
        let reset: Reset?
    }

    private struct Reference {
        static let limit = 4800 // 300 ms at 16 kHz
        static let maxAge = AudioConvertNanosToHostTime(UInt64(limit) * 1_000_000_000 / 16000)
        var packets: [(time: UInt64, samples: ArraySlice<Float>)] = []
        var buffered = 0
        var lastTime: UInt64?
        var padded = 0
        var phase = 0.0
        var weightedSum = 0.0
        var reset: Reset?

        private mutating func take(_ count: Int) -> ArraySlice<Float> {
            let part = packets[0].samples.prefix(count)
            packets[0].samples.removeFirst(part.count)
            if packets[0].samples.isEmpty { packets.removeFirst() }
            buffered -= part.count
            return part
        }

        private mutating func expire(at now: UInt64) {
            guard let lastTime, now > Self.maxAge else { return }
            let oldest = now - Self.maxAge
            if lastTime < oldest {
                self = Reference(reset: .clear)
                return
            }
            while let packet = packets.first, packet.time < oldest {
                _ = take(packet.samples.count)
                reset = .clear
            }
        }

        private mutating func convert(_ mono: [Float], rate: Double) -> [Float] {
            if rate == 16000 { return mono }
            var samples: [Float] = []
            samples.reserveCapacity(Int(Double(mono.count) * 16000 / rate) + 1)
            // Carry the fractional box average across callbacks, including non-integer rate ratios.
            for sample in mono {
                phase += 16000
                weightedSum += Double(sample) * 16000
                while phase >= rate {
                    phase -= rate
                    let remainder = Double(sample) * phase
                    samples.append(Float((weightedSum - remainder) / rate))
                    weightedSum = remainder
                }
            }
            return samples
        }

        mutating func append(_ mono: [Float], rate: Double, time: UInt64) {
            if let lastTime, time < lastTime { return }
            expire(at: time)
            lastTime = time
            padded = 0
            let samples = convert(mono, rate: rate)
            guard !samples.isEmpty else { return }
            packets.append((time, samples[...]))
            buffered += samples.count
            while buffered > Self.limit {
                _ = take(buffered - Self.limit)
                reset = .clear
            }
        }

        mutating func drain(count: Int) -> [Float]? {
            expire(at: AudioGetCurrentHostTime())
            guard lastTime != nil else { return nil }
            // CoreAudio can stop callbacks during silence. Keep only the acoustic echo tail.
            let missing = max(0, count - buffered)
            padded += missing
            guard padded <= Self.limit else {
                self = Reference(reset: .clear)
                return nil
            }
            var chunk: [Float] = []
            chunk.reserveCapacity(count)
            while chunk.count < count && buffered > 0 {
                chunk.append(contentsOf: take(count - chunk.count))
            }
            chunk.append(contentsOf: repeatElement(0, count: missing))
            return chunk
        }
    }

    private struct RingState {
        var reference = Reference()
        var generation = 0
        var wanted = false
        var active = false
        var tapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
        var aggID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
        var procID: AudioDeviceIOProcID?
        var outDeviceID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
        var watchingOutput = false
    }

    private let state = OSAllocatedUnfairLock(initialState: RingState())
    private let onLog: @Sendable (String) -> Void

    init(onLog: @escaping @Sendable (String) -> Void) {
        self.onLog = onLog
    }

    func start() {
        stop()
        watchDefaultOutputDevice()
        startTap()
    }

    func stop() {
        state.withLock { $0.wanted = false }
        stopTap()
    }

    func drain(count: Int) -> Frame {
        guard count > 0, count <= Reference.limit else { return Frame(samples: nil, reset: nil) }
        return state.withLock { s in
            let samples = s.active ? s.reference.drain(count: count) : nil
            defer { s.reference.reset = nil }
            let reset = s.reference.reset.map { samples == nil ? .clear : $0 }
            return Frame(samples: samples, reset: reset)
        }
    }

    private func startTap() {
        let tapDesc = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        tapDesc.name = "voice-switch-playback-tap"
        tapDesc.isPrivate = true
        tapDesc.muteBehavior = .unmuted

        var tapID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(tapDesc, &tapID)
        guard tapStatus == noErr else {
            onLog("playback tap: unavailable (AudioHardwareCreateProcessTap status=\(tapStatus))")
            return
        }

        let outID = defaultOutputDeviceID()
        let outUID = outID != AudioObjectID(kAudioObjectUnknown) ? deviceUID(outID) : nil

        let tapEntry: [String: Any] = [
            kAudioSubTapUIDKey: tapDesc.uuid.uuidString,
            kAudioSubTapDriftCompensationKey: true,
        ]
        var aggDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "VoiceSwitchPlaybackTap",
            kAudioAggregateDeviceUIDKey: "local.voice-switch.playback.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            // Why: waiting for playback also blocks microphone startup when no app is playing audio.
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceTapListKey: [tapEntry],
        ]
        if let outUID {
            aggDesc[kAudioAggregateDeviceMainSubDeviceKey] = outUID
            aggDesc[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: outUID]]
        }

        var aggID = AudioObjectID(kAudioObjectUnknown)
        let aggStatus = AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &aggID)
        guard aggStatus == noErr else {
            AudioHardwareDestroyProcessTap(tapID)
            onLog("playback tap: unavailable (CreateAggregateDevice status=\(aggStatus))")
            return
        }

        guard let inRate = makeTapConverter(aggID: aggID) else {
            AudioHardwareDestroyAggregateDevice(aggID)
            AudioHardwareDestroyProcessTap(tapID)
            onLog("playback tap: unavailable (invalid stream format)")
            return
        }

        var procID: AudioDeviceIOProcID?
        let generation = state.withLock { $0.generation }
        let ioStatus = AudioDeviceCreateIOProcIDWithBlock(&procID, aggID, nil) { [weak self] _, inInputData, inputTime, _, _ in
            guard let self else { return }
            let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInputData))
            guard let first = list.first, let data = first.mData else { return }
            let ch = Int(first.mNumberChannels)
            let floats = data.assumingMemoryBound(to: Float.self)
            let totalFloats = Int(first.mDataByteSize) / MemoryLayout<Float>.size
            let frames = ch > 0 ? totalFloats / ch : 0
            guard frames > 0 else { return }

            let mono: [Float] = (0..<frames).map { i in
                var sum: Float = 0
                for c in 0..<ch { sum += floats[i * ch + c] }
                return sum / Float(ch)
            }

            let time = inputTime.pointee.mFlags.contains(.hostTimeValid) ? inputTime.pointee.mHostTime : AudioGetCurrentHostTime()
            self.state.withLock { s in
                guard s.generation == generation else { return }
                s.reference.append(mono, rate: inRate, time: time)
            }
        }
        guard ioStatus == noErr, let procID else {
            AudioHardwareDestroyAggregateDevice(aggID)
            AudioHardwareDestroyProcessTap(tapID)
            onLog("playback tap: unavailable (CreateIOProc status=\(ioStatus))")
            return
        }

        let startStatus = AudioDeviceStart(aggID, procID)
        guard startStatus == noErr else {
            AudioDeviceDestroyIOProcID(aggID, procID)
            AudioHardwareDestroyAggregateDevice(aggID)
            AudioHardwareDestroyProcessTap(tapID)
            onLog("playback tap: unavailable (AudioDeviceStart status=\(startStatus))")
            return
        }

        let finalTapID = tapID
        let finalAggID = aggID
        let finalProcID = procID
        state.withLock { s in
            s.tapID = finalTapID
            s.aggID = finalAggID
            s.procID = finalProcID
            s.outDeviceID = outID
            s.active = true
        }
        onLog("playback tap: on rate=\(Int(inRate))Hz out=\(outUID ?? "default")")
    }

    private func stopTap(reset: Reset = .clear) {
        let old = state.withLock { s -> (AudioObjectID, AudioObjectID, AudioDeviceIOProcID?) in
            let res = (s.tapID, s.aggID, s.procID)
            s.tapID = AudioObjectID(kAudioObjectUnknown)
            s.aggID = AudioObjectID(kAudioObjectUnknown)
            s.procID = nil
            s.outDeviceID = AudioObjectID(kAudioObjectUnknown)
            s.generation += 1
            s.reference = Reference(reset: s.active ? reset : s.reference.reset)
            s.active = false
            return res
        }
        if let procID = old.2, old.1 != AudioObjectID(kAudioObjectUnknown) {
            AudioDeviceStop(old.1, procID)
            AudioDeviceDestroyIOProcID(old.1, procID)
        }
        if old.1 != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyAggregateDevice(old.1)
        }
        if old.0 != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyProcessTap(old.0)
        }
    }

    private func makeTapConverter(aggID: AudioObjectID) -> Double? {
        var fmtAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamFormat,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var asbd = AudioStreamBasicDescription()
        var asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(aggID, &fmtAddr, 0, nil, &asbdSize, &asbd) == noErr,
              asbd.mSampleRate >= 1, asbd.mSampleRate < Double(Int.max) else { return nil }
        return asbd.mSampleRate
    }

    private func defaultOutputDeviceID() -> AudioObjectID {
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        _ = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return id
    }

    private func deviceUID(_ id: AudioObjectID) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var uid: CFString = "" as CFString
        var size = UInt32(MemoryLayout<CFString>.size)
        let st = withUnsafeMutablePointer(to: &uid) { AudioObjectGetPropertyData(id, &addr, 0, nil, &size, $0) }
        return st == noErr ? (uid as String) : nil
    }

    private func watchDefaultOutputDevice() {
        let shouldAdd = state.withLock { s -> Bool in
            s.wanted = true
            if s.watchingOutput { return false }
            s.watchingOutput = true
            return true
        }
        guard shouldAdd else { return }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main) { [weak self] _, _ in
            guard let self else { return }
            let newOut = self.defaultOutputDeviceID()
            let changed = self.state.withLock { $0.wanted && (!$0.active || $0.outDeviceID != newOut) }
            guard changed else { return }
            self.onLog("playback tap: default output changed, restarting")
            self.stopTap(reset: .outputChanged)
            self.startTap()
        }
        if status != noErr {
            state.withLock { $0.watchingOutput = false }
            onLog("playback tap: output listener unavailable (status=\(status))")
        }
    }
}
#endif

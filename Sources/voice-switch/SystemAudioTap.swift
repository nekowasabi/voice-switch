#if os(macOS)
import AVFoundation
import CoreAudio
import Foundation
import os

/// Captures system-wide playback audio via CoreAudio Process Tap (macOS 14.2+/26+)
/// and exposes a 16 kHz mono ring buffer synchronized with the microphone frame loop.
final class SystemAudioTap: Sendable {
    private struct RingState {
        var samples: [Float] = []
        var active = false
        var tapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
        var aggID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
        var procID: AudioDeviceIOProcID?
        var outDeviceID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
        var watchingOutput = false
    }

    private let state = OSAllocatedUnfairLock(initialState: RingState())
    private let workFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    private let maxBufferedSamples = 4800 // 300 ms cap to prevent latency buildup
    private let onReset: @Sendable () -> Void
    private let onLog: @Sendable (String) -> Void

    init(onReset: @escaping @Sendable () -> Void, onLog: @escaping @Sendable (String) -> Void) {
        self.onReset = onReset
        self.onLog = onLog
    }

    func start() {
        stop()
        watchDefaultOutputDevice()
        startTap()
    }

    func stop() {
        unwatchDefaultOutputDevice()
        stopTap()
    }

    /// Returns `count` 16 kHz mono playback samples when the tap is active, or `nil` when unavailable (fail-open).
    func drain(count: Int) -> [Float]? {
        guard count > 0 else { return nil }
        return state.withLock { s -> [Float]? in
            guard s.active else { return nil }
            if s.samples.count > maxBufferedSamples {
                s.samples.removeFirst(s.samples.count - maxBufferedSamples)
            }
            if s.samples.count >= count {
                let chunk = Array(s.samples.prefix(count))
                s.samples.removeFirst(count)
                return chunk
            }
            // Process Tap stops delivering IOProc callbacks during silence; pad shortfall with zeros.
            let avail = s.samples.count
            var out = s.samples
            if avail > 0 { s.samples.removeAll(keepingCapacity: true) }
            out.append(contentsOf: [Float](repeating: 0, count: count - avail))
            return out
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
            kAudioAggregateDeviceTapAutoStartKey: true,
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

        guard let (monoFmt, conv) = makeTapConverter(aggID: aggID) else {
            AudioHardwareDestroyAggregateDevice(aggID)
            AudioHardwareDestroyProcessTap(tapID)
            onLog("playback tap: unavailable (invalid stream format)")
            return
        }

        var procID: AudioDeviceIOProcID?
        let workFmt = workFormat
        let ioStatus = AudioDeviceCreateIOProcIDWithBlock(&procID, aggID, nil) { [weak self] _, inInputData, _, _, _ in
            guard let self else { return }
            let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInputData))
            guard let first = list.first, let data = first.mData else { return }
            let ch = Int(first.mNumberChannels)
            let floats = data.assumingMemoryBound(to: Float.self)
            let totalFloats = Int(first.mDataByteSize) / MemoryLayout<Float>.size
            let frames = ch > 0 ? totalFloats / ch : 0
            guard frames > 0,
                  let monoBuf = AVAudioPCMBuffer(pcmFormat: monoFmt, frameCapacity: AVAudioFrameCount(frames)) else { return }
            monoBuf.frameLength = AVAudioFrameCount(frames)
            guard let dst = monoBuf.floatChannelData?[0] else { return }
            for i in 0..<frames {
                var sum: Float = 0
                for c in 0..<ch { sum += floats[i * ch + c] }
                dst[i] = sum / Float(ch)
            }
            let ratio = 16000.0 / monoFmt.sampleRate
            let cap = AVAudioFrameCount(ceil(Double(frames) * ratio)) + 32
            guard let outBuf = AVAudioPCMBuffer(pcmFormat: workFmt, frameCapacity: cap) else { return }
            var fed = false
            var err: NSError?
            let st = conv.convert(to: outBuf, error: &err) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true
                status.pointee = .haveData
                return monoBuf
            }
            guard st != .error, outBuf.frameLength > 0, let p = outBuf.floatChannelData?[0] else { return }
            let chunk = Array(UnsafeBufferPointer(start: p, count: Int(outBuf.frameLength)))
            self.state.withLock { s in
                s.samples.append(contentsOf: chunk)
                if s.samples.count > self.maxBufferedSamples * 2 {
                    s.samples.removeFirst(s.samples.count - self.maxBufferedSamples)
                }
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
            s.samples.removeAll(keepingCapacity: true)
            s.tapID = finalTapID
            s.aggID = finalAggID
            s.procID = finalProcID
            s.outDeviceID = outID
            s.active = true
        }
        onLog("playback tap: on rate=\(Int(monoFmt.sampleRate))Hz out=\(outUID ?? "default")")
    }

    private func stopTap() {
        let old = state.withLock { s -> (AudioObjectID, AudioObjectID, AudioDeviceIOProcID?) in
            let res = (s.tapID, s.aggID, s.procID)
            s.tapID = AudioObjectID(kAudioObjectUnknown)
            s.aggID = AudioObjectID(kAudioObjectUnknown)
            s.procID = nil
            s.outDeviceID = AudioObjectID(kAudioObjectUnknown)
            s.active = false
            s.samples.removeAll(keepingCapacity: true)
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

    private func makeTapConverter(aggID: AudioObjectID) -> (AVAudioFormat, AVAudioConverter)? {
        var fmtAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamFormat,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var asbd = AudioStreamBasicDescription()
        var asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(aggID, &fmtAddr, 0, nil, &asbdSize, &asbd) == noErr,
              asbd.mSampleRate > 0,
              let monoFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: asbd.mSampleRate, channels: 1, interleaved: false),
              let conv = AVAudioConverter(from: monoFmt, to: workFormat) else { return nil }
        return (monoFmt, conv)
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
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main) { [weak self] _, _ in
            guard let self else { return }
            let newOut = self.defaultOutputDeviceID()
            let changed = self.state.withLock { $0.active && $0.outDeviceID != newOut }
            guard changed else { return }
            self.onLog("playback tap: default output changed, restarting")
            self.stopTap()
            self.onReset()
            self.startTap()
        }
    }

    private func unwatchDefaultOutputDevice() {
        // Listener block stays registered on system object; state.active gates callbacks.
        state.withLock { $0.watchingOutput = false }
    }
}
#endif

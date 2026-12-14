import CoreAudio
import Foundation
import os

var failures = 0
func check(_ ok: Bool, _ name: String) {
    if !ok { print("FAIL \(name)"); failures += 1 }
}

var resets = 0
let tap = SystemAudioTap(onLog: { _ in })
func drain(count: Int) -> [Float]? {
    let frame = tap.drain(count: count)
    if frame.reset != nil { resets += 1 }
    return frame.samples
}
tap.start()
check(drain(count: 480) == nil, "waiting for the first callback is not captured silence")
onStart = { emit([0.5]) }
tap.start()
onStart = nil
check(listeners.count == 1, "one listener after restarting")
check(drain(count: 1) == [0.5], "first audio callback during device startup survives")

let beforeSwitch = resets
let previous = io
emit([0.25])
changeOutput()
emit([0.75], to: previous)
emit([0.5])
check(drain(count: 1) == [0.5], "device switch discards old buffer and late callbacks")
check(resets == beforeSwitch + 1, "reset once before using the new device")

startStatus = -1
changeOutput()
check(drain(count: 1) == nil, "failed device restart is unavailable")
startStatus = noErr
changeOutput()
emit([0.25])
check(drain(count: 1) == [0.25], "next output change recovers failed restart")

tap.start()
emit([0.5], age: 1)
check(drain(count: 1) == nil, "late playback is unavailable")
emit([0.25])
check(drain(count: 1) == [0.25], "fresh playback after a late callback")
let beforeGap = resets
for _ in 0..<10 {
    check(drain(count: 480) == [Float](repeating: 0, count: 480), "brief silence preserves the acoustic echo tail")
}
check(drain(count: 480) == nil, "missing callbacks for over 300 ms are unavailable")
check(drain(count: 480) == nil && resets == beforeGap + 1, "one reset per long gap")
emit([0])
check(drain(count: 1) == [0], "captured silence remains valid")

emit([0.75, 0.25])
clock += AudioConvertNanosToHostTime(400_000_000)
check(drain(count: 2) == nil, "a stalled consumer cannot replay stale audio")
emit([0.25])
clock += AudioConvertNanosToHostTime(400_000_000)
emit([0.5])
check(drain(count: 1) == [0.5], "old samples are discarded even if a new callback arrives first")
emit([0.75, 0.25])
check(drain(count: 3) == [0.75, 0.25, 0], "shortfall preserves the available reference")

tap.start()
emit([0.75])
clock += AudioConvertNanosToHostTime(200_000_000)
emit([0.25])
clock += AudioConvertNanosToHostTime(200_000_000)
check(drain(count: 1) == [0.25], "discard only the expired prefix of a partially stale queue")
tap.start()
emit([0.25])
emit([0.75], age: 0.01)
check(drain(count: 2) == [0.25, 0], "out-of-order audio never follows newer samples")
emit([0.5])
emit([Float](repeating: 0.25, count: 4800))
let beforeOverflow = resets
check(drain(count: 4800) == [Float](repeating: 0.25, count: 4800) && resets == beforeOverflow + 1,
      "overflow uses the most recent 300 ms and resets the filter")

tap.start()
var pausedConsumer: [SystemAudioTap.Frame] = []
for index in 0..<21 {
    clock += AudioConvertNanosToHostTime(30_000_000)
    if index == 11 { changeOutput() }
    emit([Float](repeating: Float(index) / 32, count: 480))
    pausedConsumer.append(tap.drain(count: 480))
}
for (index, frame) in pausedConsumer.enumerated() {
    let expected: SystemAudioTap.Reset? = index == 0 ? .clear : index == 11 ? .outputChanged : nil
    check(frame.reset == expected, "only an output switch can carry an echo tail into the new device")
    check(frame.samples == [Float](repeating: Float(index) / 32, count: 480), "queued audio keeps its own reference")
}

for hz in [8000.0, 16000, 16100, 22050, 44100, 48000, 96000] {
    rate = hz
    let signal = (0..<Int(hz / 10)).map { Float(sin(Double($0) * 0.31)) }
    tap.start()
    emit(signal)
    let whole = drain(count: 1600)
    tap.start()
    for start in stride(from: 0, to: signal.count, by: 127) {
        emit(Array(signal[start..<min(start + 127, signal.count)]))
    }
    check(whole != nil && whole == drain(count: 1600), "\(hz) Hz samples independent of callback boundaries")
    tap.start()
    emit([Float](repeating: 0.25, count: signal.count))
    emit([Float](repeating: 0.75, count: 12))
    check(drain(count: 1601) == [Float](repeating: 0.25, count: 1600) + [0.75],
          "\(hz) Hz produces exactly 1600 samples in 100 ms")
}
tap.stop()
let devicesBeforeStop = nextID
changeOutput()
check(nextID == devicesBeforeStop, "output notifications cannot start devices while stopped")
check(drain(count: 1) == nil, "stopped tap stays unavailable after output change")

var input = VoiceActivitySubscriptions()
let reads = OSAllocatedUnfairLock(initialState: 0)
let refresh: @Sendable () -> Bool = { reads.withLock { $0 += 1 }; return true }
let previousListenerCount = listeners.count
listenerStatus = -1
check(input.watch(7, refresh: refresh) == -1 && reads.withLock { $0 } == 0, "a failed observer cannot keep a stale snapshot")
listenerStatus = noErr
check(input.watch(7, refresh: refresh) == noErr && reads.withLock { $0 } == 1, "retry and read a voice already active at launch")
check(input.watch(7, refresh: refresh) == noErr && reads.withLock { $0 } == 2, "reread active speech on resume without a transition")
check(listeners.count == previousListenerCount + 1, "one observer per input device")
var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVoiceActivityDetectionState,
                                        mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
listeners.last?(1, &address)
check(reads.withLock { $0 } == 3, "subsequent transitions still refresh the detector")
let attempts = OSAllocatedUnfairLock(initialState: 0)
let transient: @Sendable () -> Bool = { attempts.withLock { $0 += 1; return $0 > 1 } }
check(input.watch(8, refresh: transient) == noErr, "a failed read keeps its valid observer")
let deadline = Date().addingTimeInterval(1)
while attempts.withLock({ $0 }) < 2, Date() < deadline {
    RunLoop.main.run(until: Date().addingTimeInterval(0.005))
}
check(attempts.withLock { $0 } == 2, "recover an unreadable initial value without another device event")
let failuresToRead = OSAllocatedUnfairLock(initialState: 0)
_ = input.watch(9) { failuresToRead.withLock { $0 += 1 }; return false }
RunLoop.main.run(until: Date().addingTimeInterval(0.12))
check(failuresToRead.withLock { $0 } == 2, "do not poll an unavailable device forever")
if failures > 0 { exit(1) }
print("SystemAudioTap tests: ok")

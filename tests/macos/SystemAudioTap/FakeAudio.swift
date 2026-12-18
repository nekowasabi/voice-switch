import CoreAudio
import Foundation

// Module-local replacements keep the production IO block and device listener, with no hardware access.
var clock = AudioConvertNanosToHostTime(2_000_000_000)
func AudioGetCurrentHostTime() -> UInt64 { clock }

var rate = 16000.0
var output: AudioObjectID = 20
var nextID: AudioObjectID = 100
var startStatus: OSStatus = noErr
var io: AudioDeviceIOBlock?
var listeners: [AudioObjectPropertyListenerBlock] = []
var listenerStatus: OSStatus = noErr
var onStart: (() -> Void)?

func AudioHardwareCreateProcessTap(_ desc: CATapDescription, _ id: inout AudioObjectID) -> OSStatus {
    nextID += 1
    id = nextID
    return noErr
}

func AudioHardwareCreateAggregateDevice(_ desc: CFDictionary, _ id: inout AudioObjectID) -> OSStatus {
    let waitsForPlayback = (desc as NSDictionary)[kAudioAggregateDeviceTapAutoStartKey] as? Bool ?? false
    check(!waitsForPlayback, "microphone startup must not wait for speaker audio")
    nextID += 1
    id = nextID
    return noErr
}

func AudioObjectGetPropertyData(_ id: AudioObjectID, _ address: inout AudioObjectPropertyAddress,
                                _ size: UInt32, _ qualifier: UnsafeRawPointer?, _ length: inout UInt32,
                                _ data: UnsafeMutableRawPointer) -> OSStatus {
    switch address.mSelector {
    case kAudioHardwarePropertyDefaultOutputDevice:
        data.storeBytes(of: output, as: AudioObjectID.self)
    case kAudioDevicePropertyStreamFormat:
        data.assumingMemoryBound(to: AudioStreamBasicDescription.self).pointee.mSampleRate = rate
    default: return -1
    }
    return noErr
}

func AudioDeviceCreateIOProcIDWithBlock(_ proc: inout AudioDeviceIOProcID?, _ id: AudioObjectID,
                                         _ queue: DispatchQueue?, _ callback: @escaping AudioDeviceIOBlock) -> OSStatus {
    proc = { _, _, _, _, _, _, _ in noErr }
    io = callback
    return noErr
}

func AudioDeviceStart(_ id: AudioObjectID, _ proc: AudioDeviceIOProcID) -> OSStatus {
    onStart?()
    return startStatus
}

@discardableResult func AudioObjectAddPropertyListenerBlock(_ id: AudioObjectID, _ address: inout AudioObjectPropertyAddress,
                                                           _ queue: DispatchQueue?, _ block: @escaping AudioObjectPropertyListenerBlock) -> OSStatus {
    guard listenerStatus == noErr else { return listenerStatus }
    listeners.append(block)
    return noErr
}

@discardableResult func AudioDeviceStop(_ id: AudioObjectID, _ proc: AudioDeviceIOProcID) -> OSStatus { noErr }
@discardableResult func AudioDeviceDestroyIOProcID(_ id: AudioObjectID, _ proc: AudioDeviceIOProcID) -> OSStatus { noErr }
@discardableResult func AudioHardwareDestroyAggregateDevice(_ id: AudioObjectID) -> OSStatus { noErr }
@discardableResult func AudioHardwareDestroyProcessTap(_ id: AudioObjectID) -> OSStatus { noErr }

func emit(_ samples: [Float], to callback: AudioDeviceIOBlock? = io, age: Double = 0) {
    var samples = samples
    var now = AudioTimeStamp()
    now.mFlags = .hostTimeValid
    now.mHostTime = AudioGetCurrentHostTime()
    var time = now
    time.mHostTime -= AudioConvertNanosToHostTime(UInt64(age * 1e9))
    var out = AudioBufferList()
    samples.withUnsafeMutableBytes {
        var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1,
            mDataByteSize: UInt32($0.count), mData: $0.baseAddress))
        callback?(&now, &list, &time, &out, &now)
    }
}

func changeOutput() {
    output += 1
    var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                             mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    for listener in listeners { listener(1, &address) }
}

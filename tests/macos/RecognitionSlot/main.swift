// Build and run (on macOS):
//   swiftc Sources/voice-switch/LatestRecognition.swift tests/macos/RecognitionSlot/main.swift -o /tmp/recognition-slot
//   /tmp/recognition-slot; echo "exit=$?"
import Foundation
import os

func check(_ ok: Bool, _ what: String) {
    print((ok ? "PASS " : "FAIL ") + what)
    if !ok { exit(1) }
}

func sleepMs(_ ms: UInt64) async {
    do { try await Task.sleep(nanoseconds: ms * 1_000_000) } catch {}
}

// Feeds frames every 5 ms, as the mic does. Each frame takes the result and, every 40 frames, submits a
// recognition job. Only the frame's own work is timed; the pacing sleep is not counted, because a shared
// runner oversleeps it (CI saw 5 ms sleeps take about 27 ms) and that says nothing about the slot.
let submits = 5
func feedFrames(jobMs: UInt64) async -> (worstWorkMs: Double, totalWorkMs: Double) {
    let slot = LatestRecognition<Int>()
    var worst = 0.0
    var total = 0.0
    for frame in 0 ..< submits * 40 {
        let workStart = Date()
        if frame % 40 == 0 {
            slot.submit { await sleepMs(jobMs); return frame }
        }
        _ = slot.take()
        let work = Date().timeIntervalSince(workStart) * 1000
        worst = max(worst, work)
        total += work
        await sleepMs(5)
    }
    return (worst, total)
}

// The recognition wait may grow; the frame loop's own work must not. A loop that waited for each job would
// spend at least submits * jobMs inside the frames, so half of that is a bound only a waiting loop crosses.
for jobMs in [UInt64(10), 2000] {
    let r = await feedFrames(jobMs: jobMs)
    let bound = Double(submits) * Double(jobMs) / 2
    check(r.worstWorkMs < 20, "frame work stays under 20 ms with a \(jobMs) ms recognition (worst \(String(format: "%.2f", r.worstWorkMs)) ms)")
    check(r.totalWorkMs < bound, "the frames never wait for a \(jobMs) ms recognition (frame work \(String(format: "%.2f", r.totalWorkMs)) ms in total, bound \(String(format: "%.0f", bound)) ms)")
}

// Only the newest job's result survives; superseded results are dropped.
do {
    let slot = LatestRecognition<Int>()
    for i in 1 ... 5 {
        slot.submit { await sleepMs(50); return i }
    }
    await sleepMs(300)
    check(slot.take() == 5, "after five quick submits, only the newest result is taken")
    check(slot.take() == nil, "a result is taken once")
    check(!slot.pending, "nothing pending after the take")
}

// The loop is woken once, by the newest job only, and its result can be taken by then.
do {
    let woken = OSAllocatedUnfairLock(initialState: [Int?]())
    let made = OSAllocatedUnfairLock<LatestRecognition<Int>?>(initialState: nil)
    let slot = LatestRecognition<Int>(onResult: { woken.withLock { $0.append(made.withLock { $0 }?.take()) } })
    made.withLock { $0 = slot }
    for i in 1 ... 5 {
        slot.submit { await sleepMs(50); return i }
    }
    await sleepMs(300)
    check(woken.withLock { $0 } == [5], "five quick submits wake once, with the newest result ready to take")
}

do {
    let slot = LatestRecognition<Int>()
    slot.submit { await sleepMs(200); return 1 }
    slot.submit { 2 }
    await sleepMs(400)
    check(slot.take() == 2, "a slow superseded job never surfaces its result")
}

do {
    let slot = LatestRecognition<Int>()
    slot.submit { await sleepMs(100); return 7 }
    check(slot.pending, "pending while the job runs")
    await sleepMs(250)
    check(slot.pending, "pending while the finished result waits to be taken")
    check(slot.take() == 7, "the finished result is taken")
    check(!slot.pending, "not pending after the take")
}

do {
    let (notifications, continuation) = AsyncStream<Int>.makeStream()
    var queue = notifications.makeAsyncIterator()
    let slot = LatestRecognition<Int>(onSequence: { continuation.yield($0) })
    slot.submit { await sleepMs(100); return 0 }
    slot.cancel()
    check(!slot.pending && slot.take() == nil, "changing microphones frees the slot synchronously")
    slot.submit { 1 }
    guard let older = await queue.next() else { fatalError("missing first notification") }
    slot.cancel()
    check(!slot.pending && slot.take(sequence: older) == nil, "retiring the recording drops an untaken result")
    slot.submit { 3 }
    guard let current = await queue.next() else { fatalError("missing new recording") }
    check(slot.take(sequence: current) == 3, "the new recording can start immediately")
}

do {
    let (notifications, continuation) = AsyncStream<Int>.makeStream()
    var queue = notifications.makeAsyncIterator()
    let slot = LatestRecognition<Int>(onSequence: { continuation.yield($0) })
    slot.submit { 1 }
    guard let older = await queue.next() else { fatalError("missing first notification") }
    slot.submit { 2 }
    guard let newer = await queue.next() else { fatalError("missing second notification") }
    check(slot.take(sequence: older) == nil && slot.pending, "queued wake cannot take a more recent stop verdict")
    check(slot.take(sequence: newer) == 2 && !slot.pending, "current wake takes its own result exactly once")
    continuation.finish()
}

print("all recognition slot checks passed")

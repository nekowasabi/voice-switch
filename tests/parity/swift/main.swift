import Foundation

func checkWakeHistory() {
    let recovery = ModeRestore(previous: "before", temporary: "temporary")
    precondition(recovery.decide("temporary") == .restore)
    precondition(recovery.decide("user-choice") == .clear)
    precondition(recovery.decide(nil) == .unknown)
    let safeMode = #"{"key":"safe","name":"voice","autoPaste":false}"#
    precondition(superwhisperAutoPasteDisabled("voice", modeJsons: [safeMode]))
    precondition(!superwhisperAutoPasteDisabled("safe", modeJsons: [safeMode, safeMode]))
    precondition(!superwhisperAutoPasteDisabled("safe", modeJsons: [#"{"key":"safe","autoPaste":0}"#]))
    precondition(NoWakePolicy.agreedCharacters("", "おかんのおかんのおかんの") == 0)
    precondition(NoWakePolicy.agreedCharacters("今日の会議は3時からです", "今日の会議は３時からです。") == 12)
    precondition(NoWakePolicy.agreedCharacters("はい", "はい!") < NoWakePolicy.minAgreedCharacters)
    precondition(NoWakePolicy.agreedCharacters("ブロックホットのアプリ", "ブロックボットのアプリ") == 10)
    precondition(NoWakePolicy.agreedWithWhisper(apple: "会議です", whisper: "ご視聴ありがとうございました") == 0)
    precondition(NoWakePolicy.agreedWithWhisper(apple: "今日の会議は3時からです", whisper: "今日の会議は3時からです。ご視聴ありがとうございました") == 12)
    precondition(NoWakePolicy.agreedWithWhisper(apple: "", whisper: "(音楽)") == 0)
    precondition(NoWakePolicy.whisperTextForAgreement("【字幕】 ♪ 音楽。") == "")
    precondition(NoWakePolicy.whisperTextForAgreement("[音楽]") == "")
    precondition(NoWakePolicy.whisperTextForAgreement("チャンネル登録者数を調べて") == "チャンネル登録者数を調べて")
    precondition(NoWakePolicy.whisperTextForAgreement("ご視聴者の反応") == "ご視聴者の反応")
    precondition(NoWakePolicy.whisperTextForAgreement("お疲れ様でした") == "お疲れ様でした")
    precondition(NoWakePolicy.whisperTextForAgreement("ありがとうございました、助かります") == "ありがとうございました、助かります")
    precondition(NoWakePolicy.whisperTextForAgreement("音楽を止めて") == "音楽を止めて")
    precondition(NoWakePolicy.agreedWithWhisper(apple: "チャンネル登録者数を調べて", whisper: "チャンネル登録者数を調べて") == 13)
    precondition(NoWakePolicy.agreedWithWhisper(apple: "ご視聴ありがとうございました", whisper: "ご視聴ありがとうございました。") == 0)
    precondition(NoWakePolicy.agreedWithWhisper(apple: "音楽", whisper: "音楽") == 0)
    precondition(NoWakePolicy.agreedWithWhisper(apple: "会議ですご視聴ありがとうございました", whisper: "会議です。ご視聴ありがとうございました") == 4)
    precondition(NoWakePolicy.whisperTextForAgreement("今日は(音楽)晴れ") == "今日は晴れ")
    precondition(NoWakePolicy.belowMinHandoff(sampleCount: 7999, rate: 16000, options: nil))
    precondition(!NoWakePolicy.belowMinHandoff(sampleCount: 8000, rate: 16000, options: nil))
    precondition(NoWakePolicy.belowMinHandoff(sampleCount: 15999, rate: 16000, options: NoWakeWordConfig(minHandoffMs: 1000)))
    precondition(!NoWakePolicy.belowMinHandoff(sampleCount: 16000, rate: 16000, options: NoWakeWordConfig(minHandoffMs: 1000)))
    precondition(!NoWakePolicy.belowMinHandoff(sampleCount: 0, rate: 16000, options: NoWakeWordConfig(minHandoffMs: 0)))
    // A stop word caps a raised limit at the default 500 ms and never raises a lower one.
    precondition(!NoWakePolicy.belowMinHandoff(sampleCount: 14560, rate: 16000, options: NoWakeWordConfig(minHandoffMs: 1000), endedByStopWord: true))
    precondition(NoWakePolicy.belowMinHandoff(sampleCount: 7999, rate: 16000, options: NoWakeWordConfig(minHandoffMs: 1000), endedByStopWord: true))
    precondition(!NoWakePolicy.belowMinHandoff(sampleCount: 3200, rate: 16000, options: NoWakeWordConfig(minHandoffMs: 200), endedByStopWord: true))
    // Pure fillers, breaths, sighs, and coughs are dropped; soliloquies and real short words stay.
    for filler in ["うん", "うーん。", "えーっと", "あのー", "はぁー", "フッ。", "あははは", "ふぅ", "うん、ええ"] {
        precondition(NoWakePolicy.isPureFiller(filler), "expected pure filler: \(filler)")
    }
    for speech in ["えほん", "あん", "えん", "おん", "おおい", "あおい", "なるほど", "たしかに", "えーっと、明日の予定", ""] {
        precondition(!NoWakePolicy.isPureFiller(speech), "expected non-filler: \(speech)")
    }
    precondition(NoWakePolicy.agreedWithWhisper(apple: "（息）", whisper: "（息）") == 0)
    precondition(NoWakePolicy.agreedWithWhisper(apple: "えーっと", whisper: "えーっと。") == 0)
    precondition(NoWakePolicy.agreedWithWhisper(apple: "フッ", whisper: "フッ") == 0)
    precondition(NoWakePolicy.agreedWithWhisper(apple: "なるほど、確かに", whisper: "なるほど、確かに。") == 7)
    let fillerPolicy = AutomaticTranscriptPolicy(NoWakeWordConfig(filterFillers: true))
    precondition(fillerPolicy.rejects("えーっと。", origin: WakeOrigin(rule: .autoB, inputIdleSeconds: 1)))
    precondition(!fillerPolicy.rejects("なるほど。", origin: WakeOrigin(rule: .autoB, inputIdleSeconds: 1)))
    precondition(!fillerPolicy.rejects("えーっと。", origin: WakeOrigin(rule: .strict, inputIdleSeconds: 1)))
    func runs(_ text: String) -> Transcript { Transcript(runs: text.enumerated().map { (String($1), Double($0) * 0.5, nil) }) }
    precondition(stopWordStart(runs("思っています入力ストップ"), stopWords: ["入力ストップ"]) == 3.0)
    precondition(stopWordStart(runs("入力ストップ。"), stopWords: ["入力ストップ"]) == 0)
    precondition(stopWordStart(runs("入力ストップです"), stopWords: ["入力ストップ"]) == nil)
    precondition(stopWordStart(runs("今日はST"), stopWords: ["st"]) == 1.5)
    precondition(NoWakePolicy.onSpeech(NoWakeWordConfig(autoIdle: true), idleSeconds: 3, inFollowupWindow: false)?.rule == .autoB)
    precondition(NoWakePolicy.onSpeech(NoWakeWordConfig(autoIdle: true), idleSeconds: nil, inFollowupWindow: false) == nil)
    precondition(NoWakePolicy.onSpeech(NoWakeWordConfig(autoIdle: true), idleSeconds: 0.2, inFollowupWindow: false)?.rule == .autoB)
    precondition(NoWakePolicy.onSpeech(NoWakeWordConfig(autoIdle: true), idleSeconds: -1, inFollowupWindow: false) == nil)
    precondition(NoWakePolicy.onSpeech(NoWakeWordConfig(followup: true, autoIdle: true), idleSeconds: 4, inFollowupWindow: true)?.rule == .followup)
    let ignoreUn = AutomaticTranscriptPolicy(NoWakeWordConfig(ignoredTranscripts: ["うん"]))
    let autoOrigin = WakeOrigin(rule: .autoB, inputIdleSeconds: 1)
    precondition(ignoreUn.rejects("うん。", origin: autoOrigin) && ignoreUn.rejects(" うん！", origin: autoOrigin))
    precondition(!ignoreUn.rejects("うん、そうだね。", origin: autoOrigin))
    precondition(!NoWakePolicy.relaxedWake("hexxo", readings: ["hello"]))
    precondition(NoWakePolicy.relaxedWake("ほうせいにはいる", readings: ["おんせいにはいる"]))
    precondition(!NoWakePolicy.relaxedWake("ほうせい", readings: ["おんせい"]))
    precondition(!NoWakePolicy.relaxedWake("ほうせいにはいる本文", readings: ["おんせいにはいる"]))
    for mask in 0..<32 {
        let safety = PasteSafety(targetFocused: mask & 1 != 0, plainTextField: mask & 2 != 0,
            compositionClear: mask & 4 != 0, clipboardRestorable: mask & 8 != 0, inputUnchanged: mask & 16 != 0)
        precondition(safety.allowsPaste == (mask == 31))
    }
    var time = Date(timeIntervalSince1970: 0)
    let history = DictationHistory(now: { time }, capacity: 2, retention: 30)
    let first = UUID(), second = UUID(), third = UUID()
    let origin = WakeOrigin(rule: .autoB, inputIdleSeconds: 4)
    precondition(history.add(id: first, text: "first", origin: origin))
    precondition(history.add(id: second, text: "second", origin: origin))
    precondition(!history.add(id: second, text: "replaced", origin: origin))
    history.add(id: third, text: "third", origin: origin)
    precondition(history.snapshot().map(\.text) == ["third", "second"])
    precondition(history.select(first) == nil)
    time = Date(timeIntervalSince1970: 30)
    precondition(history.select(third) == nil)
    history.add(id: first, text: "new", origin: origin)
    let generation = history.generation
    history.clear()
    precondition(history.snapshot().isEmpty)
    precondition(!history.add(id: first, text: "old completion", origin: origin, expectedGeneration: generation))
    precondition(history.add(id: first, text: "new completion", origin: origin))
    time = Date(timeIntervalSince1970: 29)
    precondition(history.select(first) == nil)
    precondition(!history.add(id: first, text: String(repeating: "x", count: 100_001), origin: origin))
    precondition(WakeOrigin(rule: .relaxedD2, inputIdleSeconds: .nan).fields == "rule=relaxed_d2 inputIdleSeconds=-1")
    precondition(sidField(nil) == "sid=-")
    precondition(sidField(UUID(uuidString: "A0B1C2D3-E4F5-4678-89AB-CDEF01234567")!) == "sid=a0b1c2d3-e4f5-4678-89ab-cdef01234567")
    precondition("\(WakeOrigin(rule: .strict, inputIdleSeconds: 1.5).fields) \(sidField(nil))" == "rule=strict inputIdleSeconds=1.500 sid=-")
    precondition("\(WakeOrigin(rule: .autoB, inputIdleSeconds: 4).fields) \(sidField(UUID(uuidString: "A0B1C2D3-E4F5-4678-89AB-CDEF01234567")!))" == "rule=auto_b inputIdleSeconds=4.000 sid=a0b1c2d3-e4f5-4678-89ab-cdef01234567")
    // MISS label hotkey: one label per observation, only within 10 s.
    let missOrigin = WakeOrigin(rule: .strict, inputIdleSeconds: 0.2)
    let missBase = Date(timeIntervalSince1970: 1000)
    let miss = WakeMissLabel()
    miss.observe(id: 1, origin: missOrigin, at: missBase)
    precondition(miss.record(now: missBase.addingTimeInterval(9)) == "wake label: MISS id=1 \(missOrigin.fields)")
    precondition(miss.record(now: missBase.addingTimeInterval(9.5)) == nil)
    let missExpiry = WakeMissLabel()
    missExpiry.observe(id: 2, origin: missOrigin, at: missBase)
    precondition(missExpiry.record(now: missBase.addingTimeInterval(10.001)) == nil)
    // pauseShortcut uses the Windows DictationHotkeys.Parse names, mapped to Carbon codes and modifiers.
    precondition(PauseShortcut.parse("Control+Shift+F7")! == (0x62, 0x1200))
    precondition(PauseShortcut.parse("Meta+KeyM")! == (0x2E, 0x100))
    precondition(PauseShortcut.parse("Alt+Digit5")! == (0x17, 0x800))
    precondition(PauseShortcut.parse("Space")! == (0x31, 0))
    precondition(PauseShortcut.parse("Control+Banana") == nil && PauseShortcut.parse("Hyper+F1") == nil)
    precondition(PauseShortcut.parse("Control") == nil && PauseShortcut.parse("F13") == nil && PauseShortcut.parse("") == nil)
    // Windows FinishReason names for the session end line.
    precondition(finishReasonToken("hotkey") == "FinishCommand")
    precondition(finishReasonToken("maxSeconds") == "MaximumDuration")
    precondition(finishReasonToken("1500 ms silence") == "Silence")
    precondition(finishReasonToken("stop word") == "StandaloneStop")
    // Superwhisper drops the first sentence of quiet speech behind the 300 ms preroll; the file it reads must
    // start at most 120 ms before the first speech sample (mirrors Windows test 6128348).
    let trimQuiet: [Float] = (0..<4800).map { $0 % 2 == 0 ? Float(20) / 32768 : Float(-20) / 32768 }
    let trimSpeech: [Float] = (0..<8000).map { $0 % 2 == 0 ? Float(3000) / 32768 : Float(-3000) / 32768 }
    let trimmed = Array(trimQuietHead(trimQuiet + trimSpeech, rate: 16000))
    let trimHead = trimmed.prefix(while: { abs($0) < Float(3000) / 32768 }).count
    precondition(trimHead == 1920 && Array(trimmed.dropFirst(trimHead)) == trimSpeech)
    precondition(Array(trimQuietHead(trimQuiet, rate: 16000)) == trimQuiet)
    let tailTrimmed = Array(trimQuietTail((trimSpeech + trimQuiet + trimQuiet)[...], rate: 16000))
    precondition(tailTrimmed.count == trimSpeech.count + 2400)
    precondition(NoWakePolicy.activeSampleCount(trimQuiet + trimSpeech + trimQuiet) == trimSpeech.count)
    precondition(NoWakePolicy.activeSampleCount(trimQuiet) == 0)
}
checkWakeHistory()

struct TextFixture: Decodable {
    struct Normalization: Decodable {
        var name: String
        var input: String
        var expected: String
    }

    struct Agreement: Decodable {
        var name: String
        var a: String
        var b: String
        var expected: Int
    }

    var normalization: [Normalization]
    var agreement_min: Int
    var agreement: [Agreement]
}

struct SegmenterFixture: Decodable {
    struct Whisper: Decodable {
        struct Run: Decodable { var count: Int; var level: Float }
        var config: Config
        var frames: [Run]
    }
    var whisper: Whisper

    struct Spec: Decodable {
        var quietFramesBefore: Int
        var loudFrames: Int
        var quietFramesAfter: Int?
        var expectedKind: String
        var minSamples: Int
    }

    var selftest: Spec
    var closesAtCap: Spec
    var head: Spec
}

struct PaneRouteFixture: Decodable {
    struct Pane: Decodable {
        var id: String
        var window: String
        var title: String
        var command: String
    }

    struct Match: Decodable {
        var name: String
        var dictation: String
        var agents: [String: [String]]
        var hits: [String]
    }

    struct Pick: Decodable {
        var pane: String?
        var confidence: Double
    }

    struct Policy: Decodable {
        var name: String
        var hits: [String]
        var pick: Pick?
        var send: String?
        var reason: String
    }

    struct Response: Decodable {
        var name: String
        var catalog: [String]
        var body: String
        var pick: Pick?
    }

    struct Extract: Decodable {
        var name: String
        var dictation: String
        var body: String?
    }

    struct Candidates: Decodable {
        var name: String
        var dictation: String
        var labels: [String]
        var candidates: [String]
    }

    struct BodyPick: Decodable {
        var choice: String?
        var confidence: Double
    }

    struct BodyResponse: Decodable {
        var name: String
        var catalog: [String]
        var body: String
        var pick: BodyPick?
    }

    struct ResolveBody: Decodable {
        var name: String
        var dictation: String
        var labels: [String]
        var pick: BodyPick?
        var body: String?
        var reason: String
    }

    var catalog: [Pane]
    var match: [Match]
    var policy: [Policy]
    var jev_responses: [Response]
    var extract: [Extract]
    var candidates: [Candidates]
    var body_jev_responses: [BodyResponse]
    var resolve_body: [ResolveBody]
}

struct WakeVerdictFixture: Decodable {
    struct Action: Decodable { var name: String; var wakeWords: [String] }
    struct Segment: Decodable { var text: String; var startMs: Int; var reading: String? }
    struct Expect: Decodable { var set: String; var bodyMs: Int? }
    struct Check: Decodable { var extent: String; var tailMs: Int?; var expect: Expect? }
    struct Case: Decodable {
        var name: String
        var wakeWords: [String]
        var actions: [Action]
        var segments: [Segment]
        var checks: [Check]
    }
    var cases: [Case]
}

var failures: [String] = []
let args = CommandLine.arguments
guard args.count == 5 else {
    FileHandle.standardError.write(Data("usage: swift-parity text_matching.json segmenter.json pane_route.json wake_verdict.json\n".utf8))
    exit(2)
}

let decoder = JSONDecoder()
let textFixture = try decoder.decode(TextFixture.self, from: Data(contentsOf: URL(fileURLWithPath: args[1])))
let segmenterFixture = try decoder.decode(SegmenterFixture.self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
let paneFixture = try decoder.decode(PaneRouteFixture.self, from: Data(contentsOf: URL(fileURLWithPath: args[3])))

for item in textFixture.normalization {
    let actual = normalize(item.input)
    check(actual == item.expected, "normalize \(item.name) expected=\(item.expected) actual=\(actual)")
}
check(NoWakePolicy.minAgreedCharacters == textFixture.agreement_min, "agreement minimum")
for item in textFixture.agreement {
    let actual = NoWakePolicy.agreedCharacters(item.a, item.b)
    check(actual == item.expected, "agreement \(item.name) expected=\(item.expected) actual=\(actual)")
}

let segmenterConfig = Config(
    wakeWords: ["test"],
    command: "true",
    maxSeconds: 2.5,
    hangoverMs: 300,
    prerollMs: 300,
    minSpeechMs: 300,
    vadRatio: 3.0,
    vadMinRMS: 0.005
)
checkSegmenter(segmenterFixture.selftest, config: segmenterConfig)
checkSegmenter(segmenterFixture.closesAtCap, config: segmenterConfig)
checkSegmenter(segmenterFixture.head, config: segmenterConfig)

let whisper = segmenterFixture.whisper
var room = Segmenter(cfg: whisper.config)
let background = (0..<frameLen).map { Float($0.isMultiple(of: 2) ? 20 : -20) / 32768 }
for _ in 0..<40 { _ = room.push(background) }
if let rms = room.whisperRMS {
    let soft = (0..<16000).map { Float($0.isMultiple(of: 2) ? 33 : -33) / 32768 }
    let body = soft + [Float](repeating: 1000 / 32768, count: 16000) + soft
    var noise = Array(repeating: background, count: 20).flatMap { $0 }
    noise[100] = 0.3
    let wav = NoWakePolicy.whisperSamples(noise + body + noise, rms: rms, padded: true)
    check(wav.count == body.count + 1920 + 2400 && wav.dropFirst(1920).dropLast(2400).elementsEqual(body),
          "whisper WAV keeps both quiet edges with limited room noise")
    check(NoWakePolicy.whisperSamples(soft, rms: rms).count == soft.count, "quiet voice counts toward minHandoffMs")
    check(NoWakePolicy.whisperSamples(noise, rms: rms, padded: true).isEmpty, "no WAV for room noise and a click")
} else {
    check(false, "whisper mode supplies the room level for handoff")
}
for (cfg, enabled) in [(segmenterConfig, false), (whisper.config, true)] {
    var seg = Segmenter(cfg: cfg)
    var events: [Segmenter.Event] = []
    for run in whisper.frames {
        let frame = [Float](repeating: run.level, count: frameLen)
        for _ in 0..<run.count {
            if let event = seg.push(frame) { events.append(event) }
        }
    }
    if enabled, events.count == 1, case .utterance(let samples) = events[0] {
        check(samples.filter { $0 == 0.0005 }.count == 20 * frameLen, "whisper mode keeps both syllables at the original level")
    } else {
        check(!enabled && events.isEmpty, "one quiet utterance only in whisper mode")
    }
}

let panes = paneFixture.catalog.map { PaneLabel(id: $0.id, window: $0.window, title: $0.title, command: $0.command) }
for item in paneFixture.match {
    let actual = matchingPanes(item.dictation, panes, agents: item.agents).map { $0.id }
    check(actual == item.hits, "pane match \(item.name) expected=\(item.hits) actual=\(actual)")
}
for item in paneFixture.policy {
    let hits = item.hits.map { PaneLabel(id: $0, window: "", title: "", command: "") }
    let pick = item.pick.map { JevPick(pane: $0.pane, confidence: $0.confidence) }
    let decision = decideRoute(hits, pick)
    check(decision.pane == item.send && decision.reason == item.reason,
          "pane policy \(item.name) expected=\(item.send ?? "nil") (\(item.reason)) actual=\(decision.pane ?? "nil") (\(decision.reason))")
}
for item in paneFixture.jev_responses {
    let actual = parseJevPick(parseJevAnswers(Data(item.body.utf8)), catalog: item.catalog)
    let expected = item.pick.map { JevPick(pane: $0.pane, confidence: $0.confidence) }
    check(actual == expected, "jev parse \(item.name)")
}
for item in paneFixture.extract {
    let actual = extractSendBody(item.dictation)
    check(actual == item.body, "pane extract \(item.name) expected=\(item.body ?? "nil") actual=\(actual ?? "nil")")
}
for item in paneFixture.candidates {
    let actual = sendBodyCandidates(item.dictation, labels: item.labels)
    check(actual == item.candidates, "pane candidates \(item.name) expected=\(item.candidates) actual=\(actual)")
}
for item in paneFixture.body_jev_responses {
    let actual = parseJevBodyPick(parseJevAnswers(Data(item.body.utf8)), catalog: item.catalog)
    let expected = item.pick.map { JevBodyPick(choice: $0.choice, confidence: $0.confidence) }
    check(actual == expected, "body jev parse \(item.name)")
}
for item in paneFixture.resolve_body {
    let pick = item.pick.map { JevBodyPick(choice: $0.choice, confidence: $0.confidence) }
    let actual = resolveSendBody(item.dictation, labels: item.labels, bodyPick: pick)
    check(actual.body == item.body && actual.reason == item.reason,
          "resolve body \(item.name) expected=\(item.body ?? "nil") (\(item.reason)) actual=\(actual.body ?? "nil") (\(actual.reason))")
}

let wakeFixture = try decoder.decode(WakeVerdictFixture.self, from: Data(contentsOf: URL(fileURLWithPath: args[4])))
for item in wakeFixture.cases {
    let json: [String: Any] = ["wakeWords": item.wakeWords, "command": "true",
                               "macOS": ["actions": item.actions.map { ["name": $0.name, "wakeWords": $0.wakeWords, "url": "alter://fixture"] }]]
    let cfg = try decoder.decode(Config.self, from: JSONSerialization.data(withJSONObject: json))
    let runs = item.segments.flatMap { segment -> [(text: String, start: Double?, end: Double?)] in
        let start = Double(segment.startMs) / 1000
        if segment.reading != nil { return [(segment.text, start, start + 0.1 * Double(segment.text.count))] }
        return segment.text.enumerated().map { (String($1), start + 0.1 * Double($0), start + 0.1 * Double($0 + 1)) }
    }
    let tr = Transcript(runs: runs)
    for row in item.checks {
        let closed = row.extent == "closed"
        let verdict = wakeVerdict(tr, sets: wakeSets(cfg), tailSilentFrames: (row.tailMs ?? 0) / 30, closed: closed)
        let actual = verdict.map { "\($0.action?.name ?? "default") body=\($0.start.map { String(Int(($0.cutAt * 1000).rounded())) } ?? "nil")" } ?? "nil"
        let expected = row.expect.map { "\($0.set) body=\($0.bodyMs.map(String.init) ?? "nil")" } ?? "nil"
        check(actual == expected, "wake verdict \(item.name) \(closed ? "closed" : "probe tail=\(row.tailMs ?? 0)") expected=\(expected) actual=\(actual)")
    }
}

do {
    let json: [String: Any] = ["wakeWords": ["test"], "command": "true", "maxSeconds": 2.5, "hangoverMs": 300, "prerollMs": 300, "minSpeechMs": 300,
                               "vadRatio": 3, "vadMinRMS": 0.005, "macOS": ["actions": [["name": "progress", "wakeWords": ["プログレス"], "url": "alter://fixture"]]]]
    let actionCfg = try decoder.decode(Config.self, from: JSONSerialization.data(withJSONObject: json))
    func trace(_ cfg: Config) -> [String] {
        var seg = Segmenter(cfg: cfg)
        let quiet = [Float](repeating: 0.0001, count: frameLen)
        let loud = (0..<frameLen).map { i in Float(0.2 * sin(Float(i) * 0.5)) }
        var fired: [String] = []
        for (index, isLoud) in (Array(repeating: false, count: 7) + Array(repeating: true, count: 40) + Array(repeating: false, count: 12)).enumerated() {
            if seg.push(isLoud ? loud : quiet) == nil, let buf = seg.probe() { fired.append("\(index):\(buf.count):\(seg.tailSilentFrames)") }
        }
        return fired
    }
    var noAction = actionCfg
    noAction.macOS = nil
    check(trace(actionCfg) == ["48:23520:2", "51:24960:5"], "action without earlyWakeMs probes at the gaps only: \(trace(actionCfg))")
    check(trace(noAction).isEmpty, "no action and no earlyWakeMs never probes: \(trace(noAction))")
}

if failures.isEmpty {
    print("PASS gap probe without earlyWakeMs")
    print("PASS wake verdict fixtures")
    print("PASS behavior fixtures")
    print("PASS pane route fixtures")
    print("PASS pane extract fixtures")
    print("PASS pane candidates fixtures")
    print("PASS pane body resolve fixtures")
} else {
    for failure in failures {
        FileHandle.standardError.write(Data("FAIL \(failure)\n".utf8))
    }
    exit(1)
}

func check(_ condition: Bool, _ message: String) {
    if !condition {
        failures.append(message)
    }
}

func checkSegmenter(_ spec: SegmenterFixture.Spec, config: Config) {
    var segmenter = Segmenter(cfg: config)
    let quiet = [Float](repeating: 0.0001, count: frameLen)
    let loud = (0..<frameLen).map { i in Float(0.2 * sin(Float(i) * 0.5)) }
    var seen: Segmenter.Event?
    for _ in 0..<spec.quietFramesBefore {
        _ = segmenter.push(quiet)
    }
    for _ in 0..<spec.loudFrames {
        if seen == nil {
            seen = segmenter.push(loud)
        }
    }
    for _ in 0..<(spec.quietFramesAfter ?? 0) {
        if seen == nil {
            seen = segmenter.push(quiet)
        }
    }
    let actualKind: String
    let sampleCount: Int
    switch seen {
    case .utterance(let samples):
        actualKind = "utterance"
        sampleCount = samples.count
    case .head(let samples):
        actualKind = "head"
        sampleCount = samples.count
    case .tail(let samples):
        actualKind = "tail"
        sampleCount = samples.count
    case nil:
        actualKind = "<none>"
        sampleCount = 0
    }
    check(actualKind == spec.expectedKind, "segmenter expected \(spec.expectedKind) actual \(actualKind)")
    check(sampleCount >= spec.minSamples, "segmenter sample count for \(spec.expectedKind)")
}

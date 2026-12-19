#!/usr/bin/env python3
import json, os, pathlib, re, subprocess, sys, tempfile, time, unicodedata

P = pathlib.Path
root = P(__file__).resolve().parents[3]
app = root / ".build/VoiceSwitch.app"
binary = app / "Contents/MacOS/voice-switch"
sw = "com.superduper.superwhisper"
recordings = P.home() / "Documents/superwhisper/recordings"
log = P.home() / "Library/Logs/voice-switch.log"
helper = P(__file__).with_name("windows.swift")
text = "明日の会議の資料を作って。来週の予定を教えてください。よろしくお願いします。"
mode = sys.argv[1] if len(sys.argv) == 2 else "doctor"
if mode not in ("doctor", "repeat", "history"):
    sys.exit("doctor | repeat | history")

def run(*args):
    return subprocess.check_output(args, text=True, timeout=25).strip()

def apple(*lines):
    return run("osascript", *[x for line in lines for x in ("-e", line)])

def require(ok, why):
    if not ok:
        raise RuntimeError(why)

def doctor():
    errors = []
    if mode=="history" and not os.environ.get("VS_TEST_IME"): errors.append("VS_TEST_IME に有効な日本語入力ソース ID を指定")
    def test(name, check):
        try:
            if not check(): errors.append(name)
        except Exception as e:
            errors.append(f"{name} ({e})")
    test("make app", lambda: binary.is_file() and not run("codesign", "-v", str(app)))
    test("VoiceSwitch を終了", lambda: subprocess.call(["pgrep","-x","voice-switch"], stdout=subprocess.DEVNULL) == 1)
    test("open -a superwhisper", lambda: run("pgrep","-x","superwhisper").isdigit())
    test("録音を終了", lambda: not re.search(r'w .*recordings/.*/output\.ogg', run("lsof","-p",run("pgrep","-x","superwhisper"))))
    test("専用モードの設定", lambda: all(json.loads((recordings.parent/"modes/input.json").read_text()).get(k)==v for k,v in
         dict(key="input", name="input-voice-switch", autoPaste=False, realtimeOutput=True).items()))
    test("録音キーを Option+Shift+J に設定", lambda: all(json.loads(run("defaults","read",sw,"KeyboardShortcuts_toggleRecording"))[k]==v
          for k,v in dict(carbonModifiers=2560,carbonKeyCode=38).items()))
    test("ABC、画面収録、アクセシビリティ",lambda:run("swift",str(helper),"doctor"))
    test("Kyoko 音声を追加",lambda: re.search(r"(?m)^Kyoko ", run("say","-v","?")))
    test("マイクとスピーカーを選択",lambda: "Default Input Device: Yes" in run("system_profiler","SPAudioDataType") and
         apple("return (output muted of (get volume settings)) is false and (output volume of (get volume settings)) > 0")=="true")
    if mode=="history" and os.environ.get("VS_TEST_IME"):
        test("日本語入力ソースの ID を確認",lambda: run("swift",str(helper),os.environ["VS_TEST_IME"],"--check")=="TISTypeKeyboardInputMode")
    require(not errors, "\n".join(errors))
    print("PASS doctor",flush=True)

def norm(s):
    return "".join(c for c in s if not c.isspace() and not unicodedata.category(c).startswith("P"))

def windows():
    return [line.split() for line in run(str(out/"windows")).splitlines()]

def snap(label, bundle, exclude=()):
    for owner, wid, width, height in windows():
        if owner == bundle and wid not in exclude:
            run("screencapture","-x","-l"+wid,str(out/(label+".png")))
            return True
    return False

def rows():
    return [json.loads(line) for line in journal.read_text().splitlines()] if journal.exists() else []

def trial(tag):
    path = out/(out.name+"-"+tag+".txt")
    path.touch()
    run("open","-a","TextEdit",str(path))
    time.sleep(1)
    target = 'tell application "TextEdit" to '
    def focused():
        return apple(target+f'return frontmost and path of front document is "{path}"')=="true"
    def body():
        return apple(target+f'return text of document "{path.name}" as string')
    try:
        drive(tag, focused, body)
    finally:
        if tag=="blocked": run(str(out/"windows"),"com.apple.keylayout.ABC")
        apple(target+f'close document "{path.name}" saving no')

def drive(tag, focused, body):
    require(focused() and not body(), "空の試験書類が前面にない")
    run(str(out/"windows"), os.environ["VS_TEST_IME"] if tag=="blocked" else "com.apple.keylayout.ABC")
    snap(tag+"-before","com.apple.TextEdit")
    prior = {w[1] for w in windows() if w[0]==sw}
    for _ in range(45):
        last = session().split("dictation session: automatic rule=")
        if len(last)==1 or any(e in last[-1] for e in ["delivery: done","delivery: failed","dictation dropped:","dictation cancelled:"]):
            break
        time.sleep(.4)
    else:
        raise RuntimeError("別の発話が進行中")
    pos = log.stat().st_size
    def events():
        with log.open("rb") as f:
            f.seek(pos)
            return f.read().decode(errors="replace")
    changes = []
    player = subprocess.Popen(["afplay",str(out/"speech.aiff")])
    try:
        live = False
        time.sleep(2)
        while player.poll() is None:
            if snap(tag+("-next" if live else "-live"),sw,prior) and player.poll() is None:
                live = True
            time.sleep(.35)
        before = events()
        player.wait(timeout=15)
        require(focused() and not body(), "終了前に本文またはフォーカスが変化")
        start = time.monotonic()
        if tag != "silence":
            require("dictation session: automatic rule=" in before and "dictation session: end" not in events()
                    and "hotkey: tap installed" in session(), "自動録音またはキー監視が未開始")
            apple('tell application "System Events" to key code 38 using {option down, shift down}')
        elapsed = None
        while time.monotonic()-start < 23:
            value = body()
            if value != (changes[-1] if changes else ""):
                changes.append(value)
                if elapsed is None: elapsed = time.monotonic()-start
            if re.search(r"delivery: (done|failed)", events()):
                snap(tag+"-hud","local.voice-switch")
                time.sleep(1.5)
                break
            time.sleep(.1)
        value = body()
        if value != (changes[-1] if changes else ""): changes.append(value)
        snap(tag+"-after","com.apple.TextEdit")
        trace = events()
        (out/(tag+".json")).write_text(json.dumps(dict(changes=changes,seconds=elapsed),ensure_ascii=False))
        sid = re.findall(r"session: end reason=(\w+).*?sid=([a-f0-9-]+)",trace)
        require(len(sid)==1 and sid[0][0]==("Silence" if tag=="silence" else "FinishCommand"), "終了操作が一致しない")
        ident = sid[0][1]
        records = [r for r in rows() if r["id"]==ident]
        print(tag, "sid",ident,"seconds",elapsed,"changes",len(changes),"rows",len(records),flush=True)
        require(live and "direct recording: microphone active" in before and "superwhisper handoff: open audio" not in trace, "R1 発話中の直接録音なし")
        ids = re.findall(r"direct recording: started id=(\d+) sid="+ident,trace)
        require(len(ids)==1 and ids[0] not in used,"録音の重複または欠落")
        used.add(ids[0])
        meta=json.loads((recordings/ids[0]/"meta.json").read_text())
        require(meta.get("realtimeEnabled") and meta.get("modeName")=="input-voice-switch","リアルタイム専用モードではない")
        require(len(records)==1 and norm(records[0]["text"])==norm(text),"履歴に正解が一件必要")
        if tag in ("blocked","silence"):
            require(not changes and records[0]["delivery"]=="history", "履歴だけに残ること")
            if tag=="blocked": require("delivery: failed" in trace and "delivery: done" not in trace,"誤った成功表示")
        else:
            require(changes==[records[0]["text"]] and records[0]["delivery"]=="paste" and "delivery: done" in trace, "R2 入力・履歴・HUDが不一致")
    finally:
        if player.poll() is None: player.terminate(); player.wait()
        (out/(tag+".log")).write_text(events())

doctor()
if mode=="doctor": sys.exit(0)
out=P(tempfile.mkdtemp(prefix="vs-realtime-",dir="/tmp")).resolve()
print("Evidence",out,flush=True)
journal=out/"journal.jsonl"
used=set()
run("swiftc",str(helper),"-o",str(out/"windows"))
run("say","-v","Kyoko","-r","145","-o",str(out/"speech.aiff"),text)
cfg=json.loads((root/"config.example.macos-wake-merge.json").read_text())
cfg["macOS"]["autoWakeMerge"]=True
cfg["dictation"].update(noWakeWord=dict(autoIdle=True,endSilenceMs=2500),echoCancellation=False,
    journalDir=str(journal),pasteMode="input",preserveTranscriptModeNames=["input-voice-switch"])
config=out/"config.json"
config.write_text(json.dumps(cfg,ensure_ascii=False))
offset=log.stat().st_size if log.exists() else 0
def session():
    with log.open("rb") as f:
        f.seek(offset)
        return f.read().decode(errors="replace")
proc=subprocess.Popen([str(binary)], env=dict(os.environ,VOICE_SWITCH_CONFIG=str(config)),stdout=subprocess.DEVNULL)
try:
    for _ in range(150):
        if proc.poll() is not None: break
        if log.exists() and "listening on" in session() and run("defaults","read",sw,"activeModeKey")=="input": break
        time.sleep(.1)
    require(proc.poll() is None and "listening on" in session() and run("defaults","read",sw,"activeModeKey")=="input","起動失敗")
    time.sleep(2)
    for tag in (["one","two","three"] if mode=="repeat" else ["silence","blocked"]):
        trial(tag)
    print("PASS automated checks; inspect live images for R1")
finally:
    if proc.poll() is None:
        if run("pgrep","-x","voice-switch")==str(proc.pid):
            apple('tell application id "local.voice-switch" to quit')
        proc.wait(timeout=55)
    (out/"session.log").write_text(session())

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
if mode not in ("doctor", "repeat", "history", "wezterm", "cmdj", "opaque"):
    sys.exit("doctor | repeat | history | wezterm | cmdj | opaque")
keys = P.home() / "Library/Logs/hammerspoon-cmdj.log"

def run(*args):
    return subprocess.check_output(args, text=True, timeout=25).strip()

def apple(*lines):
    return run("osascript", *[x for line in lines for x in ("-e", line)])

def require(ok, why):
    if not ok:
        raise RuntimeError(why)

def doctor():
    errors = []
    def test(name, check):
        try:
            if not check(): errors.append(name)
        except Exception as e:
            errors.append(f"{name} ({e})")
    if mode=="wezterm":
        test("VS_TEST_SESSION に WezTerm の tmux セッションを指定",lambda: os.environ.get("VS_TEST_SESSION") and
             run("tmux","display-message","-p","-t","="+os.environ["VS_TEST_SESSION"]+":","#{session_name}")==os.environ["VS_TEST_SESSION"])
        test("WezTerm を起動",lambda: run("pgrep","-x","wezterm-gui").isdigit())
    if mode in ("cmdj","opaque"):
        test("Hammerspoon を起動し Cmd+J の記録を有効に", lambda: run("pgrep","-x","Hammerspoon").isdigit() and keys.is_file())
    test("make app", lambda: binary.is_file() and not run("codesign", "-v", str(app)))
    test("VoiceSwitch を終了", lambda: subprocess.call(["pgrep","-x","voice-switch"], stdout=subprocess.DEVNULL) == 1)
    test("open -a superwhisper", lambda: run("pgrep","-x","superwhisper").isdigit())
    test("録音を終了", lambda: not re.search(r'w .*recordings/.*/output\.ogg', run("lsof","-p",run("pgrep","-x","superwhisper"))))
    test("専用モードの設定", lambda: all(json.loads((recordings.parent/"modes/input.json").read_text()).get(k)==v for k,v in
         dict(key="input", name="input-voice-switch", autoPaste=False, realtimeOutput=True).items()))
    test("録音キーを Option+Shift+J に設定", lambda: all(json.loads(run("defaults","read",sw,"KeyboardShortcuts_toggleRecording"))[k]==v
          for k,v in dict(carbonModifiers=2560,carbonKeyCode=38).items()))
    test("画面収録、アクセシビリティ",lambda:run("swift",str(helper),"doctor"))
    test("Kyoko 音声を追加",lambda: re.search(r"(?m)^Kyoko ", run("say","-v","?")))
    test("マイクとスピーカーを選択",lambda: "Default Input Device: Yes" in run("system_profiler","SPAudioDataType") and
         apple("return (output muted of (get volume settings)) is false and (output volume of (get volume settings)) > 0")=="true")
    if os.environ.get("VS_TEST_IME"):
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
            # The window can close between the listing and the capture.
            return subprocess.call(["screencapture","-x","-l"+wid,str(out/(label+".png"))])==0
    return False

def rows():
    return [json.loads(line) for line in journal.read_text().splitlines()] if journal.exists() else []

def wezterm_trial(tag):
    target = "="+os.environ["VS_TEST_SESSION"]+":"
    original = run("tmux","display-message","-p","-t",target,"#{window_id}")
    dest = out/(tag+".raw")
    sink = """import os,sys,tty
tty.setraw(0)
with open(sys.argv[1],"xb",buffering=0) as f:
    while data:=os.read(0,4096): f.write(data)
"""
    pane = run("tmux","new-window","-dP","-F","#{pane_id}","-t",target,sys.executable,"-c",sink,str(dest))
    def active():
        return run("tmux","display-message","-p","-t",target,"#{pane_id}")==pane
    def focused():
        return active() and apple('tell application "System Events" to return bundle identifier of first process whose frontmost is true')=="com.github.wez.wezterm"
    try:
        run("tmux","select-window","-t",pane)
        run("open","-b","com.github.wez.wezterm")
        time.sleep(1)
        drive(tag, focused, lambda: dest.read_text())
    finally:
        if active(): run("tmux","select-window","-t",original)
        run("tmux","kill-pane","-t",pane)

def opaque_trial(tag):
    # A field that shows Accessibility a group, not a text role: the kind Muse, browsers and custom editors show.
    dest = out/(tag+".pasted")
    dest.write_text("")
    # Why an app bundle: macOS lets `open` bring an app to the front, but not a bare process that asks for it itself.
    bundle = out/"vs-opaque.app"
    exe = bundle/"Contents/MacOS/vs-opaque"
    if not exe.exists():
        exe.parent.mkdir(parents=True)
        run("swiftc",str(P(__file__).with_name("opaque.swift")),"-o",str(exe))
        (bundle/"Contents/Info.plist").write_text('<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>'
            '<key>CFBundleExecutable</key><string>vs-opaque</string><key>CFBundleIdentifier</key><string>local.vs-opaque</string>'
            '<key>CFBundlePackageType</key><string>APPL</string></dict></plist>')
    # blocked: the pad shows a button, a place that is known not to take typing.
    run("open","-n","-a",str(bundle),"--args",str(dest),*(["button"] if tag=="blocked" else []))
    def focused():
        return apple('tell application "System Events" to return bundle identifier of first process whose frontmost is true')=="local.vs-opaque"
    try:
        for _ in range(10):
            time.sleep(1)
            if focused(): break
            run("open","-a",str(bundle))
        require(focused(), "試験の窓が前面に来ない: 前面は "+apple('tell application "System Events" to return name of first process whose frontmost is true'))
        drive(tag, focused, lambda: dest.read_text())
    finally:
        subprocess.run(["pkill","-f",str(exe)])
        time.sleep(1)
        if tag=="nomerge":
            run("open","-g","-b",sw)
            time.sleep(5)

def trial(tag):
    if mode=="wezterm": return wezterm_trial(tag)
    if mode=="opaque": return opaque_trial(tag)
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
        apple(target+f'close document "{path.name}" saving no')

def drive(tag, focused, body):
    require(focused() and not body(), "空の試験書類が前面にない")
    # opaque runs with the user's own input method selected when VS_TEST_IME names it: selecting one must not block a paste.
    run(str(out/"windows"), mode=="opaque" and os.environ.get("VS_TEST_IME") or "com.apple.keylayout.ABC")
    if mode!="wezterm": snap(tag+"-before","com.apple.TextEdit")
    prior = {w[1] for w in windows() if w[0]==sw}
    for _ in range(45):
        last = session().split("dictation session: automatic rule=")
        if len(last)==1 or any(e in last[-1] for e in ["delivery: done","delivery: failed","dictation dropped:","dictation cancelled:"]):
            break
        time.sleep(.4)
    else:
        raise RuntimeError("別の発話が進行中")
    previous = len(rows())
    pos = log.stat().st_size
    def events():
        with log.open("rb") as f:
            f.seek(pos)
            return f.read().decode(errors="replace")
    changes = []
    if tag=="nomerge":
        # Superwhisper quits while the speech still plays, so it is gone when the finish key arrives and returns nothing
        # to merge. Quitting after the speech left 2.5 s of silence, which ended the recording before the key (09:01:58).
        subprocess.Popen(["sh","-c",f"sleep 4; osascript -e 'tell application id \"{sw}\" to quit'"])
    player = subprocess.Popen(["afplay",str(out/("speech-stop.aiff" if tag=="stop" else "speech.aiff"))])
    try:
        live = False
        time.sleep(2)
        while player.poll() is None:
            if snap(tag+("-next" if live else "-live"),sw,prior) and player.poll() is None:
                live = True
            time.sleep(.35)
        before = events()
        player.wait(timeout=15)
        require(focused(), "終了前にフォーカスが変化")
        premature = body()
        start = time.monotonic()
        if tag == "stop":
            # The recording ends on the spoken stop word; no key is pressed.
            require("dictation session: automatic rule=" in before, "自動録音が未開始")
        elif tag != "silence":
            require("dictation session: automatic rule=" in before and "dictation session: end" not in events()
                    and "hotkey: tap installed" in session(), "自動録音またはキー監視が未開始")
            if mode in ("cmdj","opaque"):
                # The user's real finish key: Hammerspoon waits 300 ms, asks lsof who owns the mode, then sends the toggle.
                mark = keys.stat().st_size
                apple('tell application "System Events" to key code 38 using {command down}')
                time.sleep(1)
                require(b"cmdj: pressed" in keys.read_bytes()[mark:], "Cmd+J が Hammerspoon に届いていない")
            else:
                apple('tell application "System Events" to key code 38 using {option down, shift down}')
        elapsed = None
        while time.monotonic()-start < (60 if tag=="nomerge" else 23):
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
        if mode!="wezterm": snap(tag+"-after","com.apple.TextEdit")
        trace = events()
        (out/(tag+".json")).write_text(json.dumps(dict(changes=changes,seconds=elapsed),ensure_ascii=False))
        sid = re.findall(r"session: end reason=(\w+).*?sid=([a-f0-9-]+)",trace)
        require(not premature, "終了前に本文が変化")
        require(len(sid)==1 and sid[0][0]==dict(silence="Silence",stop="StandaloneStop").get(tag,"FinishCommand"), "終了操作が一致しない: "+str(sid))
        ident = sid[0][1]
        require(ident not in sessions and len(rows())==previous+1, "新しい発話IDと新規履歴一件が必要")
        sessions.add(ident)
        records = [r for r in rows()[previous:] if r["id"]==ident]
        print(tag, "sid",ident,"seconds",elapsed,"changes",len(changes),"rows",len(records),flush=True)
        if tag=="nomerge":
            require("wake merge: pasted what voice-switch heard, delivery=paste" in trace and "delivery: done" in trace
                    and len(changes)==1 and norm(changes[0]).startswith("明日の会議") and records[0]["delivery"]=="paste",
                    "Superwhisper の結果が無いとき、聞き取った本文を貼ること")
            return
        require(live and any("direct recording: microphone active" in line and "sid="+ident in line for line in before.splitlines()) and "superwhisper handoff: open audio" not in trace, "R1 発話中の直接録音なし")
        ids = re.findall(r"direct recording: started id=(\d+) sid="+ident,trace)
        require(len(ids)==1 and ids[0] not in used,"録音の重複または欠落")
        used.add(ids[0])
        meta=json.loads((recordings/ids[0]/"meta.json").read_text())
        require(meta.get("realtimeEnabled") and meta.get("modeName")=="input-voice-switch","リアルタイム専用モードではない")
        if mode=="wezterm":
            raw = norm(meta.get("result",""))
            require(raw and "明日の会議" not in raw, "途中からの録音を確認できない")
            require(norm(value).startswith("明日の会議") and norm(value).count("明日の会議")==1, "録音開始前の冒頭が欠落または重複")
        # opaque checks where the text lands, not how well it was heard; R2 keeps the exact-text rule.
        require(len(records)==1 and (mode=="opaque" or norm(records[0]["text"])==norm(text)),"履歴に正解が一件必要")
        if tag in ("blocked","silence"):
            require(not changes and records[0]["delivery"]=="history", "履歴だけに残ること")
            if tag=="blocked": require("paste: refused" in trace and "delivery: failed" in trace and "delivery: done" not in trace,"誤った成功表示、または断った理由がログに無い")
        else:
            require(changes==[records[0]["text"]] and records[0]["delivery"]=="paste" and "delivery: done" in trace, "R2 入力・履歴・HUDが不一致")
            if tag=="stop": require("ストップ" not in value and norm(value).startswith("明日の会議"), "停止語が本文に残った")
    finally:
        if player.poll() is None: player.terminate(); player.wait()
        (out/(tag+".log")).write_text(events())

doctor()
if mode=="doctor": sys.exit(0)
out=P(tempfile.mkdtemp(prefix="vs-realtime-",dir="/tmp")).resolve()
print("Evidence",out,flush=True)
journal=out/"journal.jsonl"
used=set()
sessions=set()
run("swiftc",str(helper),"-o",str(out/"windows"))
run("say","-v","Kyoko","-r","145","-o",str(out/"speech.aiff"),text)
run("say","-v","Kyoko","-r","145","-o",str(out/"speech-stop.aiff"),text+"[[slnc 900]]入力ストップ")
cfg=json.loads((root/"config.example.macos-wake-merge.json").read_text())
cfg["macOS"]["autoWakeMerge"]=True
# Why: the speech plays at an ordinary speaking level (output volume 40), not loud. The defaults do not hear that;
# these are the user's own listening settings (2026-12-20).
cfg.update(whisperMode=True,vadMinRMS=0.005)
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
    for tag in (["one","two","three"] if mode in ("repeat","wezterm") else ["one","two"] if mode=="cmdj" else os.environ.get("VS_OPAQUE_TRIALS","one stop blocked nomerge").split() if mode=="opaque" else ["silence"]):
        trial(tag)
    print("PASS automated checks; inspect live images for R1")
finally:
    if proc.poll() is None:
        if run("pgrep","-x","voice-switch")==str(proc.pid):
            apple('tell application id "local.voice-switch" to quit')
        proc.wait(timeout=55)
    (out/"session.log").write_text(session())

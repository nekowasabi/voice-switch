#!/usr/bin/env python3
"""Voice Switch の起動後に最初のマイク再構成と音声受信を検査する。"""
import argparse
import datetime as dt
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess as sp
import tempfile
import time

APP = Path(".build/VoiceSwitch.app")
EXE = Path("Contents/MacOS/voice-switch")
LOG = Path.home() / "Library/Logs/voice-switch.log"
SUPPORT = Path.home() / "Library/Application Support/voice-switch"
EVENT = re.compile(r"^(\S+Z) (listening on |voice activity: |audio configuration changed, restarting input|paused$|tap: buffer |playback tap: |restart failed|main thread hung|input stalled|hud: )")


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def running():
    result = sp.run(["pgrep", "-x", "voice-switch"], text=True, capture_output=True)
    require(result.returncode in (0, 1), result.stderr)
    return result.stdout.split()


def doctor(mic):
    problems = []
    if running():
        problems.append("Voice Switch の録音終了後にメニューの「終了」を選ぶ。")
    if not os.access(APP / EXE, os.X_OK) or sp.run(["codesign", "--verify", "--deep", APP]).returncode:
        problems.append("リポジトリ直下で make app を実行する。")
    if (SUPPORT / "mode-restore.json").exists():
        problems.append("通常版で Superwhisper のモード復元を完了する。")
    try:
        audio = json.loads(sp.check_output(["system_profiler", "SPAudioDataType", "-json"], timeout=10))
    except sp.TimeoutExpired:
        raise SystemExit("音声機器の取得が10秒でタイムアウトしました。CoreAudio の応答を確認してください。")
    devices = [d for group in audio["SPAudioDataType"] for d in group.get("_items", [])]
    inputs = [d["_name"] for d in devices if d.get("coreaudio_device_input")]
    print("入力候補", inputs)
    if inputs.count(mic) != 1:
        problems.append("接続済みの一意な入力名を --mic に指定する。")
    if not any(d.get("coreaudio_default_audio_output_device") == "spaudio_yes" for d in devices):
        problems.append("システム設定の「サウンド」で出力先を選ぶ。")
    require(not problems, "\n".join(problems))
    digest = hashlib.sha256((APP / EXE).read_bytes()).hexdigest()
    print("準備完了", digest)
    return digest


def owned(binary):
    return [p for p in running() if sp.run(["ps", "-p", p, "-o", "comm="],
            text=True, capture_output=True).stdout.strip() == str(binary)]


def drive(mic, enabled, folder, digest):
    folder.mkdir()
    config = dict(locale="ja_JP", microphones=[mic], wakeWords=["検証用起動禁止九六七五"],
                  command="/usr/bin/true", dictation=dict(echoCancellation=enabled))
    path = folder / "config.json"
    path.write_text(json.dumps(config, ensure_ascii=False))
    with tempfile.TemporaryDirectory() as tmp:
        app = Path(tmp).resolve() / APP.name
        shutil.copytree(APP, app, symlinks=True)
        binary = app / EXE
        require(hashlib.sha256(binary.read_bytes()).hexdigest() == digest, "ビルドが変わりました")
        require(not running(), "他のインスタンスが起動しています")
        offset = LOG.stat().st_size if LOG.exists() else 0
        start = dt.datetime.now()
        pid = None
        events = []
        try:
            sp.run(["open", "-ng", "--env", "VOICE_SWITCH_CONFIG=" + str(path), app], check=True)
            deadline = time.monotonic() + 19
            with (folder / "events.log").open("w") as out:
                while time.monotonic() < deadline:
                    if not pid:
                        ids = owned(binary)
                        if ids:
                            pid, = ids
                            print(start.isoformat(), pid, binary, digest, file=out)
                    if LOG.exists():
                        with LOG.open("rb") as log:
                            log.seek(offset)
                            for raw in log:
                                if not raw.endswith(b"\n"):
                                    break
                                offset += len(raw)
                                line = raw.decode(errors="replace").strip()
                                if EVENT.match(line):
                                    events.append(line)
                                    print(line, file=out, flush=True)
                    if pid and ready(events, mic, enabled):
                        require(running() == [pid], "プロセスが交代または重複しました")
                        break
                    time.sleep(.1)
                else:
                    raise SystemExit("19秒以内に再構成後の入力を確認できません。events.log と macOS の権限を確認。")
        finally:
            for child in owned(binary):
                os.kill(int(child), 15)
            for _ in range(30):
                if not owned(binary):
                    break
                time.sleep(.1)
            require(not owned(binary), "検証版の終了失敗")
    predicate = f'processIdentifier == {pid} AND eventMessage CONTAINS "StartAndWaitForState returned error 60"'
    errors = sp.check_output(["/usr/bin/log", "show", "--style", "compact", "--start",
                              start.strftime("%Y-%m-%d %H:%M:%S"), "--predicate", predicate], text=True)
    (folder / "coreaudio.log").write_text(errors)
    changed, paused = interval(events)
    seconds = (paused - changed).total_seconds()
    timeout = "returned error 60" in errors
    print(folder.name, pid, seconds, timeout)
    return seconds, timeout


def interval(events):
    def stamp(key):
        line, = [l for l in events if key in l]
        return dt.datetime.fromisoformat(line.split()[0].replace("Z", "+00:00"))
    return stamp("audio configuration changed"), stamp("Z paused")


def ready(events, mic, enabled):
    text = "\n".join(events)
    require(not any(s in text for s in ("restart failed", "main thread hung", "input stalled", "playback tap: unavailable")), "入力開始エラー")
    if "Z paused" not in text or "audio configuration changed" not in text:
        return False
    before, after = text.split("Z paused", 1)
    for part in (before, after):
        if f"listening on {mic} at " not in part or "HAL detector=on" not in part:
            return False
        if ("playback tap: on" in part) != enabled or ("gate=on" if enabled else "gate=off") not in part:
            return False
    return "tap: buffer " in after


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=["doctor", "baseline", "reproduce", "check"])
    parser.add_argument("--mic", required=True)
    args = parser.parse_args()
    digest = doctor(args.mic)
    if args.action == "doctor":
        return
    root = Path(tempfile.mkdtemp(prefix="voice-switch-startup-")).resolve()
    print("証拠", root, flush=True)
    results = {}
    for enabled in ([False] if args.action == "baseline" else [False, True]):
        name = "on" if enabled else "off"
        results[name] = drive(args.mic, enabled, root / name, digest)
        (root / "results.json").write_text(json.dumps(results, indent=2))
    for name, (seconds, timeout) in results.items():
        if args.action == "reproduce" and name == "on":
            require(seconds >= 10 and timeout, "対象の停止を再現できませんでした")
        else:
            require(0 <= seconds < 10 and not timeout, f"{name} で長時間停止またはタイムアウト")
    print("PASS", args.action)


if __name__ == "__main__":
    main()

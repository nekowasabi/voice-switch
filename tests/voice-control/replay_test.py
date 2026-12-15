"""Run with python3 tests/voice-control/replay_test.py."""
import json
from pathlib import Path
import subprocess
import tempfile
import unittest

from replay import CONFIG, ROOT, grade, write_wav


def trial(*events, complete=True, case="separate"):
    lines = [(0, "begin\t1"), *events]
    if complete:
        lines.append((9000, "end"))
    log = "\n".join(f"replay\t{1_000_000_000 + ms * 1_000_000}\t{event}" for ms, event in lines)
    return grade(case, {"wake": 500, "stop": 3000, "auto": 500}, 3100, log)


class ReplayTests(unittest.TestCase):
    def test_file_short_read_cannot_pass_as_full_exposure(self):
        expected = 3100 * 16
        full, = trial((0, f"input\t{expected}"), case="near")
        short, = trial((0, f"input\t{expected - 512}"), case="near")
        self.assertTrue(full["correct"])
        self.assertFalse(short["complete"])
        self.assertIsNone(short["correct"])
        self.assertIsNone(short["exposure_ms"])

    def test_separate_clocks_and_draws(self):
        wake, stop = trial((530, "recognition\t音声入力"), (560, "phase\twaiting\t510"),
                           (590, "show\twaiting"), (620, "draw\twaiting"),
                           (800, "phase\trecording\t780"), (810, "show\trecording"),
                           (3020, "recognition\t入力ストップ"), (3040, "phase\tstopping\t3030"),
                           (3060, "show\tstopping"), (3080, "draw\tstopping"),
                           (3240, "phase\tended\t3210"), (3270, "show\tended"),
                           (3290, "draw\tprocessing"), (3300, "draw\tprocessing"))
        self.assertEqual((wake["audio_ms"], wake["confirmed_ms"], wake["draw_ms"]), (510, 560, 620))
        self.assertEqual((stop["preview_draw_ms"], stop["confirmed_ms"], stop["draw_ms"]), (3080, 3240, 3290))
        self.assertIsNone(stop["painted_ms"])

    def test_no_draw_or_provisional_stop_is_not_completion(self):
        wake, stop = trial((560, "phase\twaiting\t510"), (580, "show\twaiting"),
                           (3020, "phase\tstopping\t3000"), (3030, "show\tstopping"),
                           (3040, "draw\tprocessing"), (3500, "phase\tidle\t3480"))
        self.assertIsNone(wake["draw_ms"])
        self.assertFalse(stop["correct"])
        self.assertIsNone(stop["confirmed_ms"])
        self.assertIsNone(stop["draw_ms"])

    def test_premature_stop_feedback_does_not_win_the_timer(self):
        _, stop = trial((520, "phase\twaiting\t510"), (900, "phase\trecording\t900"),
                        (2740, "phase\tstopping\t2730"), (2800, "phase\trecording\t2790"),
                        (3050, "phase\tstopping\t3030"), (3210, "phase\tended\t3210"))
        self.assertEqual((stop["preview_count"], stop["early_previews"], stop["preview_ms"]), (2, 1, 3050))
        self.assertTrue(stop["correct"])

    def test_failed_early_missing_and_incomplete_trials(self):
        wake, stop = trial((440, "phase\twaiting\t420"), (500, "recognition-error"))
        self.assertTrue(wake["premature"])
        self.assertIsNone(wake["confirmed_ms"])
        self.assertEqual(wake["recognition_errors"], 1)
        self.assertFalse(stop["correct"])
        self.assertEqual(stop["body"], "")
        self.assertIsNone(trial(complete=False)[0]["correct"])

    def test_false_wake(self):
        row, = trial((650, "phase\twaiting\t630"), (910, "phase\trecording\t900"), case="near")
        self.assertEqual(row["false_wakes"], 1)
        self.assertFalse(row["correct"])

    def test_playback_requires_an_observed_reference(self):
        row, = trial(case="video")
        self.assertIsNone(row["correct"])
        row, = trial((1300, "playback\t18\t18"), case="video")
        self.assertTrue(row["correct"])
        row, = trial((650, "phase\twaiting\t630"), (1300, "playback\t18\t12"), case="video")
        self.assertFalse(row["correct"])

    def test_video_stop_needs_both_phrases_and_no_early_cut(self):
        first = [(550, "recognition\t音声入力"), (560, "phase\twaiting\t510"),
                 (840, "phase\trecording\t810"), (1400, "playback\t40\t12")]
        for body, reason, ok in [("今日は晴れです明日も晴れです", "Silence", True),
                                 ("今日は晴れです", "Silence", False),
                                 ("今日は晴れです明日も晴れです", "StandaloneStop", False)]:
            _, row = trial(*first, (2100, "cut\t" + reason), (2400, "body\t" + body), case="video-stop")
            self.assertEqual(row["correct"], ok)

    def test_auto_capture_precedes_independent_confirmation(self):
        row, = trial((570, "auto-open"), (570, "phase\twaiting\t570"),
                     (586, "show\twaiting"), (596, "draw\twaiting"),
                     (1050, "phase\tautoRecording\t1050"), (2020, "body\t今日は晴れです"), case="auto")
        self.assertEqual((row["capture_ms"], row["draw_ms"], row["confirmed_ms"]), (570, 596, 1050))
        self.assertTrue(row["correct"])
        missing, = trial((570, "auto-open"), (570, "phase\twaiting\t570"), case="auto")
        self.assertFalse(missing["correct"])

    def test_stop_with_an_impulse_needs_one_automatic_capture_and_stop_cut(self):
        events = [(600, "auto-open"), (1300, "phase\tautoRecording\t1290"),
                  (3300, "cut\tStandaloneStop"), (3300, "phase\tended\t3300")]
        for data, expected in [(events, True), (events[1:], False),
                               (events + [(3340, "cut\tSilence")], False),
                               (events[:2] + [(5500, "cut\tSilence")], False)]:
            stop, = trial(*data, case="auto-click-stop")
            self.assertEqual(stop["kind"], "stop")
            self.assertEqual(stop["correct"], expected)

    def test_fan_stop_must_be_decided_while_the_fan_is_running(self):
        for ms, expected in [(3099, True), (3100, False), (3370, False)]:
            with self.subTest(ms=ms):
                _, stop = trial((560, "phase\twaiting\t540"), (ms, "cut\tStandaloneStop"),
                                (ms, "phase\tended\t3090"), case="fan-stop")
                self.assertEqual(stop["correct"], expected)
                self.assertEqual(stop["confirmed_ms"], ms if expected else None)

    def test_room_noise_must_not_revoke_or_delay_a_stop(self):
        start = [(600, "auto-open"), (1300, "phase\tautoRecording\t1290"), (3010, "phase\tstopping\t3000")]
        end = [(3080, "cut\tStandaloneStop"), (3080, "phase\tended\t3060")]
        for events, expected in [(start + end, True), (start[:-1] + end, True),
                                 (start + [(3040, "phase\tautoRecording\t3030")] + end, False),
                                 (start + [(3100, "cut\tStandaloneStop"), (3100, "phase\tended\t3090")], False),
                                 (start + [(3080, "cut\tSilence"), end[-1]], False),
                                 (start + end + end, False)]:
            stop, = trial(*events, case="auto-room-stop")
            self.assertEqual(stop["correct"], expected)

    def test_auto_preview_is_stable_and_does_not_count_as_capture(self):
        onset = [(560, "phase\twaiting\t540"), (562, "show\twaiting"), (565, "draw\twaiting")]
        capture = [(630, "auto-open"), (1230, "phase\tautoRecording\t1230")]
        row, = trial(*onset, *capture, case="auto")
        self.assertEqual((row["draw_ms"], row["capture_ms"], row["confirmed_ms"]), (565, 630, 1230))
        flicker, = trial(*onset, (590, "phase\tidle\t570"), (624, "phase\twaiting\t600"), *capture, case="auto")
        self.assertFalse(flicker["correct"])
        click, = trial(*onset, (590, "phase\tidle\t570"), case="auto-clicks")
        self.assertFalse(click["correct"])

    def test_withheld_playback_is_still_counted_as_a_candidate(self):
        row, = trial((800, "auto-open"), (1900, "no-local-voice"), (2300, "playback\t70\t68"), case="auto-video")
        self.assertEqual((row["auto_candidates"], row["rejected_source"], row["auto_confirmations"]), (1, 1, 0))
        self.assertEqual(row["false_wakes"], 1)
        self.assertFalse(row["correct"])

    def test_auto_preview_is_not_the_wake_acknowledgement(self):
        before = [(100, "phase\tlistening\t90"), (200, "auto-open"), (550, "recognition\t音声入力")]
        wake, _ = trial(*before, (570, "phase\twaiting\t540"), (580, "show\twaiting"),
                        (586, "draw\twaiting"), (930, "phase\trecording\t900"), case="auto-wake")
        self.assertTrue(wake["correct"])
        self.assertEqual((wake["confirmed_ms"], wake["draw_ms"]), (570, 586))
        missing, _ = trial(*before, (900, "phase\trecording\t900"), case="auto-wake")
        self.assertFalse(missing["correct"])
        video, = trial((90, "phase\tlistening\t90"), (1200, "playback\t18\t12"), case="auto-video")
        self.assertEqual(video["false_wakes"], 1)

    def test_an_early_full_match_is_neither_a_miss_nor_a_latency_sample(self):
        wake, _ = trial((420, "recognition\t音声入力"), (430, "phase\twaiting\t390"))
        self.assertTrue(wake["correct"])
        self.assertTrue(wake["premature"])
        self.assertIsNone(wake["confirmed_ms"])
        partial, _ = trial((420, "recognition\t音声"), (430, "phase\twaiting\t390"))
        self.assertFalse(partial["correct"])

    def test_audio_consumption_is_not_the_decision_clock(self):
        wake, _ = trial((540, "recognition\t音声入力"), (550, "phase\twaiting\t450"))
        self.assertEqual(wake["confirmed_ms"], 550)
        self.assertFalse(wake["premature"])

    def test_quote_and_inline(self):
        _, quote = trial((540, "phase\twaiting\t510"), (1000, "phase\trecording\t990"),
                         (1600, "phase\tended\t1590"), case="quoted")
        self.assertEqual(quote["false_stops"], 1)
        wake, _ = trial((540, "phase\twaiting\t510"), case="inline")
        self.assertFalse(wake["correct"])

    @unittest.skipUnless((ROOT / ".build/release/voice-switch").is_file(), "requires the macOS release build")
    def test_100ms_tap_keeps_fractional_frames_between_bursts(self):
        with tempfile.TemporaryDirectory(dir=ROOT / ".build") as home:
            config, audio = Path(home) / "config.json", Path(home) / "silence.wav"
            config.write_text(json.dumps(CONFIG))
            write_wav(str(audio), [0] * 4960)
            env = {"HOME": home, "CFFIXED_USER_HOME": home, "VOICE_SWITCH_CONFIG": str(config), "SIMULATE_CHUNK_MS": "100"}
            run = subprocess.run([ROOT / ".build/release/voice-switch", "--simulate", audio, "replay"],
                                 env=env, text=True, capture_output=True, timeout=15, check=True)
            events = [s.split("\t") for s in run.stdout.splitlines() if s.startswith("replay\t")]
            start = next(int(e[1]) for e in events if e[2] == "begin")
            drained = next(int(e[1]) for e in events if e[2] == "drained")
            # 310 ms + the listener's 5 s tail completes in burst 54, not 59 bursts of 90 ms.
            self.assertGreaterEqual(drained - start, 5_400_000_000)
            self.assertEqual([int(e[3]) for e in events if e[2] == "burst"][:4], [0, 3, 6, 10])

    @unittest.skipUnless((ROOT / ".build/release/voice-switch").is_file(), "requires the macOS release build")
    def test_replay_rejects_unsafe_settings_before_opening_audio(self):
        with tempfile.TemporaryDirectory(dir=ROOT / ".build") as home:
            config = Path(home) / "config.json"
            env = {"HOME": home, "CFFIXED_USER_HOME": home, "VOICE_SWITCH_CONFIG": str(config)}
            command = [ROOT / ".build/release/voice-switch", "--simulate", str(Path(home) / "missing.wav"), "replay"]
            for settings, override, message in [
                ({}, {"CFFIXED_USER_HOME": home + "/other"}, "CFFIXED_USER_HOME"),
                ({}, {"VOICE_SWITCH_CONFIG": str(config.parent.parent / "missing.json")}, "CFFIXED_USER_HOME"),
                ({"dictation": None}, {}, "expected plain"),
                ({"dictation": {"missCaptureDir": home}}, {}, "expected plain"),
                ({"dictation": {"superwhisperMode": "fixture"}}, {}, "expected plain"),
                ({"skipWhileMicInUseBy": ["com.example.synthetic"]}, {}, "expected plain"),
                ({"macOS": {}}, {}, "expected plain"),
                ({"speakerEnrollment": "untrusted.json"}, {}, "expected plain"),
                ({"dictation": {"noWakeWord": {"autoIdle": True}, "superwhisperMode": "other"}}, {}, "expected plain"),
            ]:
                with self.subTest(settings=settings, override=override):
                    config.write_text(json.dumps({**CONFIG, **settings}), encoding="utf-8")
                    run = subprocess.run(command, env={**env, **override}, text=True, capture_output=True, timeout=5)
                    self.assertEqual(run.returncode, 1)
                    self.assertIn(message, run.stdout)


if __name__ == "__main__":
    unittest.main()

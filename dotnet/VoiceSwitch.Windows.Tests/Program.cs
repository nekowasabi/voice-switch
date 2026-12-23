using VoiceSwitch.Windows.Core;
using VoiceSwitch.Windows;
using VoiceSwitch.Windows.Tray;
using System.Diagnostics;
using System.Reflection;
using System.Collections.Immutable;
using System.Text;
using System.Text.Json;
using System.Runtime.InteropServices;
using System.IO.Pipes;

if (args is ["--child", var mode])
{
    return Child(mode);
}

using var superwhisper = FakeSuperwhisperRegistration.Install();
var tests = new (string Name, Func<TestOutcome> Test)[]
{
    // Why: TrayHost warns before the first Load, which would otherwise initialize the serializer for this test.
    ("a typo key in config.json warns once at launch and fails --check naming its path", () => Check(UnknownConfigKeyTests.TypoWarnsAtLaunchAndFailsCheck())),
    ("every committed example config has no unknown key on Windows", () => Check(UnknownConfigKeyTests.ExamplesHaveNoUnknownKeys())),
    ("an unknown key inside an array element is named with its index", () => Check(UnknownConfigKeyTests.NestedTypoIsNamedWithItsIndex())),
    ("members the config records only compute or ignore are unknown keys", () => Check(UnknownConfigKeyTests.ComputedMembersAreUnknown())),
    ("keys only macOS reads (platform_parity.json gaps, macOS) never warn on Windows", () => Check(UnknownConfigKeyTests.MacOnlyKeysDoNotWarn())),
    ("a literal key holding . or [n] is named, not taken for the setting it spells", () => Check(UnknownConfigKeyTests.LiteralDottedKeysAreNamed())),
    ("macOS-only keys are excused on Windows only in the case macOS reads them", () => Check(UnknownConfigKeyTests.MacOnlyKeysFollowTheMacCase())),
    ("a key written twice is reported once", () => Check(UnknownConfigKeyTests.DuplicateKeyIsReportedOnce())),
    ("launch without --check logs the unknown key warning", () => Check(UnknownConfigKeyTests.LaunchLogsTheWarning())),
    ("controlled handoff ignores results already present before launch", () => Check(NoWakeTests.FreshResultsOnly())),
    ("overlapping handoffs restore modes serially and suppress duplicate delivery", () => Check(NoWakeTests.OverlappingHandoffs())),
    ("mode recovery survives restart and preserves a user mode change", () => Check(NoWakeTests.ModeRecovery())),
    ("a timed-out handoff keeps its mode until the superwhisper run finishes", () => Check(NoWakeTests.KeepsModeUntilRunFinishes())),
    ("automatic audio without a verified no-auto-paste mode falls back to unpasted local history", () => Check(NoWakeTests.ControlledMode())),
    ("clearing history invalidates pending transcription", () => Check(NoWakeTests.ClearPendingHistory())),
    ("automatic wake gates and immutable provenance", () => Check(NoWakeTests.WakeRules())),
    ("enrolled speaker requires enough audio and a working model", () => Check(NoWakeTests.EnrolledSpeakerRequired())),
    ("automatic recording shows 録音中 only once two recognizers agree, drops a cough they disagree on, hands off when they fail, and pastes when ended by the stop word", () => Check(NoWakeTests.AutomaticWordAgreement())),
    ("an automatic session is dropped, not handed off, once Superwhisper starts recording during it", () => Check(NoWakeTests.AutomaticYieldsToSuperwhisperMidSession())),
    ("automatic runtime repeats sessions, fails closed on idle or microphone uncertainty, yields to a spoken wake word, records fragmented speech from its start, and logs playback-vs-mic levels at start and end", () => Check(NoWakeTests.AutomaticRuntime())),
    ("transcript shape counts letters and spots filler-only text without the text", () => Check(NoWakeTests.TranscriptShapeFields())),
    ("manual paste requires every safety observation", () => Check(NoWakeTests.PasteGuards())),
    ("local history expires, evicts, deduplicates and clears", () => Check(NoWakeTests.History())),
    ("history copy hotkey copies only the newest retained entry", () => Check(HistoryHotkeyCopiesNewest())),
    ("automatic delivery tries Superwhisper first and keeps only history; wake delivery skips history", () => Check(NoWakeTests.AutomaticDelivery())),
    ("wake telemetry records idle contexts without transcript text", () => Check(NoWakeTests.Telemetry())),
    ("stop verdict names standalone, trailing, window, tail and a probe's heard stop", () => Check(StopWindowTests.VerdictNamesTheStopKind())),
    ("voice control excludes silent preroll from the periodic wake probe", () => Check(VoiceControlTests.ProbeExcludesPreroll())),
    ("voice control trims the longest stop with the first body, even in one breath", () => Check(VoiceControlTests.FirstBodyStop())),
    ("voice control keeps quoted commands and a stop followed by more words", () => Check(VoiceControlTests.QuotedAndEmbeddedWords())),
    ("voice control opens the wake wait during automatic recording before the utterance closes", () => Check(VoiceControlTests.EarlyAutomaticWake())),
    ("voice control distinguishes a pause after a short wake from punctuation after the body", () => Check(VoiceControlTests.ShortWakePause())),
    ("voice control follows a playback change before a wake and retries a missing reference", () => Check(VoiceControlTests.PlaybackChange())),
    ("voice control keeps resumed speech when a stop window arrives late", () => Check(VoiceControlTests.ResumedAfterWindow())),
    ("a body head that completes after Finish reset the session logs no text", () => Check(StopWindowTests.StaleBodyHeadStaysPrivate())),
    ("handoff root decision keeps the short-path resolver's answer as given", () => Check(HandoffRootTests.DecisionKeepsTheShortName())),
    ("a real 8.3 short name of an intake-unsafe folder reaches Superwhisper unexpanded", HandoffRootTests.RealShortNameReachesSuperwhisper),
    ("a handoff root with .. or mixed separators is normalized alike by the decision and the submit", () => Check(HandoffRootTests.DecisionAndSubmitNormalizeAlike())),
    ("after an upgrade off the shared folder, its crash-left temporary mode is restored once", () => Check(HandoffRootTests.RecoversTheSharedRootAfterAnUpgrade())),
    ("after an upgrade off the shared folder, the start sweep removes its stale WAVs and follows no link", HandoffRootTests.SweepsTheSharedRootAfterAnUpgrade),
    ("the start sweep keeps stale WAVs whose names the handoff did not write", HandoffRootTests.SweepKeepsWavsTheHandoffDidNotName),
    ("normalizes punctuation and spaces", () => Check(Normalizes())),
    ("reading normalization folds katakana and width", () => Check(ReadingNormalizationFoldsKatakanaAndWidth())),
    ("decides wake and stop commands", () => Check(DecidesCommands())),
    ("segments one utterance from synthetic frames", () => Check(SegmentsSyntheticUtterance())),
    ("expands Windows environment paths", () => Check(ExpandsPaths())),
    ("PowerShell command lines stay short and run the script from a file", PowerShellCommandLinesStayShort),
    ("parses CLI diagnostics mode", () => Check(ParsesCli())),
    ("rejects fire with dry-run", () => Check(RejectsFireDryRun())),
    ("parses --check with one or more WAV paths", () => Check(ParsesCheckPaths())),
    ("check mode prints one verdict per utterance like Mac", () => Check(CheckModePrintsVerdictPerUtterance())),
    ("rejects conflicting synthetic WAV flags", () => Check(RejectsConflictingSyntheticWavFlags())),
    ("program rejects synthetic WAV without dictation config", () => Check(ProgramRejectsSyntheticWavWithoutDictationConfig())),
    ("synthetic WAV without output dir suppresses external dispatch", () => Check(SyntheticWavWithoutOutputDirSuppressesExternalDispatch())),
    ("validates config boundary", () => Check(ValidatesConfig())),
    ("warns when endSilenceMs or startTimeoutMs are unusually high", () => Check(WarnsOnHighDictationTiming())),
    ("rejects numeric noise reduction mode", () => Check(RejectsNumericNoiseReductionMode())),
    ("recognition key changes only for recognizer inputs", () => Check(ComparesRecognitionKey())),
    ("config wake words carry readings with the word as fallback", () => Check(ConfigWakeWordsCarryReadings())),
    ("MS-IME gives kana readings for kanji wake words", ImeGivesKanaReadings),
    ("reports unsupported Windows config options", () => Check(ReportsUnsupportedOptions())),
    ("dictation wake prefix trims exact body start", () => Check(DictationWakePrefixTrimsExactBodyStart())),
    ("dictation wake and stop boundaries are explicit", () => Check(DictationWakeAndStopBoundariesAreExplicit())),
    ("dictation stop grammar result needs the confidence floor", () => Check(DictationStopGrammarResultNeedsConfidenceFloor())),
    ("stop word judgement behaves the same for the default and another word", () => Check(StopWordJudgementIsWordIndependent())),
    ("a stop word ending an utterance finishes the open body like Mac stopWordStart", () => Check(TrailingStopWordFinishesOpenBody())),
    ("config fills locale default stop words only when absent", () => Check(ConfigFillsLocaleDefaultStopWords())),
    ("dictation lone wake waits for body", () => Check(DictationLoneWakeWaitsForBody())),
    ("dictation rejected wake hypothesis opens a wait but never a body", () => Check(DictationRejectedWakeOpensWaitOnly())),
    ("dictation lone wake body then stop submits body", () => Check(DictationLoneWakeBodyThenStopSubmitsBody())),
    ("dictation repeated wake prefix keeps body", () => Check(DictationRepeatedWakePrefixKeepsBody())),
    ("dictation wake reading recovers near-homophones but never cuts a body from a fuzzy match", () => Check(DictationWakeReadingRecoversNearHomophones())),
    ("dictation long wake reading recovers distance-2 closed 縫製入力 as wake-only", () => Check(DictationLongWakeReadingRecoversDistance2ClosedHosei())),
    ("dictation long wake reading keeps a one-kana particle tail as wake-only", () => Check(DictationLongWakeReadingKeepsParticleTail())),
    ("dictation short wake reading keeps an exact copula tail inside one lexeme", () => Check(DictationShortWakeReadingKeepsCopulaTail())),
    ("dictation leading wake accepts an exact alternate inside a near miss", () => Check(DictationLeadingWakeAcceptsExactAlternateInsideNearMiss())),
    ("dictation rejected wake hypothesis accepts a wake reading at distance zero", () => Check(DictationRejectedWakeAcceptsReadingAtDistanceZero())),
    ("dictation kana wake word matches SAPI's kanji through the reading", () => Check(DictationKanaWakeMatchesKanjiThroughReading())),
    ("dictation session opens a wait on a fuzzy wake and starts the body on the next utterance", () => Check(DictationSessionOpensWaitOnFuzzyWake())),
    ("dictation runtime logs a reading-matched wake-only with its distance", () => Check(DictationRuntimeLogsReadingWakeOnly())),
    ("dictation standalone stop trims at absolute stop start", () => Check(DictationStandaloneStopTrimsAtAbsoluteStart())),
    ("dedicated tail stop trims the garbled tail and honors the confidence floor", () => Check(DedicatedTailStopTrimsGarbledTailAndHonorsTheFloor())),
    ("dedicated tail stop finishes the body only when the flag is on", () => Check(DedicatedTailStopFinishesTheBodyOnlyWhenEnabled())),
    ("dedicated tail stop in a window needs the stop run through and quiet after", () => Check(DedicatedTailStopInWindowNeedsTheStopToRunThroughAndQuietAfter())),
    ("dictation runtime finishes on a dedicated tail stop and logs the range", () => Check(DictationRuntimeFinishesOnDedicatedTailStop())),
    ("dictation runtime one-breath tail stop keeps the foreground window", () => Check(DictationRuntimeOneBreathTailStopKeepsForegroundWindow())),
    ("dedicated stop script stays on its own engine", () => Check(DedicatedStopScriptStaysOnItsOwnEngine())),
    ("dictation prefix head stop is retained", () => Check(DictationPrefixHeadStopIsRetained())),
    ("window stop ends the body while steady noise keeps the utterance open", () => Check(WindowStopEndsBodyUnderSteadyNoise())),
    ("window stop at the window head keeps the end of the sentence before it", () => Check(WindowStopAtHeadKeepsPreviousSentence())),
    ("window stop never fires on the stop negatives", () => Check(WindowStopIgnoresNegatives())),
    ("dictation embedded stop is retained", () => Check(DictationEmbeddedStopIsRetained())),
    ("dictation rejected stop is retained", () => Check(DictationRejectedStopIsRetained())),
    ("dictation finish and cancel semantics", () => Check(DictationFinishAndCancelSemantics())),
    ("dictation terminal reasons are observable", () => Check(DictationTerminalReasonsAreObservable())),
    ("dictation runtime keeps body while recognition is delayed", () => Check(DictationRuntimeKeepsBodyWhileRecognitionIsDelayed())),
    ("dictation runtime keeps second body before delayed stop", () => Check(DictationRuntimeKeepsSecondBodyBeforeDelayedStop())),
    ("dictation runtime start timeout resets for next session", () => Check(DictationRuntimeStartTimeoutResetsForNextSession())),
    ("dictation runtime max uses live speech while recognition is delayed", () => Check(DictationRuntimeMaxUsesLiveSpeechWhileRecognitionIsDelayed())),
    ("dictation runtime stop after lone wake cancels empty session", () => Check(DictationRuntimeStopAfterLoneWakeCancelsEmptySession())),
    ("config loads earlyWakeMs and leaves it null when absent", () => Check(ConfigLoadsEarlyWakeMs())),
    ("segmenter probe fires at the 60 and 150 ms gaps and after earlyWakeMs of audio, and only at the gaps for an action without earlyWakeMs", () => Check(SegmenterProbeFiresAtGapsAndGrowth())),
    ("early wake fires a prefix wake only after the prefix gap and never from a fuzzy reading", () => Check(EarlyWakeFiresOnlySafeProbes())),
    ("leading wake needs a pause after a wake that starts a longer wake", () => Check(LeadingWakeNeedsPauseAfterShortWake())),
    ("dictation session keeps probe wake audio out of the body", () => Check(DictationSessionKeepsProbeWakeOutOfBody())),
    ("dictation runtime opens the wait from a probe before the closed utterance", () => Check(DictationRuntimeOpensWaitFromProbe())),
    ("dictation runtime queues the 150 ms probe while the 60 ms probe still decodes", () => Check(DictationRuntimeQueuesPauseProbeWhileGapProbeDecodes())),
    ("check mode prints one early verdict per utterance when earlyWakeMs is set", () => Check(CheckModePrintsEarlyVerdict())),
    ("dictation runtime body before timeout waits for delayed recognition", () => Check(DictationRuntimeBodyBeforeTimeoutWaitsForDelayedRecognition())),
    ("dictation runtime recovers after long nonwake audio", () => Check(DictationRuntimeRecoversAfterLongNonwakeAudio())),
    ("dictation runtime waits for open stop utterance before silence", () => Check(DictationRuntimeWaitsForOpenStopUtteranceBeforeSilence())),
    ("dictation runtime short silence waits for open utterance", () => Check(DictationRuntimeShortSilenceWaitsForOpenUtterance())),
    ("dictation runtime ignores late stop after silence finish", () => Check(DictationRuntimeIgnoresLateStopAfterSilenceFinish())),
    ("dictation runtime keeps the body when a recognition fails inside it", () => Check(DictationRuntimeKeepsBodyWhenRecognitionFailsInsideIt())),
    ("dictation runtime keeps embedded stop in silence body", () => Check(DictationRuntimeKeepsEmbeddedStopInSilenceBody())),
    ("dictation runtime keeps active body embedded stop in separate utterance", () => Check(DictationRuntimeKeepsActiveBodyEmbeddedStopInSeparateUtterance())),
    ("dictation runtime capture fault disposes capture", () => Check(DictationRuntimeCaptureFaultDisposesCapture())),
    ("dictation runtime ignores stale queued recognition after reset", () => Check(DictationRuntimeIgnoresStaleQueuedRecognitionAfterReset())),
    ("dictation runtime preserves queued session after delayed stop", () => Check(DictationRuntimePreservesQueuedSessionAfterDelayedStop())),
    ("dictation phases follow lone wake, body and stop word", () => Check(DictationPhasesFollowLoneWakeBodyAndStop())),
    ("dictation phases follow one-breath dictation ended by silence", () => Check(DictationPhasesFollowOneBreathDictationEndedBySilence())),
    ("dictation action icon follows Waiting and Recording and clears on other phases", () => Check(DictationActionIconFollowsWaitingAndRecording())),
    ("dictation phases follow lone wake ended by stop word", () => Check(DictationPhasesFollowLoneWakeEndedByStop())),
    ("dictation phase stays recording when the wake word is repeated while waiting", () => Check(DictationPhaseStaysRecordingOnRepeatedWake())),
    ("dictation phase ends on confirmed stop before the handoff runs", () => Check(DictationPhaseEndsOnConfirmedStop())),
    ("dictation phase stays recording when a probe's stop is not confirmed", () => Check(DictationPhaseStaysRecordingOnUnconfirmedStop())),
    ("dictation phase clears a pending stop after a recognition error", () => Check(DictationPhaseClearsFailedStop())),
    ("dictation phase drops a pending or late stop on the first resumed frame", () => Check(DictationPhaseResumesAfterStopProbe())),
    ("dictation phase keeps Escape during a pending stop and clears it before the next session", () => Check(DictationPhaseCancelsPendingStop())),
    ("dictation phases follow lone wake ended by start timeout", () => Check(DictationPhasesFollowLoneWakeStartTimeout())),
    ("dictation runtime end silence counts from when the body is applied", () => Check(DictationRuntimeEndSilenceCountsFromBodyApplied())),
    ("dictation runtime start timeout counts from when the wake is applied", () => Check(DictationRuntimeStartTimeoutCountsFromWakeApplied())),
    ("dictation runtime logs idle and short utterance text but keeps a long body private", () => Check(DictationRuntimeLogsShortUtterancesButKeepsLongBodyPrivate())),
    ("dictation runtime applies a reloaded config at the next idle utterance", () => Check(DictationRuntimeAppliesReloadedConfigWhenIdle())),
    ("dictation runtime logs wake readings in the timing line", () => Check(DictationRuntimeLogsWakeReadings())),
    ("dictation runtime skips a wake while Superwhisper uses the microphone", () => Check(DictationRuntimeSkipsWakeWhileMicInUse())),
    ("dictation runtime skips a wake while an excluded app is in front", () => Check(DictationRuntimeSkipsWakeForExcludedApp())),
    ("dictation runtime does not open an automatic session from a phrase begun while Superwhisper held the microphone", () => Check(DictationRuntimeSkipsAutomaticPhraseBegunWhileMicInUse())),
    ("resident skips the wake command while Superwhisper uses the microphone", () => Check(ResidentSkipsWakeWhileMicInUse())),
    ("mic-in-use sees this process's open capture on Windows", MicInUseSeesOwnCaptureOnWindows),
    ("dictation runtime does not reload while a dictation is open", () => Check(DictationRuntimeDoesNotReloadWhileDictating())),
    ("config file reload keeps the previous config when the new one is invalid", () => Check(ConfigFileReloadKeepsPreviousOnError())),
    ("dictation phases and foreground target across two stop-ended dictations", () => Check(DictationPhasesAndTargetAcrossTwoDictations())),
    ("dictation hotkeys parse Superwhisper shortcut names", () => Check(DictationHotkeysParseShortcutNames())),
    ("dictation hotkeys load preferences with per-key fallback", () => Check(DictationHotkeysLoadPreferencesWithFallback())),
    ("config pauseShortcut loads and parses as a key chord", () => Check(ConfigPauseShortcutParses())),
    ("dictation hotkeys swallow armed presses and their key ups", () => Check(DictationHotkeysSwallowArmedPressesAndKeyUps())),
    ("dictation hotkeys preserve a cancel between polling and submission", () => Check(VoiceControlTests.LateCancel())),
    ("dictation hotkeys armed finish-only take the toggle key and pass Escape", () => Check(DictationHotkeysFinishOnlyPassesEscape())),
    ("the toggle key ends a shown automatic dictation and pastes it", () => Check(NoWakeTests.AutomaticFinishKeyPastesOnceShown())),
    ("the toggle key passes through to Superwhisper while an automatic session is unconfirmed", () => Check(NoWakeTests.AutomaticFinishKeyPassesThroughUntilConfirmed())),
    ("Escape reaches the app during an automatic dictation", () => Check(NoWakeTests.AutomaticEscapeReachesTheApp())),
    ("dictation hotkey finish while recording submits FinishCommand", () => Check(DictationHotkeyFinishWhileRecordingSubmitsFinishCommand())),
    ("dictation hotkey cancel while recording submits nothing", () => Check(DictationHotkeyCancelWhileRecordingSubmitsNothing())),
    ("dictation hotkey finish leaves an empty wait without a timeout or submission", () => Check(DictationHotkeyFinishWhileWaiting())),
    ("dictation hotkey replaces automatic audio with a new addressed recording", () => Check(VoiceControlTests.ActionDuringAutomatic())),
    ("dictation hotkey finish after speech hands off before the body is recognized", () => Check(DictationHotkeyFinishAfterSpeechHandsOffBeforeBody())),
    ("dictation hotkeys disarm when the runtime stops mid-dictation", () => Check(DictationHotkeysDisarmWhenRuntimeStopsMidDictation())),
    ("dictation stop sound rings once on stop and not on a lone wake", () => Check(DictationStopSoundRingsOnStopOnly())),
    ("dictation WinMM native layout and callback message", () => Check(DictationWinMmNativeLayoutAndInputDataMessage())),
    ("dictation capture follows a pinned microphone only while it is connected", () => Check(DictationCaptureFollowsPinnedMicrophoneWhileConnected())),
    ("dictation capture lists input devices and the default on Windows", DictationCaptureListsInputDevicesOnWindows),
    ("dictation WinMM dispose waits for worker before freeing buffers", () => Check(DictationWinMmDisposeWaitsForWorkerBeforeFreeingBuffers())),
    ("dictation sample store rejects discontinuity", () => Check(DictationSampleStoreRejectsDiscontinuity())),
    ("dictation stale recognition is safe error", () => Check(DictationStaleRecognitionIsSafeError())),
    ("dictation WAV bytes are PCM16 mono 16k", () => Check(DictationWavBytesAreExact())),
    ("dictation strict WAV parsing and source continuity", () => Check(DictationStrictWavParsingAndSourceContinuity())),
    ("dictation segmenter uses partial EOF sample duration", () => Check(DictationSegmenterUsesPartialEofSampleDuration())),
    ("dictation segmenter rebases the floor after steady noise from the first frame", () => Check(DictationSegmenterRebasesFloorAfterSteadyNoiseFromFirstFrame())),
    ("dictation runtime hears the wake word after long steady noise above the threshold", () => Check(DictationRuntimeHearsWakeAfterLongSteadyNoise())),
    ("automatic session that reaches maxSeconds on room noise without agreed words rebases the floor and does not reopen", () => Check(AutomaticNoiseAtMaxSecondsRebasesFloor())),
    ("automatic session still opens on speech after room noise rebased the floor", () => Check(AutomaticSpeechOpensAfterNoiseRebase())),
    ("dictation runtime stops on a stop word at the end of an utterance longer than the segmenter cap", () => Check(DictationRuntimeStopsOnStopWordAfterCap())),
    ("over-cap tail stops the body even when the wake is still decoding", () => Check(DelayedHeadBeforeTail(wakes: true))),
    ("over-cap tail alone cannot wake or log the body", () => Check(DelayedHeadBeforeTail(wakes: false))),
    ("dictation runtime finalizes body at synthetic EOF", () => Check(DictationRuntimeFinalizesBodyAtSyntheticEof())),
    ("dictation runtime keeps partial EOF PCM range exact", () => Check(DictationRuntimeKeepsPartialEofPcmRangeExact())),
    ("dictation local recording handoff writes byte-exact bodies", () => Check(DictationLocalRecordingHandoffWritesByteExactBodies())),
    ("dictation local recording handoff allows consecutive bodies", () => Check(DictationLocalRecordingHandoffAllowsConsecutiveBodies())),
    ("dictation synthetic capture cancellation disposes source", () => Check(DictationSyntheticCaptureCancellationDisposesSource())),
    ("noise processor off is bit exact", () => Check(NoiseProcessorOffIsBitExact())),
    ("noise processor conservative WOLA preserves unity boundaries", () => Check(NoiseProcessorConservativeWolaPreservesUnityBoundaries())),
    ("noise processor calibrated gain preserves conjugates", () => Check(NoiseProcessorCalibratedGainPreservesConjugates())),
    ("noise processor calibrated output remains real waveform", () => Check(NoiseProcessorCalibratedOutputRemainsRealWaveform())),
    ("noise processor partitions are stable", () => Check(NoiseProcessorPartitionsAreStable())),
    ("noise processor impulse index is stable", () => Check(NoiseProcessorImpulseIndexIsStable())),
    ("noise processor bounds retained state on long streams", () => Check(NoiseProcessorBoundsRetainedStateOnLongStreams())),
    ("noise processor handles high absolute indexes", () => Check(NoiseProcessorHandlesHighAbsoluteIndexes())),
    ("noise processor FFT matches naive DFT oracle", () => Check(NoiseProcessorFftMatchesNaiveDftOracle())),
    ("noise processor conservative gain is bounded", () => Check(NoiseProcessorConservativeGainIsBounded())),
    ("dictation noise analysis never replaces handoff source", () => Check(DictationNoiseAnalysisNeverReplacesHandoffSource())),
    ("dictation noise-on local recording is byte exact", () => Check(DictationNoiseOnLocalRecordingIsByteExact())),
    ("dictation handoff launches Superwhisper and deletes WAV after its result", () => Check(DictationHandoffTranscribesAndDeletesWav())),
    ("dictation handoff routes the result text and survives a failing route", () => Check(DictationHandoffRoutesResultText())),
    ("superwhisper mode resolve prefers key over display name", () => Check(SuperwhisperModeResolvePrefersKeyOverName())),
    ("superwhisper mode decide pastes only when requested and not routed", () => Check(SuperwhisperModeDecidePastesOnlyWhenNotRouted())),
    ("superwhisper mode decide does not paste after no-body skip", () => Check(SuperwhisperModeDecideDoesNotPasteAfterNoBodySkip())),
    ("config loads optional dictation.superwhisperMode", () => Check(ConfigLoadsOptionalSuperwhisperMode())),
    ("config loads dictation.dedicatedStopRecognizer and defaults it off", () => Check(ConfigLoadsDedicatedStopRecognizer())),
    ("config loads dictation.echoCancellation and defaults it on", () => Check(ConfigLoadsEchoCancellation())),
    ("echo-cancelled capture downsamples 48 kHz stereo and 44.1 kHz mono to 16 kHz mono at the same level", () => Check(EchoCancelledDownsamplerKeepsRateAndLevel())),
    ("config loads windows.actions and rejects invalid ones", () => Check(ConfigLoadsWindowsActions())),
    ("voice target config accepts one exact destination and rejects ambiguous actions", () => Check(VoiceTargetTests.Config())),
    ("voice target wake requires the spoken phrase and keeps the whole command", () => Check(VoiceTargetTests.StrictWake())),
    ("voice target only sends explicit commands and preserves quoted text", () => Check(VoiceTargetTests.Intent())),
    ("voice target delivery bypasses auto-paste and performs a single directed send", () => Check(VoiceTargetTests.Delivery())),
    ("voice target keeps history without sending through changed or ambiguous controls", () => Check(VoiceTargetTests.StopsSafely())),
    ("voice target runs from synthetic capture without Superwhisper dispatch", () => Check(VoiceTargetTests.Runtime(DictationRuntimeTestConfig(), TwoUtteranceFrames()))),
    ("wake action URL carries the text as one input item", () => Check(WakeActionUrlCarriesInput())),
    ("wake action URL with default inputParam stays byte-identical to input=", () => Check(WakeActionUrlDefaultInputParamStaysByteIdentical())),
    ("wake action inputParam=text puts the dictation in text=", () => Check(WakeActionInputParamTextPutsDictationInText())),
    ("grokbot prompt keeps line breaks as LF, folds tabs, and trims", () => Check(GrokbotPromptKeepsLineBreaks())),
    ("grokbot prompt caps percent-encoded text at 1000 without splitting %XX or UTF-8", () => Check(GrokbotPromptCapsEncodedText())),
    ("config rejects invalid inputParam at load", () => Check(ConfigRejectsInvalidInputParam())),
    ("automatic session never opens an action URL", () => Check(AutomaticSessionNeverOpensActionUrl())),
    ("dictation action wake selects its action after the default wakes", () => Check(DictationActionWakeSelectsAction())),
    ("probe action wake opens the action wait", () => Check(ProbeActionWakeOpensActionWait())),
    ("probe action wake keeps the prefix gap across every wake word", () => Check(ProbeActionWakeKeepsPrefixGap())),
    ("probe action wake ignores a fuzzy reading", () => Check(ProbeActionWakeIgnoresFuzzyReading())),
    ("probe action wake with a body opens the action recording", () => Check(ProbeActionWakeWithBodyOpensRecording())),
    ("probe prefers the default wake over an action word only after a pause", () => Check(ProbePrefersDefaultWakeOverAction())),
    ("probe of a non-wake opens no session", () => Check(ProbeNonWakeOpensNoSession())),
    ("probe action wake logs the action and shows waiting", () => Check(ProbeActionWakeLogsActionAndShowsWaiting())),
    ("probe action wake is skipped while the microphone is in use", () => Check(ProbeActionWakeSkippedWhileMicInUse())),
    ("check mode names an early action wake", () => Check(CheckModeNamesEarlyActionWake())),
    ("dictation handoff with an action opens its URL instead of routing or pasting", () => Check(DictationHandoffActionOpensUrl())),
    ("config loads a post action and rejects tokenEnv without an https url or a name", () => Check(ConfigLoadsPostAction())),
    ("post action renders the default Pebble fields or the configured templates", () => Check(PostActionRendersFields())),
    ("dictation handoff with a tokenEnv action posts the text and opens no URL", () => Check(DictationHandoffPostActionPostsText())),
    ("dictation handoff switches mode only for automatic audio", () => Check(DictationHandoffSwitchesModeOnlyForAutomaticAudio())),
    ("automatic audio stays out of Superwhisper when the mode switch fails", () => Check(DictationHandoffKeepsAutomaticAudioOutOfSuperwhisperWhenModeSwitchFails())),
    ("dictation handoff keeps WAV when Superwhisper writes no result", () => Check(DictationHandoffKeepsWavWithoutResult())),
    ("dictation handoff WAV keeps at most 120 ms of quiet before the first speech", () => Check(DictationHandoffWavTrimsQuietHead())),
    ("whisper handoff WAV keeps soft edges but no wake, stop or excess room noise", () => Check(WhisperHandoffKeepsSoftEdges())),
    ("whisper handoff skips silence, room noise and a click", () => Check(WhisperHandoffSkipsNoise())),
    ("dictation handoff restores focus through 20 polls for a slow result", () => Check(DictationHandoffRestoresFocusWhilePolling(20))),
    ("dictation handoff accepts a result at the first focus check", () => Check(DictationHandoffRestoresFocusWhilePolling(1))),
    ("superwhisper result preserves dictation only for the selected modes", SuperwhisperResultFixture),
    ("superwhisper result waits for the final pair from the new recording", () => Check(SuperwhisperResultHandoff())),
    ("superwhisper result keeps the second cleanup mode in automatic history only", () => Check(SuperwhisperResultHandoff(automatic: true))),
    ("superwhisper result marks the selected original without a pane or after a send failure", () => Check(
        SuperwhisperResultHandoff(route: RouteResult.NotRouted) && SuperwhisperResultHandoff(route: RouteResult.SendFailed)
        && SuperwhisperResultHandoff(route: RouteResult.SkippedNoBody))),
    ("superwhisper result does not restore a cleared original", () => Check(SuperwhisperResultHandoff(clear: true))),
    ("superwhisper result rejects a new recording after a pending recording disappears", () => Check(SuperwhisperResultHandoff(replace: true))),
    ("superwhisper result keeps pending raw text out of history and actions after a mode switch", () => Check(SuperwhisperSwitchedAction())),
    ("superwhisper result lookup picks newest non-empty run", () => Check(SuperwhisperFindResultPicksNewestNonEmpty())),
            ("superwhisper result lookup waits for the language model when asked", () => Check(SuperwhisperFindResultWaitsForLanguageModel())),
    ("dictation handoff sweeps WAVs older than 10 minutes", () => Check(DictationHandoffSweepsOldFiles())),
    ("dictation handoff sweep keeps mode-restore.json older than 10 minutes", () => Check(DictationHandoffSweepKeepsModeRestore())),
    ("dictation journal write after a failure stays in the configured folder", () => Check(DictationJournalWriteAfterFailureStaysConfigured())),
    ("runtime launches Superwhisper for consecutive dictations", () => Check(RuntimeLaunchesSuperwhisperForConsecutiveDictations())),
    ("dictation handoff rejects unsupported intake path without writing", () => Check(DictationHandoffRejectsUnsupportedIntakePath())),
    ("dictation handoff root falls back to an intake-safe path", () => Check(DictationHandoffRootFallsBackToIntakeSafePath())),
    ("dictation handoff root resolves a spaced non-ASCII profile on Windows", DictationHandoffRootResolvesOnWindows),
    ("dictation handoff launch failure deletes WAV", () => Check(DictationHandoffLaunchFailureDeletesWav())),
    ("dictation handoff accepts trusted ancestor junction only", DictationHandoffAcceptsTrustedAncestorJunctionOnly),
    ("handoff owned links never touch outside sentinel", HandoffOwnedLinksRejectSafely),
    ("the start sweep skips a shared root behind a linked ancestor and logs one line", StartSweepSkipsSharedRootBehindLinkedAncestor),
    ("runtime keeps listening after every handoff status", () => Check(RuntimeKeepsListeningAfterEveryHandoffStatus())),
    ("runtime drops dictation while handoff in flight and awaits it at EOF", () => Check(RuntimeDropsOverlappingDictationAndAwaitsInflightAtEof())),
    ("runtime reports a dropped dictation separately from an earlier success", () => Check(
        RuntimeDropsOverlappingDictationAndAwaitsInflightAtEof(HandoffStatus.Transcribed))),
    ("dictation dry-run keeps audio in memory", () => Check(DictationDryRunKeepsAudioInMemory())),
    ("production script parses configured words distinctly on Windows PowerShell", ProductionScriptParsesWordsOnWindowsPowerShell),
    ("resident fails on clean child exit before ready", () => Check(ResidentFailsOnCleanEarlyExit())),
    ("resident propagates child stderr as error", () => Check(ResidentPropagatesChildStderr())),
    ("speech diagnostic reads the last line printed right before child exit", () => Check(SpeechDiagnosticReadsLastLineBeforeExit())),
    ("resident bounded stop disposes child", () => Check(ResidentBoundedStopDisposesChild())),
    ("resident repeated start stop", () => Check(ResidentRepeatedStartStop())),
    ("resident reload restarts only valid recognition changes", ResidentReloadRestartRules),
    ("resident normal mode dispatches wake and stop commands", () => Check(ResidentNormalDispatchesCommands())),
    ("resident command mode suppresses idle stop but dispatches wake", ResidentCommandModeSuppressesIdleStopButDispatchesWake),
    ("resident dry-run observes wake and stop without commands", () => Check(ResidentDryRunSuppressesCommands())),
    ("resident cancellation stops child", () => Check(ResidentCancellationStopsChild())),
    ("dictation recognizer retains ownership until confirmed exit", () => Check(DictationRecognizerRetainsOwnershipUntilConfirmedExit())),
    ("PowerShell children die with voice-switch", PowerShellChildrenDieWithParent),
    ("tray options reject synthetic input without record-only", () => Check(TrayOptionsRejectSyntheticWithoutRecordOnly())),
    ("tray options reject numeric command", () => Check(TrayOptionsRejectNumericCommand())),
    ("single exe routes bare and tray-only launches to the tray", () => Check(SingleExeRoutesTrayLaunches())),
    ("production tray factory rejects unsafe synthetic source", () => Check(ProductionTrayFactoryRejectsUnsafeSyntheticSource())),
    ("tray supervisor starts paused and start is idempotent", () => Check(TraySupervisorStartsPausedAndStartIsIdempotent())),
    ("tray supervisor invalid reload keeps running generation", () => Check(TraySupervisorInvalidReloadKeepsRunningGeneration())),
    ("tray supervisor reload switches dictation to command mode", () => Check(TraySupervisorReloadSwitchesToCommandMode())),
    ("tray supervisor reload from Error keeps the device retry", () => Check(TraySupervisorReloadFromErrorKeepsRetry())),
    ("tray supervisor valid reload stops old before new", () => Check(TraySupervisorValidReloadStopsOldBeforeNew())),
    ("tray supervisor retains run after stop failure", () => Check(TraySupervisorRetainsRunAfterStopFailure())),
    ("tray retries start while in error with a microphone present", () => Check(TrayRetriesStartWhileErrorWithMic())),
    ("tray supervisor retries quit after stop failure", () => Check(TraySupervisorRetriesQuitAfterStopFailure())),
    ("tray supervisor disposes faulted completion and restarts", () => Check(TraySupervisorDisposesFaultedCompletionAndRestarts())),
    ("tray supervisor refreshes child identity without state change", () => Check(TraySupervisorRefreshesChildIdentityWithoutStateChange())),
    ("tray supervisor rejects stale run during snapshot race", () => Check(TraySupervisorRejectsStaleRunDuringSnapshotRace())),
    ("tray meet W1-1 hold from Error blocks a later device retry", () => Check(TrayMeetTests.HoldFromErrorBlocksRetry())),
    ("tray meet W1-2 user pause drops the hold and the call end does not reopen", () => Check(TrayMeetTests.UserPauseSurvivesCallEnd())),
    ("tray meet W1-3 a resume from call A that runs during call B does not open", () => Check(TrayMeetTests.StaleResumeInNextCallStaysHeld())),
    ("tray meet W1-4 pauseDuringMeet absent behaves as today", () => Check(TrayMeetTests.OffBehavesAsToday())),
    ("tray meet user pause after Error survives the device retry", () => Check(TrayMeetTests.UserPauseAfterErrorSurvivesRetry())),
    ("tray meet a launch or device retry start during a call holds without opening the mic", () => Check(TrayMeetTests.NonUserStartInCallHolds())),
    ("tray meet a Hold queued during a call that runs after it ended leaves the run alone", () => Check(TrayMeetTests.StaleHoldAfterCallKeepsRun())),
    ("tray meet a user start while already listening in a call keeps the hold on", () => Check(TrayMeetTests.UserStartWhileListeningKeepsHold())),
    ("tray meet reload stop timeout then stale exit zero keeps Error and retry", () => Check(TrayMeetTests.ReloadStopTimeoutStaleExitZeroKeepsRetry())),
    ("tray run end over every shown state, current or stale run, and exit kind", () => Check(TrayRunEndTests.EveryStateRunAndExit())),
    ("tray run end late exit zero after Error keeps the device retry, Finished does not", () => Check(TrayRunEndTests.StaleExitZeroAfterErrorKeepsRetry())),
    ("tray command identity does not acquire lease", () => Check(TrayCommandIdentityDoesNotAcquireLease())),
    ("tray login item round-trips the per-user Run entry", TrayLoginItemRoundTripsRunEntry),
    ("tray IPC no-server error is actionable", TrayIpcNoServerErrorIsActionable),
    ("tray IPC rejects bad client then serves status", TrayIpcRejectsBadClientThenServesStatus),
    ("tray IPC times out unread response then serves status", TrayIpcTimesOutUnreadResponseThenServesStatus),
    ("pane route parses the four-field catalog", () => Check(PaneRouteParsesCatalog())),
    ("pane route accepts only percent-digit pane ids", () => Check(PaneRouteAcceptsOnlyPaneIds())),
    ("wake verdict routes utterances like the shared fixture", WakeVerdictMatchesFixture),
    ("pane route matches labels like the shared fixture", PaneRouteMatchesFixtureLabels),
    ("pane route policy table matches the shared fixture", PaneRoutePolicyMatchesFixture),
    ("pane route parses jev answers like the shared fixture", PaneRouteParsesJevAnswersLikeFixture),
    ("pane route request body carries the catalog and none", () => Check(PaneRouteRequestBodyCarriesCatalog())),
    ("jev contract: requests and choice answers match the shared fixture", JevContractMatchesSharedFixture),
    ("a jev body with a raw lone surrogate reads as no pane and no body answer", () => Check(JevReadTests.RawLoneSurrogateIsNoAnswer())),
    ("a jev response with an unknown charset reads as no answer", () => Check(JevReadTests.UnknownCharsetIsNoAnswer())),
    ("each jev outcome logs the same jev and decision lines", JevRouteLogTests.JevOutcomesLogTheSameLines),
    ("a jev body with a UTF-8 byte order mark still reads", () => Check(JevReadTests.Utf8BomStillReads())),
    ("a raw invalid UTF-8 byte in a jev body reads where Swift reads it", () => Check(JevReadTests.RawInvalidUtf8ReadsWhereSwiftDoes())),
    ("pane route log line names hits, pick, and reason", () => Check(PaneRouteLogLineNamesHitsPickAndReason())),
    ("pane route scan log caps cand and truncates key", () => Check(PaneRouteScanLogCapsCandAndTruncatesKey())),
    ("pane route extracts the quoted send body like the shared fixture", PaneRouteExtractsSendBodyLikeFixture),
    ("pane route builds send-body candidates like the shared fixture", PaneRouteBuildsSendBodyCandidatesLikeFixture),
    ("pane route parses body jev answers like the shared fixture", PaneRouteParsesBodyJevAnswersLikeFixture),
    ("pane route resolves send body like the shared fixture", PaneRouteResolvesSendBodyLikeFixture),
    ("pane route body request carries candidates and none", () => Check(PaneRouteBodyRequestCarriesCandidates())),
    ("pane route body resolve short-circuits quotes without jev", () => Check(PaneRouteBodyResolveShortCircuitsQuotes())),
    ("pane route body resolve accepts injected jev body", () => Check(PaneRouteBodyResolveAcceptsInjectedJevBody())),
    ("pane route body resolve skips when body jev is off", () => Check(PaneRouteBodyResolveSkipsWhenBodyJevOff())),
    ("pane route skips send when the body is missing", () => Check(PaneRouteSkipsWhenSendBodyMissing())),
    ("transcribe deadline is max(10, audioSeconds + 20)", () => Check(TranscribeDeadlineMatchesFormula())),
    ("process deadline: a hung tmux call gives up after 5 s and nothing is sent", ProcessDeadlineTests.HungTmuxCallSendsNothing),
    ("process deadline: a healthy tmux send-keys counts as sent", ProcessDeadlineTests.HealthyTmuxCallDelivers),
    ("process deadline: a send-keys that exited 0 at the deadline counts as sent", ProcessDeadlineTests.ExitedAtDeadlineCountsAsSent),
    ("process deadline: send-keys stderr reaches its exit log line", ProcessDeadlineTests.SendKeysStderrIsLogged),
    ("process deadline: ready and malformed lines do not extend the recognizer deadline", ProcessDeadlineTests.ChattyRecognizerStillTimesOut),
    ("process deadline: a recognizer answer after a ready line comes back", ProcessDeadlineTests.RecognizerAnswerAfterReadyComesBack)
};

var failed = 0;
var skipped = 0;
foreach (var (name, test) in tests)
{
    if (args is ["--only", var only] && !name.Contains(only, StringComparison.Ordinal))
    {
        continue;
    }

    TestOutcome outcome;
    // An exception fails its test, not the run: the remaining tests still report and the exit stays 1.
    try { outcome = test(); }
    catch (Exception ex) { outcome = TestOutcome.Fail(ex.ToString()); }
    if (outcome.Status == TestStatus.Pass)
    {
        Console.WriteLine($"PASS {name}");
        continue;
    }

    if (outcome.Status == TestStatus.Skip)
    {
        Console.WriteLine($"SKIP {name}: {outcome.Message}");
        skipped++;
        continue;
    }

    Console.Error.WriteLine($"FAIL {name}");
    if (!string.IsNullOrWhiteSpace(outcome.Message))
    {
        Console.Error.WriteLine(outcome.Message);
    }
    failed++;
}

return failed == 0 ? 0 : 1;

static TestOutcome Check(bool ok) => ok ? TestOutcome.Pass() : TestOutcome.Fail();

static bool HistoryHotkeyCopiesNewest()
{
    var time = DateTimeOffset.Parse("2026-10-11T00:00:00Z");
    var history = new DictationHistory(() => time, capacity: 5, retention: TimeSpan.FromMinutes(30));
    var origin = new WakeOrigin(WakeRule.AutoB, 4);
    if (HistoryHotkey.NewestText(history) is not null) return false;
    history.Add(Guid.NewGuid(), "older", origin);
    time = time.AddMinutes(1);
    history.Add(Guid.NewGuid(), "newer", origin);
    if (HistoryHotkey.NewestText(history) != "newer") return false;
    time = time.AddMinutes(30);
    return HistoryHotkey.NewestText(history) is null;
}

static bool PaneRouteParsesCatalog()
{
    var panes = PaneRoute.ParsePanes("%0\tdev\tnvim\tbash\r\n%3\tagent\t\tnode\n");
    return panes is [{ Id: "%0", Window: "dev", Title: "nvim", Command: "bash" }, { Id: "%3", Window: "agent", Title: "", Command: "node" }]
        && PaneRoute.ParsePanes("%0\tdev\tnvim") is null;
}

static bool PaneRouteAcceptsOnlyPaneIds() =>
    PaneRoute.IsPaneId("%0") && PaneRoute.IsPaneId("%12")
    && !PaneRoute.IsPaneId("0") && !PaneRoute.IsPaneId("%") && !PaneRoute.IsPaneId("%1a")
    && !PaneRoute.IsPaneId("dev:0.1") && !PaneRoute.IsPaneId("%１");

// The same file drives the Swift parity harness, so both platforms route the same utterances to the same wake set.
static TestOutcome WakeVerdictMatchesFixture()
{
    foreach (var item in ParityFixture("wake_verdict.json").GetProperty("cases").EnumerateArray())
    {
        var actions = item.GetProperty("actions").EnumerateArray()
            .Select(a => new WakeAction(a.GetProperty("name").GetString()!, a.GetProperty("wakeWords").EnumerateArray().Select(w => w.GetString()!).ToArray(), "alter://fixture"))
            .ToArray();
        var config = new VoiceSwitchConfig(item.GetProperty("wakeWords").EnumerateArray().Select(w => w.GetString()!).ToArray(), "ja_JP", "wake",
            Dictation: DictationConfig().Dictation, Windows: new WindowsActions(actions));
        var runs = new List<LexicalRun>();
        foreach (var segment in item.GetProperty("segments").EnumerateArray())
        {
            var text = segment.GetProperty("text").GetString()!;
            var start = segment.GetProperty("startMs").GetInt64() * 16;
            if (segment.TryGetProperty("reading", out var reading))
            {
                runs.Add(Run(text, start, start + 1600L * text.Length, reading.GetString()));
                continue;
            }

            runs.AddRange(text.Select((c, i) => Run(c.ToString(), start + 1600L * i, start + 1600L * (i + 1))));
        }

        foreach (var check in item.GetProperty("checks").EnumerateArray())
        {
            var probe = check.GetProperty("extent").GetString() == "probe";
            var tail = probe ? check.GetProperty("tailMs").GetInt64() * 16 : 0;
            var recognition = new RecognizedUtterance(1, probe ? RecognitionExtent.Probe : RecognitionExtent.ClosedUtterance,
                new SampleRange(0, runs[^1].Range.End + tail), string.Concat(runs.Select(run => run.Text)), runs.ToImmutableArray(), TailSilenceSamples: tail);
            var session = new DictationSession(config);
            session.Apply(recognition, StoreWithRamp(0, 40000).Copy);
            var actual = !session.IsActive && !session.IsAwaitingBody ? "nil"
                : $"{session.Action?.Name ?? "default"} body={(session.IsActive ? (session.PendingBody!.Value.Start / 16).ToString() : "nil")}";
            var expect = check.GetProperty("expect");
            var expected = expect.ValueKind == JsonValueKind.Null ? "nil"
                : $"{expect.GetProperty("set").GetString()} body={(expect.GetProperty("bodyMs").ValueKind == JsonValueKind.Null ? "nil" : expect.GetProperty("bodyMs").GetInt64().ToString())}";
            if (actual != expected)
            {
                return TestOutcome.Fail($"{item.GetProperty("name").GetString()} {(probe ? $"probe tail={tail / 16}" : "closed")}: expected {expected}, got {actual}");
            }
        }
    }

    return TestOutcome.Pass();
}

static JsonElement PaneRouteFixture() => ParityFixture("pane_route.json");

// The same file drives the Swift parity harness, so both platforms assert the same literal rows.
static JsonElement ParityFixture(string name)
{
    var relative = Path.Combine("tests", "parity", "fixtures", name);
    var dir = new DirectoryInfo(AppContext.BaseDirectory);
    while (dir is not null && !File.Exists(Path.Combine(dir.FullName, relative)))
    {
        dir = dir.Parent;
    }

    if (dir is null)
    {
        throw new FileNotFoundException($"{relative} above {AppContext.BaseDirectory}");
    }

    return JsonDocument.Parse(File.ReadAllBytes(Path.Combine(dir.FullName, relative))).RootElement;
}

static string? NullableString(JsonElement item, string name)
{
    var value = item.GetProperty(name);
    return value.ValueKind == JsonValueKind.Null ? null : value.GetString();
}

static JevPick? FixturePick(JsonElement row)
{
    var pick = row.GetProperty("pick");
    return pick.ValueKind == JsonValueKind.Null ? null : new JevPick(NullableString(pick, "pane"), pick.GetProperty("confidence").GetDouble());
}

static TestOutcome PaneRouteMatchesFixtureLabels()
{
    var fixture = PaneRouteFixture();
    var catalog = fixture.GetProperty("catalog").EnumerateArray()
        .Select(p => new PaneLabel(p.GetProperty("id").GetString()!, p.GetProperty("window").GetString()!, p.GetProperty("title").GetString()!, p.GetProperty("command").GetString()!))
        .ToList();
    foreach (var row in fixture.GetProperty("match").EnumerateArray())
    {
        var agents = row.GetProperty("agents").EnumerateObject()
            .ToDictionary(a => a.Name, a => a.Value.EnumerateArray().Select(v => v.GetString()!).ToArray());
        var actual = PaneRoute.MatchingPanes(row.GetProperty("dictation").GetString()!, catalog, agents).Select(p => p.Id).ToList();
        var expected = row.GetProperty("hits").EnumerateArray().Select(v => v.GetString()!).ToList();
        if (!actual.SequenceEqual(expected))
        {
            return TestOutcome.Fail($"{row.GetProperty("name").GetString()}: got [{string.Join(", ", actual)}]");
        }
    }

    return TestOutcome.Pass();
}

static TestOutcome PaneRoutePolicyMatchesFixture()
{
    foreach (var row in PaneRouteFixture().GetProperty("policy").EnumerateArray())
    {
        var hits = row.GetProperty("hits").EnumerateArray().Select(v => new PaneLabel(v.GetString()!, "", "", "")).ToList();
        var decision = PaneRoute.Decide(hits, FixturePick(row));
        var expected = new RouteDecision(NullableString(row, "send"), row.GetProperty("reason").GetString()!);
        if (decision != expected)
        {
            return TestOutcome.Fail($"{row.GetProperty("name").GetString()}: got {decision}");
        }
    }

    return TestOutcome.Pass();
}

static TestOutcome PaneRouteParsesJevAnswersLikeFixture()
{
    foreach (var row in PaneRouteFixture().GetProperty("jev_responses").EnumerateArray())
    {
        var catalog = row.GetProperty("catalog").EnumerateArray().Select(v => v.GetString()!).ToList();
        var actual = PaneRoute.ParseJevPick(row.GetProperty("body").GetString()!, catalog);
        if (actual != FixturePick(row))
        {
            return TestOutcome.Fail($"{row.GetProperty("name").GetString()}: got {actual?.ToString() ?? "null"}");
        }
    }

    return TestOutcome.Pass();
}

// The Jev contract shared with Swift and Python (tests/parity/fixtures/jev_contract.json): the two request builders and
// the pane and body choice readers. Requests compare as JSON. Windows sends no triage request, so those rows are skipped;
// any other kind fails, and both pane and body rows must be there.
static TestOutcome JevContractMatchesSharedFixture()
{
    var fixture = ParityFixture("jev_contract.json");
    static List<string> Strings(JsonElement array) => array.EnumerateArray().Select(v => v.GetString()!).ToList();
    var built = new Dictionary<string, int>();
    foreach (var row in fixture.GetProperty("requests").EnumerateArray())
    {
        var dictation = row.TryGetProperty("dictation", out var said) ? said.GetString()! : "";
        var kind = row.GetProperty("kind").GetString()!;
        string sent;
        switch (kind)
        {
            case "pane":
                var panes = row.GetProperty("panes").EnumerateArray()
                    .Select(p => new PaneLabel(p.GetProperty("id").GetString()!, p.GetProperty("window").GetString()!,
                        p.GetProperty("title").GetString()!, p.GetProperty("command").GetString()!))
                    .ToList();
                var agents = row.GetProperty("agents").EnumerateObject().ToDictionary(a => a.Name, a => Strings(a.Value).ToArray());
                sent = PaneRoute.JevRequestBody(dictation, panes, agents);
                break;
            case "body":
                sent = PaneRoute.JevBodyRequestBody(dictation, Strings(row.GetProperty("candidates")));
                break;
            case "triage":
                continue;
            default:
                return TestOutcome.Fail($"request {row.GetProperty("name").GetString()}: unknown kind {kind}");
        }

        built[kind] = built.GetValueOrDefault(kind) + 1;

        if (!System.Text.Json.Nodes.JsonNode.DeepEquals(
                System.Text.Json.Nodes.JsonNode.Parse(sent), System.Text.Json.Nodes.JsonNode.Parse(row.GetProperty("body").GetRawText())))
        {
            return TestOutcome.Fail($"request {row.GetProperty("name").GetString()}: sent {sent}");
        }
    }

    if (!built.ContainsKey("pane") || !built.ContainsKey("body"))
    {
        return TestOutcome.Fail($"requests: built {built.GetValueOrDefault("pane")} pane and {built.GetValueOrDefault("body")} body rows; both are required");
    }

    // "<kind> accepted" or "<kind> rejected": an empty or one-sided list would pass without reading anything.
    var seen = new HashSet<string>();
    foreach (var row in fixture.GetProperty("responses").EnumerateArray())
    {
        var body = row.GetProperty("body").GetString()!;
        var answers = row.GetProperty("answers");
        (string? Choice, double Confidence)? Want(string id) =>
            answers.TryGetProperty(id, out var answer) && answer.TryGetProperty("choice", out var choice)
                ? (choice.GetString() == "none" ? null : choice.GetString(), answer.GetProperty("confidence").GetDouble())
                : null;
        var pane = PaneRoute.ParseJevPick(body, ["%0", "%1"]);
        var wantPane = Want("pane") is { } p ? new JevPick(p.Choice, p.Confidence) : null;
        var bodyPick = PaneRoute.ParseJevBodyPick(body, ["c0", "c1"]);
        var wantBody = Want("body") is { } b ? new JevBodyPick(b.Choice, b.Confidence) : null;
        if (pane != wantPane || bodyPick != wantBody)
        {
            return TestOutcome.Fail($"response {row.GetProperty("name").GetString()}: pane {pane?.ToString() ?? "null"}, body {bodyPick?.ToString() ?? "null"}");
        }

        seen.Add(wantPane is null ? "pane rejected" : "pane accepted");
        seen.Add(wantBody is null ? "body rejected" : "body accepted");
    }

    var missing = new[] { "pane accepted", "pane rejected", "body accepted", "body rejected" }.Where(k => !seen.Contains(k)).ToList();
    if (missing.Count > 0)
    {
        return TestOutcome.Fail($"responses: no row for {string.Join(", ", missing)}");
    }

    return TestOutcome.Pass();
}

static bool PaneRouteRequestBodyCarriesCatalog()
{
    var panes = new List<PaneLabel> { new("%0", "voice-switch", "editor", "nvim"), new("%1", "dotfiles", "", "node") };
    var agents = new Dictionary<string, string[]> { ["%1"] = ["claude"] };
    using var body = JsonDocument.Parse(PaneRoute.JevRequestBody("dotfiles の claude で、コミットして", panes, agents));
    var root = body.RootElement;
    var question = root.GetProperty("questions").GetProperty("pane");
    var criteria = question.GetProperty("criteria");
    return root.GetProperty("state").GetProperty("dictation").GetString() == "dotfiles の claude で、コミットして"
        && root.GetProperty("model").GetString() == "jev-latest"
        && question.GetProperty("type").GetString() == "choice"
        && criteria.GetProperty("%0").GetProperty("title").GetString() == "editor"
        && criteria.GetProperty("%0").GetProperty("agents").GetArrayLength() == 0
        && criteria.GetProperty("%1").GetProperty("agents")[0].GetString() == "claude"
        && criteria.GetProperty("none").ValueKind == JsonValueKind.String
        && criteria.EnumerateObject().Count() == 3;
}

static bool PaneRouteLogLineNamesHitsPickAndReason() =>
    PaneRoute.LogLine(2, PaneRoute.JevField(new JevPick("%2", 0.87)), new RouteDecision("%2", "jev narrowed"), "quoted") == "tmux: hits=2 jev=%2@0.87 body=quoted -> send %2 (jev narrowed)"
    && PaneRoute.LogLine(1, PaneRoute.JevField(new JevPick(null, 0.9)), new RouteDecision(null, "jev rejected")) == "tmux: hits=1 jev=none@0.90 body=- -> skip (jev rejected)"
    && PaneRoute.LogLine(0, "off", new RouteDecision(null, "no pane matched")) == "tmux: hits=0 jev=off body=- -> skip (no pane matched)";

static bool PaneRouteScanLogCapsCandAndTruncatesKey()
{
    var panes = new List<PaneLabel>();
    for (var i = 0; i < 10; i++)
    {
        panes.Add(new PaneLabel($"%{i}", "win", $"title with spaces {i} and:colon", i == 0 ? "bash" : "node"));
    }

    // 20 kana: key must truncate to 16 and drop the tail (not the full body).
    const string longKey = "あいうえおかきくけこさしすせそたちつてと";
    var line = PaneRoute.ScanLog(panes, longKey);
    var empty = PaneRoute.ScanLog(Array.Empty<PaneLabel>(), "x");
    // Cap 8, sanitize title, key ≤16, empty catalog, LogLine unchanged.
    return line.StartsWith("tmux: scan panes=10 cand=[%0:bash:title_with_spaces_0_and_ ", StringComparison.Ordinal)
        && line.Contains("%7:node:title_with_spaces_7_an", StringComparison.Ordinal)
        && !line.Contains("%8:", StringComparison.Ordinal)
        && line.EndsWith("] key=\"あいうえおかきくけこさしすせそた\"", StringComparison.Ordinal)
        && !line.Contains("ちつてと", StringComparison.Ordinal)
        && empty == "tmux: scan panes=0 cand=[] key=\"x\""
        && PaneRoute.LogLine(0, "off", new RouteDecision(null, "no pane matched")) == "tmux: hits=0 jev=off body=- -> skip (no pane matched)";
}

static TestOutcome PaneRouteExtractsSendBodyLikeFixture()
{
    foreach (var row in PaneRouteFixture().GetProperty("extract").EnumerateArray())
    {
        var actual = PaneRoute.ExtractSendBody(row.GetProperty("dictation").GetString()!);
        var expected = NullableString(row, "body");
        if (actual != expected)
        {
            return TestOutcome.Fail($"{row.GetProperty("name").GetString()}: got {actual ?? "null"}");
        }
    }

    return TestOutcome.Pass();
}


static TestOutcome PaneRouteBuildsSendBodyCandidatesLikeFixture()
{
    foreach (var row in PaneRouteFixture().GetProperty("candidates").EnumerateArray())
    {
        var labels = row.GetProperty("labels").EnumerateArray().Select(v => v.GetString()!).ToList();
        var actual = PaneRoute.SendBodyCandidates(row.GetProperty("dictation").GetString()!, labels);
        var expected = row.GetProperty("candidates").EnumerateArray().Select(v => v.GetString()!).ToList();
        if (!actual.SequenceEqual(expected))
        {
            return TestOutcome.Fail($"{row.GetProperty("name").GetString()}: got [{string.Join(", ", actual)}] want [{string.Join(", ", expected)}]");
        }
    }

    return TestOutcome.Pass();
}


static TestOutcome PaneRouteParsesBodyJevAnswersLikeFixture()
{
    foreach (var row in PaneRouteFixture().GetProperty("body_jev_responses").EnumerateArray())
    {
        var catalog = row.GetProperty("catalog").EnumerateArray().Select(v => v.GetString()!).ToList();
        var actual = PaneRoute.ParseJevBodyPick(row.GetProperty("body").GetString()!, catalog);
        var expected = FixtureBodyPick(row);
        if (actual != expected)
        {
            return TestOutcome.Fail($"{row.GetProperty("name").GetString()}: got {actual} want {expected}");
        }
    }

    return TestOutcome.Pass();
}

static TestOutcome PaneRouteResolvesSendBodyLikeFixture()
{
    foreach (var row in PaneRouteFixture().GetProperty("resolve_body").EnumerateArray())
    {
        var labels = row.GetProperty("labels").EnumerateArray().Select(v => v.GetString()!).ToList();
        var actual = PaneRoute.ResolveSendBody(row.GetProperty("dictation").GetString()!, labels, FixtureBodyPick(row));
        var expected = new SendBodyResult(NullableString(row, "body"), row.GetProperty("reason").GetString()!);
        if (actual != expected)
        {
            return TestOutcome.Fail($"{row.GetProperty("name").GetString()}: got {actual} want {expected}");
        }
    }

    return TestOutcome.Pass();
}

static bool PaneRouteBodyRequestCarriesCandidates()
{
    var candidates = new[] { "ハロー", "テスト" };
    using var body = JsonDocument.Parse(PaneRoute.JevBodyRequestBody("dotfiles にハローを送って", candidates));
    var root = body.RootElement;
    var question = root.GetProperty("questions").GetProperty("body");
    var criteria = question.GetProperty("criteria");
    var stateCandidates = root.GetProperty("state").GetProperty("candidates");
    return root.GetProperty("state").GetProperty("dictation").GetString() == "dotfiles にハローを送って"
        && root.GetProperty("model").GetString() == "jev-latest"
        && question.GetProperty("type").GetString() == "choice"
        && criteria.GetProperty("c0").GetString() == "ハロー"
        && criteria.GetProperty("c1").GetString() == "テスト"
        && criteria.GetProperty("none").ValueKind == JsonValueKind.String
        && stateCandidates.GetProperty("c0").GetString() == "ハロー"
        && stateCandidates.GetProperty("c1").GetString() == "テスト"
        && criteria.EnumerateObject().Count() == 3;
}

static JevBodyPick? FixtureBodyPick(JsonElement row)
{
    if (!row.TryGetProperty("pick", out var pick) || pick.ValueKind == JsonValueKind.Null)
    {
        return null;
    }

    var choice = pick.GetProperty("choice");
    return new JevBodyPick(
        choice.ValueKind == JsonValueKind.Null ? null : choice.GetString(),
        pick.GetProperty("confidence").GetDouble());
}


static bool PaneRouteBodyResolveShortCircuitsQuotes()
{
    var labels = new[] { "dotfiles" };
    var (needJev, early, candidates) = PaneRoute.BeginBodyResolve("dotfiles に「テスト」を送って", labels);
    return !needJev
        && early == new SendBodyResult("テスト", "quoted")
        && candidates.Count == 0;
}

static bool PaneRouteBodyResolveAcceptsInjectedJevBody()
{
    var labels = new[] { "dotfiles" };
    var dictation = "dotfiles にテストを送って";
    var (needJev, early, candidates) = PaneRoute.BeginBodyResolve(dictation, labels);
    if (!needJev || early is not null || candidates.Count == 0)
    {
        return false;
    }

    var resolved = PaneRoute.CompleteBodyResolve(dictation, labels, new JevOutcome<JevBodyPick>.Pick(new JevBodyPick("c2", 0.9)));
    return resolved == new SendBodyResult("テスト", "jev body");
}

static bool PaneRouteBodyResolveSkipsWhenBodyJevOff()
{
    var labels = new[] { "dotfiles" };
    var dictation = "dotfiles にテストを送って";
    var (needJev, _, candidates) = PaneRoute.BeginBodyResolve(dictation, labels);
    var resolved = PaneRoute.CompleteBodyResolve(dictation, labels, new JevOutcome<JevBodyPick>.Off());
    var decision = PaneRoute.RequireSendBody(new RouteDecision("%2", "unique hit"), resolved.Body);
    return needJev
        && candidates.Count > 0
        && resolved == new SendBodyResult(null, "no body pick")
        && decision.SuppressFallback
        && PaneRoute.Disposition(decision, sent: false) == RouteResult.SkippedNoBody;
}

static bool PaneRouteSkipsWhenSendBodyMissing()
{
    var withBody = PaneRoute.RequireSendBody(new RouteDecision("%2", "unique hit"), "ハローワールド");
    var without = PaneRoute.RequireSendBody(new RouteDecision("%2", "unique hit"), null);
    var alreadySkipped = PaneRoute.RequireSendBody(new RouteDecision(null, "no pane matched"), null);
    return withBody == new RouteDecision("%2", "unique hit")
        && without == new RouteDecision(null, "no send body for %2; not sending", SuppressFallback: true)
        && alreadySkipped == new RouteDecision(null, "no pane matched")
        && without.SuppressFallback
        && !withBody.SuppressFallback
        && PaneRoute.Disposition(without, sent: false) == RouteResult.SkippedNoBody
        && PaneRoute.Disposition(withBody, sent: true) == RouteResult.Sent
        && PaneRoute.Disposition(withBody, sent: false).Disposition == RouteDisposition.SendFailed
        && PaneRoute.Disposition(alreadySkipped, sent: false) == RouteResult.NotRouted
        && PaneRoute.LogLine(1, "off", without, "no candidates") == "tmux: hits=1 jev=off body=no candidates -> skip (no send body for %2; not sending)";
}

static bool TranscribeDeadlineMatchesFormula()
{
    // Same contract as Mac transcribeDeadlineSeconds / RESEARCH hyp 2.
    // For non-negative audio, audio+20 is always >= 20; the max(10, …) floor only bites below -10 s.
    if (TranscribeDeadline.Seconds(0) != 20) return false;
    if (TranscribeDeadline.Seconds(5) != 25) return false;
    if (TranscribeDeadline.Seconds(-15) != 10) return false;
    if (Math.Abs(TranscribeDeadline.Seconds(0.5) - 20.5) > 1e-9) return false;
    // 16 kHz 16-bit mono: 1 s = 32000 bytes = 16000 samples → deadline 21 s.
    if (Math.Abs(TranscribeDeadline.SecondsFromPcmBytes(32000) - 21) > 1e-9) return false;
    if (TranscribeDeadline.SecondsFromPcmBytes(0) != 20) return false;
    return true;
}



static bool Normalizes() =>
    TextMatching.Normalize(" 音声 入力。") == "音声入力";

static bool ReadingNormalizationFoldsKatakanaAndWidth() =>
    TextMatching.NormalizeReading("オンセイ") == "おんせい"
    && TextMatching.NormalizeReading("ニュース、") == "にゅーす"
    && TextMatching.NormalizeReading("５０００") == "5000"
    && TextMatching.NormalizeReading("おんせい にゅうりょく") == "おんせいにゅうりょく"
    && TextMatching.EditDistance("おんせい", "おんせん") == 1
    && TextMatching.EditDistance("おんせいにゅうりょく", "おんせんにゅうよく") == 3
    && TextMatching.EditDistance("", "あ") == 1
    && TextMatching.EditDistance("おんせい", "おんせい") == 0;

static bool DecidesCommands()
{
    var config = new VoiceSwitchConfig(["音声入力"], "ja_JP", "wake", StopWords: ["入力ストップ"], StopCommand: "stop");
    return TextMatching.Decide("音声入力", config).Command == "wake"
        && TextMatching.Decide("入力ストップ", config).Command == "stop"
        && TextMatching.Decide("別の言葉", config).Kind == "ignore";
}

static bool SegmentsSyntheticUtterance()
{
    var config = new VoiceSwitchConfig(["test"], null, "true", MaxSeconds: 2.5, HangoverMs: 300, PrerollMs: 300, MinSpeechMs: 300, VadRatio: 3, VadMinRMS: 0.005f);
    var segmenter = new Segmenter(config);
    var quiet = Enumerable.Repeat(0.0001f, Segmenter.FrameLength).ToArray();
    var loud = Enumerable.Range(0, Segmenter.FrameLength)
        .Select(i => (float)(0.2 * Math.Sin(i * 0.5)))
        .ToArray();

    for (var i = 0; i < 7; i++)
    {
        segmenter.Push(quiet);
    }

    for (var i = 0; i < 17; i++)
    {
        segmenter.Push(loud);
    }

    for (var i = 0; i < 20; i++)
    {
        var ev = segmenter.Push(quiet);
        if (ev is { Kind: "utterance" })
        {
            return ev.Samples.Length > Segmenter.FrameLength;
        }
    }

    return false;
}

static bool ExpandsPaths()
{
    Environment.SetEnvironmentVariable("LOCALAPPDATA", @"C:\Users\me\AppData\Local");
    return WindowsPaths.ExpandPath(@"%LOCALAPPDATA%\voice-switch")
        == @"C:\Users\me\AppData\Local\voice-switch";
}

static TestOutcome PowerShellCommandLinesStayShort()
{
    using var temp = RuntimeTemp();
    var originalLocalAppData = Environment.GetEnvironmentVariable("LOCALAPPDATA");
    Environment.SetEnvironmentVariable("LOCALAPPDATA", temp.Dir);
    try
    {
        foreach (var (name, create, script) in new (string, Func<ProcessStartInfo>, string)[]
        {
            ("wake.ps1", SpeechPowerShell.CreatePowerShell, SpeechPowerShell.Script),
            ("dictation.ps1", SpeechPowerShellDictationRecognizer.CreatePowerShell, SpeechPowerShellDictationRecognizer.Script),
        })
        {
            var psi = create();
            var commandLine = $"{psi.FileName} {psi.Arguments}";
            if (commandLine.Length > 4096)
            {
                return TestOutcome.Fail($"{name}: command line is {commandLine.Length} chars (Windows limit 32767)");
            }

            var path = Path.Combine(temp.Dir, "voice-switch", name);
            if (!psi.Arguments.EndsWith($"-File \"{path}\"", StringComparison.Ordinal))
            {
                return TestOutcome.Fail($"{name}: arguments do not end with -File \"{path}\": {psi.Arguments}");
            }

            if (File.ReadAllText(path) != script)
            {
                return TestOutcome.Fail($"{name}: file content differs from Script");
            }

            var stamp = new DateTime(2000, 1, 1, 0, 0, 0, DateTimeKind.Utc);
            File.SetLastWriteTimeUtc(path, stamp);
            create();
            if (File.GetLastWriteTimeUtc(path) != stamp)
            {
                return TestOutcome.Fail($"{name}: rewritten although the content was unchanged");
            }
        }

        return TestOutcome.Pass();
    }
    finally
    {
        Environment.SetEnvironmentVariable("LOCALAPPDATA", originalLocalAppData);
    }
}

static bool ParsesCli()
{
    var options = CliOptions.Parse(["--config", "c.json", "--listen-seconds", "5", "--dry-run", "--recognizers"]);
    try
    {
        CliOptions.Parse(["--listen-seconds", "-1"]);
        return false;
    }
    catch (ArgumentException)
    {
        return options.ConfigPath == "c.json" && options.ListenSeconds == 5 && options.DryRun && options.Recognizers;
    }
}

static bool ParsesCheckPaths()
{
    var many = CliOptions.Parse(["--check", "a.wav", "b.wav", "--config", "c.json"]);
    var one = CliOptions.Parse(["--config", "c.json", "--check", "a.wav"]);
    bool Rejects(string[] args)
    {
        try
        {
            CliOptions.Parse(args);
            return false;
        }
        catch (ArgumentException)
        {
            return true;
        }
    }

    return many.CheckPaths.SequenceEqual(["a.wav", "b.wav"]) && many.ConfigPath == "c.json"
        && one.CheckPaths.SequenceEqual(["a.wav"])
        && CliOptions.Parse(["--recognizers"]).CheckPaths.Count == 0
        && Rejects(["--check"])
        && Rejects(["--check", "--config", "c.json"])
        && Rejects(["--check", "a.wav", "--input-wav", "b.wav"]);
}

static bool CheckModePrintsVerdictPerUtterance()
{
    using var temp = RuntimeTemp();
    var frames = new List<PcmFrame>();
    AddFrames(frames, 3, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 12, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 12, loud: false);
    AddFrames(frames, 12, loud: true);
    var wav = Path.Combine(temp.Dir, "check.wav");
    File.WriteAllBytes(wav, Pcm16Wav.Encode(frames.SelectMany(frame => frame.Samples).ToArray()));
    var recognizer = Recognizing("wake", "wakebody", "stop");
    using var output = new StringWriter();
    var code = CheckMode.RunAsync([wav], DictationRuntimeTestConfig(), recognizer, output).GetAwaiter().GetResult();
    // The last utterance runs to the end of the file; the second of silence Mac appends closes it.
    return code == 0
        && recognizer.Requests.Count == 3
        && output.ToString() == $"{wav}\t[\"wake\", \"dictate:本文\", \"入力ストップ\"]{Environment.NewLine}";
}

static bool RejectsFireDryRun()
{
    try
    {
        CliOptions.Parse(["--dry-run", "--fire"]);
        return false;
    }
    catch (ArgumentException ex)
    {
        return ex.Message.Contains("--dry-run");
    }
}

static bool RejectsConflictingSyntheticWavFlags()
{
    var checks = new[]
    {
        new[] { "--input-wav", "in.wav", "--fire" },
        ["--input-wav", "in.wav", "--recognizers"],
        ["--input-wav", "in.wav", "--check-device"],
        ["--input-wav-fast"],
        ["--output-dir", "out"],
    };
    return checks.All(args =>
    {
        try
        {
            _ = CliOptions.Parse(args);
            return false;
        }
        catch (ArgumentException)
        {
            return true;
        }
    });
}

static bool ProgramRejectsSyntheticWavWithoutDictationConfig()
{
    using var temp = RuntimeTemp();
    var marker = Path.Combine(temp.Dir, "command-ran");
    File.WriteAllText(temp.ConfigPath, System.Text.Json.JsonSerializer.Serialize(new
    {
        wakeWords = new[] { "音声入力" },
        locale = "ja_JP",
        command = $"cmd /c echo sentinel > \"{marker}\"",
        stopWords = new[] { "入力ストップ" },
        stopCommand = "cmd /c echo stop"
    }));
    var missingWav = Path.Combine(temp.Dir, "missing.wav");
    var (code, output) = CaptureConsole(() => VoiceSwitch.Windows.Program.Run(["--config", temp.ConfigPath, "--input-wav", missingWav]));
    return code == 1
        && output.Contains("--input-wav requires a config with dictation", StringComparison.Ordinal)
        && !File.Exists(marker);
}

static bool SyntheticWavWithoutOutputDirSuppressesExternalDispatch()
{
    var options = CliOptions.Parse(["--input-wav", "input.wav"]);
    var withOutput = CliOptions.Parse(["--input-wav", "input.wav", "--output-dir", "out"]);
    return VoiceSwitch.Windows.Program.SyntheticInputSuppressesExternalDispatch(options)
        && !options.DryRun
        && !VoiceSwitch.Windows.Program.SyntheticInputSuppressesExternalDispatch(withOutput);
}

static bool ValidatesConfig()
{
    return Rejects("""{"wakeWords":["a"],"command":""}""", "command")
        && Rejects("""{"wakeWords":["。"],"command":"wake"}""", "wakeWords[0]")
        && Rejects("""{"wakeWords":["a"],"locale":"no_such_locale","command":"wake"}""", "locale");
}

static bool WarnsOnHighDictationTiming() =>
    DictationTimingGuard.ShouldWarnHighEndSilence(24000)
    && DictationTimingGuard.ShouldWarnHighEndSilence(10001)
    && !DictationTimingGuard.ShouldWarnHighEndSilence(10000)
    && !DictationTimingGuard.ShouldWarnHighEndSilence(2400)
    && !DictationTimingGuard.ShouldWarnHighEndSilence(null)
    && DictationTimingGuard.ShouldWarnHighStartTimeout(30000)
    && DictationTimingGuard.ShouldWarnHighStartTimeout(15001)
    && !DictationTimingGuard.ShouldWarnHighStartTimeout(15000)
    && !DictationTimingGuard.ShouldWarnHighStartTimeout(3000)
    && !DictationTimingGuard.ShouldWarnHighStartTimeout(null);

static bool RejectsNumericNoiseReductionMode() =>
    Rejects("""{"wakeWords":["a"],"command":"wake","noiseReduction":{"mode":2}}""", "Config JSON is invalid");

static bool ComparesRecognitionKey()
{
    var baseConfig = new VoiceSwitchConfig(["音声入力"], "ja_JP", "wake", StopWords: ["入力ストップ"]);
    var commandOnly = baseConfig with { Command = "different" };
    var wakeChanged = baseConfig with { WakeWords = ["別"] };
    return baseConfig.RecognitionKey() == commandOnly.RecognitionKey()
        && baseConfig.RecognitionKey() != wakeChanged.RecognitionKey();
}

static bool ConfigWakeWordsCarryReadings()
{
    var plain = new VoiceSwitchConfig(["音声入力", "おんせい"], "ja_JP", "wake");
    var read = plain with { WakeReadings = ["おんせいにゅうりょく", null] };
    var table = new (string Text, string Reading)[]
    {
        ("音声入力", "おんせいにゅうりょく"),
        ("音声", "おんせい"),
        ("音声入る", "おんせいはいる"),
        ("音声に入る", "おんせいにはいる"),
        ("音声に入るよ", "おんせいにはいるよ"),
        ("音声によって", "おんせいによって"),
        ("インプット", "いんぷっと"),
    };
    return read.Wakes().SequenceEqual([new WakeWord("音声入力", "おんせいにゅうりょく"), new WakeWord("おんせい", "おんせい")])
        && plain.Wakes()[0] == new WakeWord("音声入力", "おんせいにゅうりょく")
        && table.All(item => WakeWord.From(item.Text) == new WakeWord(item.Text, item.Reading))
        && WakeWord.From("音声入力", "かすたむよみ") == new WakeWord("音声入力", "かすたむよみ")
        && WakeWord.From("明日") == new WakeWord("明日", "明日")
        && plain.RecognitionKey() == read.RecognitionKey();
}

static TestOutcome ImeGivesKanaReadings()
{
    if (!OperatingSystem.IsWindows())
    {
        return TestOutcome.Skip("requires MS-IME");
    }

    return Check(ImeReadings.Of("音声入力") == "おんせいにゅうりょく" && ImeReadings.Of("おんせい") == "おんせい");
}

static bool ReportsUnsupportedOptions()
{
    var config = new VoiceSwitchConfig(["音声入力"], "ja_JP", "wake", SkipWhileMicInUseBy: ["superwhisper"], Dictation: new DictationConfig(ExcludeBundleIDs: ["com.example"]));
    var warnings = config.UnsupportedWarnings().ToArray();
    return !warnings.Any(w => w.Contains("dictation is parsed"))
        && !warnings.Any(w => w.Contains("skipWhileMicInUseBy"))
        && warnings.Any(w => w.Contains("dictation.excludeProcessNames"));
}

static bool DictationWakePrefixTrimsExactBodyStart()
{
    var config = DictationConfig();
    var session = new DictationSession(config);
    var store = StoreWithRamp(0, 24000);
    var rec = Recognized(1, RecognitionExtent.PrefixHead, 0, 24000, "音声入力今日は晴れです", false,
        Run("音声", 0, 4000), Run("入力", 4000, 10000), Run("今日", 13300, 15700), Run("は", 15700, 17100), Run("晴れ", 17100, 19300), Run("です", 19300, 22000));
    session.Apply(rec, store.Copy);
    return session.IsActive
        && session.PendingBody == new SampleRange(13300, 24000)
        && session.Events.Single().Range == new SampleRange(13300, 24000);
}

static bool DictationRejectedWakeOpensWaitOnly()
{
    static RecognizedUtterance Rejected(long id, long start, string rejectedText, double confidence, RecognitionExtent extent = RecognitionExtent.ClosedUtterance) =>
        new(id, extent, new SampleRange(start, start + 8000), "", [], HadRejectedSpeech: true, Confidence: confidence, RejectedText: rejectedText);

    var config = DictationConfig();
    var store = StoreWithRamp(0, 40000);
    var accepted = new DictationSession(config);
    accepted.Apply(Rejected(1, 0, "音声入力。", 0.35), store.Copy);
    accepted.Apply(Rejected(2, 8000, "音声入力", 0.35), store.Copy);
    var unsure = new DictationSession(config);
    unsure.Apply(Rejected(3, 0, "音声入力", 0.05), store.Copy);
    var longer = new DictationSession(config);
    longer.Apply(Rejected(4, 0, "音声入力です", 0.35), store.Copy);
    var head = new DictationSession(config);
    head.Apply(Rejected(5, 0, "音声入力", 0.35, RecognitionExtent.PrefixHead), store.Copy);
    return accepted.IsAwaitingBody && !accepted.IsActive && accepted.AwaitingWakeEnd == 16000
        && !unsure.IsAwaitingBody && !unsure.IsActive
        && !longer.IsAwaitingBody && !longer.IsActive
        && !head.IsAwaitingBody && !head.IsActive;
}

static bool DictationWakeAndStopBoundariesAreExplicit()
{
    var splitWake = Recognized(1, RecognitionExtent.PrefixHead, 0, 8000, "音声入力本文", false,
        Run("音声", 0, 2000), Run("入力", 2000, 4000), Run("本文", 5000, 8000));
    var fusedWake = Recognized(2, RecognitionExtent.PrefixHead, 0, 8000, "音声入力本文", false,
        Run("音声入力本文", 0, 8000));
    var fusedRemainder = Recognized(6, RecognitionExtent.PrefixHead, 0, 8000, "音声入力本文", false,
        Run("音声", 0, 2000), Run("入力、本文", 2000, 8000));
    var fusedNotWake = Recognized(7, RecognitionExtent.PrefixHead, 0, 8000, "音声認識", false,
        Run("音声", 0, 2000), Run("認識", 2000, 8000));
    var standaloneStop = Recognized(3, RecognitionExtent.ClosedUtterance, 10000, 14000, "入力ストップ", false,
        Run("入力", 10500, 12000), Run("ストップ", 12000, 13500));
    var punctuatedStop = Recognized(8, RecognitionExtent.ClosedUtterance, 10000, 14000, "入力ストップ。", false,
        Run("入力", 10500, 12000), Run("ストップ。", 12000, 13500));
    var embeddedStop = Recognized(4, RecognitionExtent.ClosedUtterance, 15000, 22000, "今日は入力ストップです", false,
        Run("今日は", 15000, 17000), Run("入力", 17000, 18500), Run("ストップ", 18500, 20000), Run("です", 20000, 22000));
    var prefixStop = Recognized(5, RecognitionExtent.PrefixHead, 23000, 27000, "入力ストップ", false,
        Run("入力", 23000, 24500), Run("ストップ", 24500, 26000));

    return DictationBoundaries.LeadingWake(splitWake, ["音声入力"]) == new WakePrefix(4000, 5000)
        && DictationBoundaries.LeadingWake(fusedWake, ["音声入力"]) == new WakePrefix(5333, 5333)
        && DictationBoundaries.LeadingWake(fusedRemainder, ["音声入力"]) == new WakePrefix(5000, 5000)
        && DictationBoundaries.LeadingWake(fusedNotWake, ["音声入力"]) is null
        && DictationBoundaries.StandaloneStopRange(standaloneStop, ["入力ストップ"]) == new SampleRange(10500, 13500)
        && DictationBoundaries.StandaloneStopRange(punctuatedStop, ["入力ストップ"]) == new SampleRange(10500, 13500)
        && DictationBoundaries.StandaloneStopRange(embeddedStop, ["入力ストップ"]) is null
        && DictationBoundaries.StandaloneStopRange(prefixStop, ["入力ストップ"]) is null;
}

static bool DictationStopGrammarResultNeedsConfidenceFloor()
{
    static RecognizedUtterance FromGrammar(long id, double? confidence, RecognitionExtent extent = RecognitionExtent.ClosedUtterance) =>
        new(id, extent, new SampleRange(10000, 14000), "入力ストップ", [Run("入力ストップ", 10500, 13500)], Confidence: confidence, FromStopGrammar: true);
    var floor = DictationBoundaries.StopGrammarMinConfidence;
    var dictated = new RecognizedUtterance(5, RecognitionExtent.ClosedUtterance, new SampleRange(10000, 14000), "入力ストップ", [Run("入力ストップ", 10500, 13500)], Confidence: 0.1);

    return DictationBoundaries.StandaloneStopRange(FromGrammar(1, floor), ["入力ストップ"]) == new SampleRange(10500, 13500)
        && DictationBoundaries.StandaloneStopRange(FromGrammar(2, floor - 0.01), ["入力ストップ"]) is null
        && DictationBoundaries.StandaloneStopRange(FromGrammar(3, null), ["入力ストップ"]) is null
        && DictationBoundaries.StandaloneStopRange(FromGrammar(4, 0.99, RecognitionExtent.PrefixHead), ["入力ストップ"]) is null
        && DictationBoundaries.StandaloneStopRange(FromGrammar(6, 0.28), ["入力ストップ"]) == new SampleRange(10500, 13500)
        && DictationBoundaries.StandaloneStopRange(dictated, ["入力ストップ"]) == new SampleRange(10500, 13500);
}

static bool StopWordJudgementIsWordIndependent()
{
    // Same shape for any stop word: the judgement must not depend on which word it is.
    static bool Behaves(string word, string head, string tail)
    {
        ImmutableArray<LexicalRun> runs = [Run(head, 10500, 12000), Run(tail, 12000, 13500)];
        var alone = new RecognizedUtterance(1, RecognitionExtent.ClosedUtterance, new SampleRange(10000, 14000), word, runs, Confidence: 0.1);
        var embedded = new RecognizedUtterance(2, RecognitionExtent.ClosedUtterance, new SampleRange(10000, 14000), "x " + word + " y",
            [Run("x", 10000, 10500), .. runs, Run("y", 13500, 14000)], Confidence: 0.1);
        var prefix = alone with { Id = 3, Extent = RecognitionExtent.PrefixHead };
        var grammar = alone with { FromStopGrammar = true };
        var floor = DictationBoundaries.StopGrammarMinConfidence;
        return DictationBoundaries.StandaloneStopRange(alone, [word]) == new SampleRange(10500, 13500)
            && DictationBoundaries.StandaloneStopRange(embedded, [word]) is null
            && DictationBoundaries.StandaloneStopRange(prefix, [word]) is null
            && DictationBoundaries.StandaloneStopRange(grammar with { Confidence = floor }, [word]) == new SampleRange(10500, 13500)
            && DictationBoundaries.StandaloneStopRange(grammar with { Confidence = floor - 0.01 }, [word]) is null;
    }

    return Behaves("入力ストップ", "入力", "ストップ") && Behaves("おしまい終了", "おしまい", "終了");
}

static bool ConfigFillsLocaleDefaultStopWords()
{
    using var temp = RuntimeTemp();
    string[]? Stop(string extra)
    {
        var path = Path.Combine(temp.Dir, $"{Guid.NewGuid():N}.json");
        File.WriteAllText(path, $$"""{"wakeWords":["音声入力"],"command":"wake"{{extra}}}""");
        return ConfigLoader.Load(path).StopWords;
    }

    var ja = Stop("");
    var en = Stop(""","locale":"en_US" """.Trim());
    return ja!.SequenceEqual(["入力ストップ"])
        && en!.SequenceEqual(["stop dictation"])
        && Stop(""","locale":"ja-JP" """.Trim())!.SequenceEqual(["入力ストップ"])
        && Stop(""","stopWords":["おしまい終了"]""")!.SequenceEqual(["おしまい終了"])
        && Stop(""","stopWords":[]""")!.Length == 0
        && Stop(""","locale":"fr-FR" """.Trim()) is null;
}

// Live failure 2026-10-26 18:12-18:15: sessions ran to maxSeconds while every closed utterance and tail was "standaloneStop=False".
// Mac stops on a stop word that ends an utterance (Transcript.swift stopWordStart); Windows only on one said alone.
static bool TrailingStopWordFinishesOpenBody()
{
    var words = new[] { "入力ストップ" };
    var trailing = Recognized(3, RecognitionExtent.ClosedUtterance, 23000, 32000, "晴れです入力ストップ。", false,
        Run("晴れです", 23000, 26000), Run("入力", 26500, 28000), Run("ストップ。", 28000, 30000));
    var embedded = Recognized(4, RecognitionExtent.ClosedUtterance, 23000, 32000, "今日は入力ストップです", false,
        Run("今日は", 23000, 25000), Run("入力", 25000, 26500), Run("ストップ", 26500, 28000), Run("です", 28000, 32000));
    var partial = Recognized(5, RecognitionExtent.ClosedUtterance, 23000, 32000, "晴れですストップ", false,
        Run("晴れです", 23000, 26000), Run("ストップ", 28000, 30000));
    var head = trailing with { Id = 6, Extent = RecognitionExtent.PrefixHead };
    var grammar = trailing with { Id = 7, FromStopGrammar = true, Confidence = 0.1 };

    var session = new DictationSession(DictationConfig());
    var store = StoreWithRamp(0, 40000);
    session.Apply(Recognized(1, RecognitionExtent.ClosedUtterance, 0, 10000, "音声入力", false, Run("音声", 0, 4000), Run("入力", 4000, 10000)), store.Copy);
    session.Apply(Recognized(2, RecognitionExtent.ClosedUtterance, 13000, 20000, "今日は", false, Run("今日は", 13000, 20000)), store.Copy);
    var kept = session.Apply(embedded, store.Copy) is null && session.Apply(partial, store.Copy) is null && session.Apply(head, store.Copy) is null;
    var audio = session.Apply(trailing, store.Copy);

    return DictationBoundaries.TrailingStopRange(trailing, words) == new SampleRange(26500, 30000)
        && DictationBoundaries.TrailingStopRange(embedded, words) is null
        && DictationBoundaries.TrailingStopRange(partial, words) is null
        && DictationBoundaries.TrailingStopRange(head, words) is null
        && DictationBoundaries.TrailingStopRange(grammar, words) is null
        && kept
        && audio is { Reason: FinishReason.StandaloneStop }
        && audio.Range == new SampleRange(13000, 26500);
}

static bool DictationLoneWakeWaitsForBody()
{
    var config = DictationConfig();
    var session = new DictationSession(config);
    var store = StoreWithRamp(0, 30000);
    session.Apply(Recognized(1, RecognitionExtent.ClosedUtterance, 0, 10000, "音声入力", false, Run("音声", 0, 4000), Run("入力", 4000, 10000)), store.Copy);
    var before = session.IsAwaitingBody && !session.IsActive;
    session.Apply(Recognized(2, RecognitionExtent.ClosedUtterance, 13000, 20000, "今日は晴れです", false, Run("今日", 13000, 15400), Run("は", 15400, 16000), Run("晴れです", 16000, 20000)), store.Copy);
    return before && session.IsActive && session.PendingBody == new SampleRange(13000, 20000);
}

static bool DictationLoneWakeBodyThenStopSubmitsBody()
{
    var config = DictationConfig();
    var session = new DictationSession(config);
    var store = StoreWithRamp(0, 40000);
    session.Apply(Recognized(1, RecognitionExtent.ClosedUtterance, 0, 10000, "音声入力", false, Run("音声", 0, 4000), Run("入力", 4000, 10000)), store.Copy);
    session.Apply(Recognized(2, RecognitionExtent.ClosedUtterance, 13000, 20000, "今日は晴れです", false, Run("今日", 13000, 15400), Run("は", 15400, 16000), Run("晴れです", 16000, 20000)), store.Copy);
    var audio = session.Apply(Recognized(3, RecognitionExtent.ClosedUtterance, 23000, 26000, "入力ストップ", false, Run("入力", 23000, 24500), Run("ストップ", 24500, 26000)), store.Copy);
    return audio is not null
        && audio.Range == new SampleRange(13000, 23000)
        && session.Events.Select(ev => ev.Kind).SequenceEqual(["started", "submitted"])
        && session.Events.Last().Reason == FinishReason.StandaloneStop;
}

static bool DictationRepeatedWakePrefixKeepsBody()
{
    var config = DictationConfig();
    var session = new DictationSession(config);
    var store = StoreWithRamp(0, 30000);
    session.Apply(Recognized(1, RecognitionExtent.PrefixHead, 0, 22000, "音声入力音声入力本文", false,
        Run("音声", 0, 3000), Run("入力", 3000, 6000), Run("音声", 7000, 10000), Run("入力", 10000, 13000), Run("本文", 17000, 22000)), store.Copy);
    return session.IsActive && session.PendingBody == new SampleRange(17000, 22000);
}

static bool DictationWakeReadingRecoversNearHomophones()
{
    WakeWord[] wakes = [WakeWord.From("音声入力", "おんせいにゅうりょく"), WakeWord.From("音声に入る", "おんせいにはいる"), WakeWord.From("音声", "おんせい")];
    var onsenNiHairu = Recognized(1, RecognitionExtent.ClosedUtterance, 0, 8000, "温泉に入る", false,
        Run("温泉", 0, 4000, "おんせん"), Run("に", 4000, 5000, "に"), Run("入", 5000, 7000, "はい"), Run("る", 7000, 8000, "る"));
    var onsui = Recognized(2, RecognitionExtent.ClosedUtterance, 0, 4000, "温水", false, Run("温水", 0, 4000, "おんすい"));
    var osen = Recognized(3, RecognitionExtent.ClosedUtterance, 0, 4000, "汚染", false, Run("汚染", 0, 4000, "おせん"));
    var onsenWa = Recognized(4, RecognitionExtent.ClosedUtterance, 0, 5000, "温泉は", false, Run("温泉", 0, 4000, "おんせん"), Run("は", 4000, 5000, "は"));
    var exactThenBody = Recognized(5, RecognitionExtent.ClosedUtterance, 0, 16000, "音声入力明日", false,
        Run("音声", 0, 4000, "おんせい"), Run("入力", 4000, 10000, "にゅうりょく"), Run("明日", 13000, 16000, "あした"));
    var wakeThenFuzzy = Recognized(6, RecognitionExtent.ClosedUtterance, 0, 12000, "音声入力温泉本文", false,
        Run("音声入力", 0, 4000, "おんせいにゅうりょく"), Run("温泉", 4000, 8000, "おんせん"), Run("本文", 9000, 12000, "ほんぶん"));
    return DictationBoundaries.LeadingWake(onsenNiHairu, wakes) == new WakePrefix(8000, null, wakes[1], 1)
        && DictationBoundaries.LeadingWake(onsui, wakes) == new WakePrefix(4000, null, wakes[2], 1)
        // A PrefixHead is the first seconds of a longer utterance, so it is never "the whole utterance".
        && DictationBoundaries.LeadingWake(onsui with { Extent = RecognitionExtent.PrefixHead }, wakes) is null
        && DictationBoundaries.LeadingWake(osen, wakes) is null
        && DictationBoundaries.LeadingWake(onsenWa, wakes) is null
        && DictationBoundaries.LeadingWake(exactThenBody, wakes) == new WakePrefix(10000, 13000)
        && DictationBoundaries.LeadingWake(wakeThenFuzzy, wakes) == new WakePrefix(4000, 4000);
}

// H2d: live miss 縫製入力 as whole closed at d=2 (wake-only). d=2 needs reading len≥MinReadingDistance2=10 and
// whole utterance — not a prefix, and not len <10 wakes (いんぷっと=5; おんせいにはいる=8 whole ほうせいにはいる). ShortWake stays ≤1.
static bool DictationLongWakeReadingRecoversDistance2ClosedHosei()
{
    var longWake = WakeWord.From("音声入力", "おんせいにゅうりょく"); // len=10
    var hairuWake = WakeWord.From("音声に入る", "おんせいにはいる"); // len=8: H2c residual at d=2
    var hairuYoWake = WakeWord.From("音声に入るよ", "おんせいにはいるよ"); // len=9: stays ≤1
    var shortWake = WakeWord.From("おんせい");
    var inputWake = WakeWord.From("インプット", "いんぷっと"); // len=5: H2b ambient FP at d=2
    WakeWord[] wakes = [longWake, hairuWake, hairuYoWake, shortWake, inputWake];
    var hosei = Recognized(1, RecognitionExtent.ClosedUtterance, 0, 10000, "縫製入力", false,
        Run("縫製", 0, 4000, "ほうせい"), Run("入力", 4000, 10000, "にゅうりょく"));
    var hoseiSpaced = Recognized(2, RecognitionExtent.ClosedUtterance, 0, 10000, "縫製入力", false,
        Run("縫製入力", 0, 10000, "ほうせい にゅうりょく"));
    var hoseiPrefix = hosei with { Extent = RecognitionExtent.PrefixHead };
    // ShortWakeReading=4: ほうせい↔おんせい is distance 2 and must stay rejected.
    var hoseiShortOnly = Recognized(3, RecognitionExtent.ClosedUtterance, 0, 4000, "縫製", false, Run("縫製", 0, 4000, "ほうせい"));
    // Before H2b, d=2 could match as a size±1 prefix of a longer closed utterance (FP on other long wakes).
    var hoseiThenBody = Recognized(4, RecognitionExtent.ClosedUtterance, 0, 16000, "縫製入力明日", false,
        Run("縫製", 0, 4000, "ほうせい"), Run("入力", 4000, 10000, "にゅうりょく"), Run("明日", 13000, 16000, "あした"));
    var hoseiHairuThenBody = Recognized(5, RecognitionExtent.ClosedUtterance, 0, 14000, "縫製に入る明日", false,
        Run("縫製", 0, 4000, "ほうせい"), Run("に", 4000, 5000, "に"), Run("入", 5000, 7000, "はい"), Run("る", 7000, 8000, "る"),
        Run("明日", 11000, 14000, "あした"));
    // H2d: whole-closed ほうせいにはいる must NOT match 音声に入る (len=8 < MinReadingDistance2=10) at d=2.
    var hoseiHairuWhole = Recognized(10, RecognitionExtent.ClosedUtterance, 0, 8000, "縫製に入る", false,
        Run("縫製", 0, 4000, "ほうせい"), Run("に", 4000, 5000, "に"), Run("入", 5000, 7000, "はい"), Run("る", 7000, 8000, "る"));
    var hoseiHairuWholeFused = Recognized(11, RecognitionExtent.ClosedUtterance, 0, 8000, "縫製に入る", false,
        Run("縫製に入る", 0, 8000, "ほうせいにはいる"));
    // Optional: len=9 wake stays at d≤1.
    var hoseiHairuYo = Recognized(12, RecognitionExtent.ClosedUtterance, 0, 9000, "縫製に入るよ", false,
        Run("縫製に入るよ", 0, 9000, "ほうせいにはいるよ"));
    // H2c: いんぷっと (len=5) must not accept d=2 whole closed (妊婦と / インクと from H4 replay).
    var ninputo = Recognized(6, RecognitionExtent.ClosedUtterance, 0, 5000, "妊婦と", false,
        Run("妊婦", 0, 3500, "にんぷ"), Run("と", 3500, 5000, "と"));
    var inkuto = Recognized(7, RecognitionExtent.ClosedUtterance, 0, 5000, "インクと", false,
        Run("インク", 0, 3500, "いんく"), Run("と", 3500, 5000, "と"));
    var ninputoFused = Recognized(8, RecognitionExtent.ClosedUtterance, 0, 5000, "にんぷと", false,
        Run("にんぷと", 0, 5000, "にんぷと"));
    var inkutoFused = Recognized(9, RecognitionExtent.ClosedUtterance, 0, 5000, "いんくと", false,
        Run("いんくと", 0, 5000, "いんくと"));
    var hit = DictationBoundaries.LeadingWake(hosei, wakes);
    var spaced = DictationBoundaries.LeadingWake(hoseiSpaced, wakes);
    return hit == new WakePrefix(10000, null, longWake, 2)
        && spaced == new WakePrefix(10000, null, longWake, 2)
        && hit is { BodyStart: null, Distance: 2, ByReading: not null }
        && DictationBoundaries.LeadingWake(hoseiPrefix, wakes) is null
        && DictationBoundaries.LeadingWake(hoseiShortOnly, [shortWake]) is null
        && DictationBoundaries.LeadingWake(hoseiShortOnly, wakes) is null
        && DictationBoundaries.LeadingWake(hoseiThenBody, wakes) is null
        && DictationBoundaries.LeadingWake(hoseiHairuThenBody, [hairuWake]) is null
        && DictationBoundaries.LeadingWake(hoseiHairuThenBody, wakes) is null
        && DictationBoundaries.LeadingWake(hoseiHairuWhole, [hairuWake]) is null
        && DictationBoundaries.LeadingWake(hoseiHairuWhole, wakes) is null
        && DictationBoundaries.LeadingWake(hoseiHairuWholeFused, [hairuWake]) is null
        && DictationBoundaries.LeadingWake(hoseiHairuWholeFused, wakes) is null
        && DictationBoundaries.LeadingWake(hoseiHairuYo, [hairuYoWake]) is null
        && DictationBoundaries.LeadingWake(hoseiHairuYo, wakes) is null
        && DictationBoundaries.LeadingWake(ninputo, [inputWake]) is null
        && DictationBoundaries.LeadingWake(inkuto, [inputWake]) is null
        && DictationBoundaries.LeadingWake(ninputoFused, [inputWake]) is null
        && DictationBoundaries.LeadingWake(inkutoFused, [inputWake]) is null
        && DictationBoundaries.LeadingWake(ninputo, wakes) is null
        && DictationBoundaries.LeadingWake(inkuto, wakes) is null;
}

// s1: a long closed wake (reading len>=MinReadingDistance2) at d<=2 may keep a one-kana tail that is
// exactly は, よ, ね, な, or わ. Not の. Not a content word. Mirrors corpus rows hosei-wa/ne/yo (wake)
// and hosei-no/ashita/honbun plus ninshiki-fused/split (no-wake).
static bool DictationLongWakeReadingKeepsParticleTail()
{
    var longWake = WakeWord.From("音声入力", "おんせいにゅうりょく"); // len=10
    WakeWord[] wakes = [longWake];
    var wa = Recognized(1, RecognitionExtent.ClosedUtterance, 0, 11000, "縫製入力は", false,
        Run("縫製入力は", 0, 11000, "ほうせいにゅうりょくは"));
    var ne = Recognized(2, RecognitionExtent.ClosedUtterance, 0, 11000, "縫製入力ね", false,
        Run("縫製入力ね", 0, 11000, "ほうせいにゅうりょくね"));
    var yo = Recognized(3, RecognitionExtent.ClosedUtterance, 0, 11000, "縫製入力よ", false,
        Run("縫製入力よ", 0, 11000, "ほうせいにゅうりょくよ"));
    var na = Recognized(4, RecognitionExtent.ClosedUtterance, 0, 11000, "縫製入力な", false,
        Run("縫製入力な", 0, 11000, "ほうせいにゅうりょくな"));
    var waKana = Recognized(5, RecognitionExtent.ClosedUtterance, 0, 11000, "縫製入力わ", false,
        Run("縫製入力わ", 0, 11000, "ほうせいにゅうりょくわ"));
    var no = Recognized(6, RecognitionExtent.ClosedUtterance, 0, 11000, "縫製入力の", false,
        Run("縫製入力の", 0, 11000, "ほうせいにゅうりょくの"));
    var ashita = Recognized(7, RecognitionExtent.ClosedUtterance, 0, 16000, "縫製入力明日", false,
        Run("縫製", 0, 4000, "ほうせい"), Run("入力", 4000, 10000, "にゅうりょく"), Run("明日", 13000, 16000, "あした"));
    var honbun = Recognized(8, RecognitionExtent.ClosedUtterance, 0, 14000, "縫製入力の本文です", false,
        Run("縫製", 0, 3000, "ほうせい"), Run("入力", 3000, 7000, "にゅうりょく"), Run("の", 7000, 8000, "の"),
        Run("本文", 8000, 12000, "ほんぶん"), Run("です", 12000, 14000, "です"));
    var ninshikiFused = Recognized(9, RecognitionExtent.ClosedUtterance, 0, 6000, "音声認識", false,
        Run("音声認識", 0, 6000));
    var ninshikiSplit = Recognized(10, RecognitionExtent.ClosedUtterance, 0, 8000, "音声認識の精度を上げたい", false,
        Run("音声", 0, 2000), Run("認識", 2000, 4000), Run("の", 4000, 4500), Run("精度", 4500, 6000), Run("を上げたい", 6000, 8000));
    // A probe without the prefix gap is not closed, so the d=2 tail stays rejected.
    var waProbe = wa with { Extent = RecognitionExtent.Probe, TailSilenceSamples = 0 };
    return DictationBoundaries.LeadingWake(wa, wakes) is { BodyStart: null, Distance: 2, ByReading: not null }
        && DictationBoundaries.LeadingWake(ne, wakes) is { BodyStart: null, Distance: 2, ByReading: not null }
        && DictationBoundaries.LeadingWake(yo, wakes) is { BodyStart: null, Distance: 2, ByReading: not null }
        && DictationBoundaries.LeadingWake(na, wakes) is { BodyStart: null, Distance: 2, ByReading: not null }
        && DictationBoundaries.LeadingWake(waKana, wakes) is { BodyStart: null, Distance: 2, ByReading: not null }
        && DictationBoundaries.LeadingWake(no, wakes) is null
        && DictationBoundaries.LeadingWake(ashita, wakes) is null
        && DictationBoundaries.LeadingWake(honbun, wakes) is null
        && DictationBoundaries.LeadingWake(ninshikiFused, wakes) is null
        && DictationBoundaries.LeadingWake(ninshikiSplit, wakes) is null
        && DictationBoundaries.LeadingWake(waProbe, wakes) is null;
}

// s2: a short closed wake (reading len<=ShortWakeReading) at d==0 may keep exactly です or
// ます when the wake plus the tail are one lexeme. Not d<=1. Not a one-kana tail. Mirrors
// corpus rows onsei-desu/onsei-masu (wake) and onsen-desu/onsen-wa/onsei-memo plus
// ninshiki-fused/split (no-wake). Split lexemes 音声 + です stay on the prefix-gap rule.
static bool DictationShortWakeReadingKeepsCopulaTail()
{
    var shortWake = WakeWord.From("音声", "おんせい"); // len=4
    var longWake = WakeWord.From("音声入力", "おんせいにゅうりょく"); // len=10
    WakeWord[] wakes = [longWake, shortWake];
    var desu = Recognized(1, RecognitionExtent.ClosedUtterance, 0, 6000, "音声です", false,
        Run("音声です", 0, 6000, "おんせいです"));
    var masu = Recognized(2, RecognitionExtent.ClosedUtterance, 0, 6000, "音声ます", false,
        Run("音声ます", 0, 6000, "おんせいます"));
    var onsenDesu = Recognized(3, RecognitionExtent.ClosedUtterance, 0, 6000, "温泉です", false,
        Run("温泉です", 0, 6000, "おんせんです"));
    var onsenWa = Recognized(4, RecognitionExtent.ClosedUtterance, 0, 5000, "温泉は", false,
        Run("温泉", 0, 4000, "おんせん"), Run("は", 4000, 5000, "は"));
    var memo = Recognized(5, RecognitionExtent.ClosedUtterance, 0, 7000, "音声メモ", false,
        Run("音声", 0, 4000, "おんせい"), Run("メモ", 4000, 7000, "めも"));
    var splitCopula = Recognized(6, RecognitionExtent.ClosedUtterance, 0, 6000, "音声です", false,
        Run("音声", 0, 4000, "おんせい"), Run("です", 4000, 6000, "です"));
    var ninshikiFused = Recognized(7, RecognitionExtent.ClosedUtterance, 0, 6000, "音声認識", false,
        Run("音声認識", 0, 6000));
    var ninshikiSplit = Recognized(8, RecognitionExtent.ClosedUtterance, 0, 8000, "音声認識の精度を上げたい", false,
        Run("音声", 0, 2000), Run("認識", 2000, 4000), Run("の", 4000, 4500), Run("精度", 4500, 6000), Run("を上げたい", 6000, 8000));
    // A probe without the prefix gap is not closed, so the copula tail stays rejected.
    var desuProbe = desu with { Extent = RecognitionExtent.Probe, TailSilenceSamples = 0 };
    return DictationBoundaries.LeadingWake(desu, wakes) is { Distance: 0, ByReading: not null }
        && DictationBoundaries.LeadingWake(masu, wakes) is { Distance: 0, ByReading: not null }
        && DictationBoundaries.LeadingWake(onsenDesu, wakes) is null
        && DictationBoundaries.LeadingWake(onsenWa, wakes) is null
        && DictationBoundaries.LeadingWake(memo, wakes) is null
        && DictationBoundaries.LeadingWake(splitCopula, wakes) is null
        && DictationBoundaries.LeadingWake(ninshikiFused, wakes) is null
        && DictationBoundaries.LeadingWake(ninshikiSplit, wakes) is null
        && DictationBoundaries.LeadingWake(desuProbe, wakes) is null;
}

// s3: if LeadingWake would miss, one alternate whose reading exactly equals a long wake
// reading (len>=10) plus a primary whole-utterance reading within raw distance 3 accepts
// wake-only. Mirrors corpus rows houzei-alt (wake), houzei (miss, no alternate) and
// zatsudan-alt (no-wake, far primary). Not on probes, even past the prefix gap. Not for
// short wakes.
static bool DictationLeadingWakeAcceptsExactAlternateInsideNearMiss()
{
    var longWake = WakeWord.From("音声入力", "おんせいにゅうりょく"); // len=10
    WakeWord[] wakes = [longWake];
    var houzeiAlt = Recognized(1, RecognitionExtent.ClosedUtterance, 0, 10000, "法政入力", false,
        Run("法政入力", 0, 10000, "ほうぜいにゅうりょく")) with
    {
        Alternates = [new RecognitionAlternate("音声入力", "おんせいにゅうりょく")],
    };
    var houzei = Recognized(2, RecognitionExtent.ClosedUtterance, 0, 10000, "法政入力", false,
        Run("法政入力", 0, 10000, "ほうぜいにゅうりょく"));
    var zatsudanAlt = Recognized(3, RecognitionExtent.ClosedUtterance, 0, 8000, "雑談です", false,
        Run("雑談です", 0, 8000, "ざつだんです")) with
    {
        Alternates = [new RecognitionAlternate("音声入力", "おんせいにゅうりょく")],
    };
    var shortWake = WakeWord.From("音声", "おんせい"); // len=4
    var anzenAlt = Recognized(4, RecognitionExtent.ClosedUtterance, 0, 6000, "安全", false,
        Run("安全", 0, 6000, "あんぜん")) with
    {
        Alternates = [new RecognitionAlternate("音声", "おんせい")],
    };
    // Probes never use the alternate rule, even past the prefix gap.
    var houzeiAltProbe = houzeiAlt with { Extent = RecognitionExtent.Probe, TailSilenceSamples = 0 };
    var houzeiAltGapProbe = houzeiAlt with { Extent = RecognitionExtent.Probe, TailSilenceSamples = DictationBoundaries.PrefixGapSamples };
    return DictationBoundaries.LeadingWake(houzeiAlt, wakes) is { BodyStart: null, Distance: 3, ByReading: not null }
        && DictationBoundaries.LeadingWake(houzei, wakes) is null
        && DictationBoundaries.LeadingWake(zatsudanAlt, wakes) is null
        && DictationBoundaries.LeadingWake(anzenAlt, [shortWake]) is null
        && DictationBoundaries.LeadingWake(houzeiAltProbe, wakes) is null
        && DictationBoundaries.LeadingWake(houzeiAltGapProbe, wakes) is null;
}

// s4: a rejected hypothesis whose text equals a wake reading at distance 0 (after
// NormalizeReading) opens a wait but never a body. Mirrors corpus rows rejected-kana
// (wake) and rejected-kanji (wake, surface equality), plus the no-wake guards
// rejected-low, rejected-longer, rejected-prefix and rejected-kana-hosei (d != 0).
// Every caller passes config.Wakes(), so a kana rejected text wakes only when the
// config carries that reading.
static bool DictationRejectedWakeAcceptsReadingAtDistanceZero()
{
    static RecognizedUtterance RejectedReading(string rejectedText, double confidence, RecognitionExtent extent = RecognitionExtent.ClosedUtterance) =>
        new(1, extent, new SampleRange(0, 8000), "", [], HadRejectedSpeech: true, Confidence: confidence, RejectedText: rejectedText);

    var config = DictationConfig() with { WakeReadings = ["おんせいにゅうりょく"] };
    var wakes = config.Wakes();
    var kana = RejectedReading("おんせいにゅうりょく", 0.35);
    var katakana = RejectedReading("オンセイニュウリョク", 0.35);
    var kanji = RejectedReading("音声入力", 0.35);
    var low = RejectedReading("音声入力", 0.05);
    var longer = RejectedReading("音声入力です", 0.35);
    var kanaLonger = RejectedReading("おんせいにゅうりょくです", 0.35);
    var hosei = RejectedReading("ほうせいにゅうりょく", 0.35);
    var prefix = RejectedReading("音声入力", 0.35, RecognitionExtent.PrefixHead);
    var direct = DictationBoundaries.RejectedWake(kana, wakes) is { BodyStart: null }
        && DictationBoundaries.RejectedWake(katakana, wakes) is { BodyStart: null }
        && DictationBoundaries.RejectedWake(kanji, wakes) is { BodyStart: null }
        && DictationBoundaries.RejectedWake(low, wakes) is null
        && DictationBoundaries.RejectedWake(longer, wakes) is null
        && DictationBoundaries.RejectedWake(kanaLonger, wakes) is null
        && DictationBoundaries.RejectedWake(hosei, wakes) is null
        && DictationBoundaries.RejectedWake(prefix, wakes) is null;

    // With the built-in table the surface config also carries the reading, so the kana
    // hypothesis now hits there too: surface WakeWord.From("音声入力") reads おんせいにゅうりょく.
    var surface = DictationConfig();
    var surfaceHit = DictationBoundaries.RejectedWake(kana, surface.Wakes()) is { BodyStart: null };

    var store = StoreWithRamp(0, 40000);
    var waited = new DictationSession(config);
    waited.Apply(kana, store.Copy);
    var surfaced = new DictationSession(surface);
    surfaced.Apply(kana, store.Copy);
    var guarded = new DictationSession(config);
    guarded.Apply(hosei, store.Copy);
    return direct && surfaceHit
        && waited.IsAwaitingBody && !waited.IsActive
        && surfaced.IsAwaitingBody && !surfaced.IsActive
        && !guarded.IsAwaitingBody && !guarded.IsActive;
}

static bool DictationKanaWakeMatchesKanjiThroughReading()
{
    var kana = WakeWord.From("おんせい");
    var fourKanji = WakeWord.From("音声入力", "おんせいにゅうりょく");
    var kanjiWithReading = Recognized(1, RecognitionExtent.ClosedUtterance, 0, 7000, "音声メモ", false, Run("音声", 0, 4000, "おんせい"), Run("メモ", 4000, 7000, "めも"));
    var kanjiWithoutReading = Recognized(2, RecognitionExtent.ClosedUtterance, 0, 4000, "音声", false, Run("音声", 0, 4000));
    var fusedKanaText = Recognized(3, RecognitionExtent.ClosedUtterance, 0, 8000, "おんせい入力", false, Run("おんせい入力", 0, 8000, "おんせいにゅうりょく"));
    var fusedTail = Recognized(4, RecognitionExtent.ClosedUtterance, 0, 10000, "音声にゅうりょく今日", false,
        Run("音声", 0, 2000, "おんせい"), Run("にゅうりょく今日", 2000, 10000, "にゅうりょくきょう"));
    var kanjiAlone = Recognized(5, RecognitionExtent.ClosedUtterance, 0, 4000, "音声", false, Run("音声", 0, 4000, "おんせい"));
    return DictationBoundaries.LeadingWake(kanjiAlone, [kana]) == new WakePrefix(4000, null, kana, 0)
        // A 4-kana reading is too unspecific to cut a body: 音声メモ… and 音声認識… are ordinary speech.
        && DictationBoundaries.LeadingWake(kanjiWithReading, [kana]) is null
        && DictationBoundaries.LeadingWake(kanjiWithoutReading, [kana]) is null
        && DictationBoundaries.LeadingWake(fusedKanaText, [fourKanji]) == new WakePrefix(8000, null, fourKanji, 0)
        // にゅうりょくきょう is 9 kana and the wake ends 6 kana into it: 2000 + 8000 * 6 / 9.
        && DictationBoundaries.LeadingWake(fusedTail, [fourKanji]) == new WakePrefix(7333, 7333, fourKanji, 0);
}

static bool DictationSessionOpensWaitOnFuzzyWake()
{
    var config = DictationConfig() with { WakeWords = ["音声に入る"], WakeReadings = ["おんせいにはいる"] };
    var session = new DictationSession(config);
    var store = StoreWithRamp(0, 30000);
    session.Apply(Recognized(1, RecognitionExtent.ClosedUtterance, 0, 8000, "温泉に入る", false,
        Run("温泉", 0, 4000, "おんせん"), Run("に", 4000, 5000, "に"), Run("入", 5000, 7000, "はい"), Run("る", 7000, 8000, "る")), store.Copy);
    var waiting = session.IsAwaitingBody && !session.IsActive && session.AwaitingWakeEnd == 8000;
    session.Apply(Recognized(2, RecognitionExtent.ClosedUtterance, 10000, 14000, "本文", false, Run("本文", 10000, 14000, "ほんぶん")), store.Copy);
    return waiting && session.IsActive && session.PendingBody == new SampleRange(10000, 14000);
}

static bool ConfigLoadsEarlyWakeMs()
{
    using var temp = RuntimeTemp();
    var on = Path.Combine(temp.Dir, "on.json");
    var off = Path.Combine(temp.Dir, "off.json");
    File.WriteAllText(on, """{"wakeWords":["音声入力"],"command":"wake","earlyWakeMs":300}""");
    File.WriteAllText(off, """{"wakeWords":["音声入力"],"command":"wake"}""");
    return ConfigLoader.Load(on).EarlyWakeMs == 300 && ConfigLoader.Load(off).EarlyWakeMs is null;
}

static bool SegmenterProbeFiresAtGapsAndGrowth()
{
    var quiet = Enumerable.Repeat(0.0001f, Segmenter.FrameLength).ToArray();
    var loud = Enumerable.Range(0, Segmenter.FrameLength).Select(i => (float)(0.2 * Math.Sin(i * 0.5))).ToArray();
    VoiceSwitchConfig Config(int? earlyWakeMs, double maxSeconds = 2.5) =>
        new(["test"], null, "true", MaxSeconds: maxSeconds, HangoverMs: 300, PrerollMs: 300, MinSpeechMs: 300, VadRatio: 3, VadMinRMS: 0.005f, EarlyWakeMs: earlyWakeMs);
    // "frame:samples:tail" for each probe; the frame index counts from the first push.
    List<string> Trace(Segmenter segmenter, params (int Count, bool Loud)[] runs)
    {
        var fired = new List<string>();
        var index = 0;
        foreach (var (count, isLoud) in runs)
        {
            for (var i = 0; i < count; i++, index++)
            {
                if (segmenter.Push(isLoud ? loud : quiet) is null && segmenter.Probe() is { } probe)
                {
                    fired.Add($"{index}:{probe.Samples.Length}:{probe.TailSilenceSamples}");
                }
            }
        }

        return fired;
    }

    var gaps = Trace(new Segmenter(Config(10000)), (7, false), (17, true), (12, false));
    var off = Trace(new Segmenter(Config(null)), (7, false), (17, true), (12, false));
    var actionGaps = Trace(new Segmenter(Config(null) with { Windows = new WindowsActions([new WakeAction("progress", ["プログレス"], "alter://action/1")]) }), (7, false), (40, true), (12, false));
    var growth = new Segmenter(Config(300));
    var beforeReset = Trace(growth, (7, false), (20, true));
    growth.Reset();
    var afterReset = Trace(growth, (7, false), (10, true));
    var capped = new Segmenter(Config(10000, maxSeconds: 0.5));
    var skippedProbes = Trace(capped, (7, false), (40, true), (2, false));
    return gaps.SequenceEqual(["25:12480:960", "28:13920:2400"])
        && off.Count == 0
        && actionGaps.SequenceEqual(["48:23520:960", "51:24960:2400"])
        // Why: the probe retains the seven preroll frames but only the subsequent speech starts its timer.
        && beforeReset.SequenceEqual(["16:8160:0", "26:12960:0"])
        && afterReset.SequenceEqual(["16:8160:0"])
        && capped.IsSkipping
        && skippedProbes.Count == 0;
}

static bool EarlyWakeFiresOnlySafeProbes()
{
    WakeWord[] wakes = [WakeWord.From("音声", "おんせい"), WakeWord.From("音声入力", "おんせいにゅうりょく"), WakeWord.From("音声に入る", "おんせいにはいる")];
    WakePrefix? Early(string text, long tail, params LexicalRun[] runs) =>
        DictationBoundaries.Verdict(new RecognizedUtterance(1, RecognitionExtent.Probe, new SampleRange(0, 8000), text, runs.ToImmutableArray(), TailSilenceSamples: tail), [new WakeSet(null, wakes)])?.Prefix;
    LexicalRun[] onsei = [Run("音声", 0, 3000)];
    LexicalRun[] onseiNyu = [Run("音声", 0, 2000), Run("入", 2000, 3000)];
    LexicalRun[] onseiNyuryoku = [Run("音声", 0, 2000), Run("入力", 2000, 4000)];
    LexicalRun[] kanaOnsei = [Run("音性", 0, 3000, "おんせい")];
    LexicalRun[] onsenNiHairu = [Run("温泉", 0, 2000, "おんせん"), Run("に", 2000, 3000, "に"), Run("入", 3000, 4000, "はい"), Run("る", 4000, 5000, "る")];
    return Early("音声", 960, onsei) is null
        && Early("音声", 2400, onsei) == new WakePrefix(3000, null)
        && Early("音声入", 0, onseiNyu) is null
        && Early("音声入", 2400, onseiNyu) is null
        && Early("音声入力", 960, onseiNyuryoku) == new WakePrefix(4000, null)
        && Early("音声入力", 0, onseiNyuryoku) is null
        && Early("音声入力明日", 0, Run("音声入力", 0, 4000), Run("明日", 4500, 7000)) == new WakePrefix(4000, 4500)
        && Early("音性", 960, kanaOnsei) is null
        && Early("音性", 2400, kanaOnsei) is { WakeEnd: 3000, BodyStart: null, Distance: 0 }
        && Early("温泉に入る", 2400, onsenNiHairu) is null;
}

static bool LeadingWakeNeedsPauseAfterShortWake()
{
    string[] wakes = ["音声", "音声入力"];
    var noun = Recognized(1, RecognitionExtent.ClosedUtterance, 0, 8000, "音声認識の精度を上げたい", false,
        Run("音声", 0, 2000), Run("認識", 2000, 4000), Run("の", 4000, 4500), Run("精度", 4500, 6000), Run("を上げたい", 6000, 8000));
    var paused = Recognized(2, RecognitionExtent.ClosedUtterance, 0, 9000, "音声明日", false, Run("音声", 0, 2000), Run("明日", 5200, 7000));
    var fusedNoun = Recognized(3, RecognitionExtent.ClosedUtterance, 0, 6000, "音声認識", false, Run("音声認識", 0, 6000));
    var fusedWake = Recognized(4, RecognitionExtent.PrefixHead, 0, 6000, "音声入力今日", false, Run("音声入力今日", 0, 6000));
    var longWake = Recognized(5, RecognitionExtent.ClosedUtterance, 0, 6000, "音声入力今日", false, Run("音声入力", 0, 4000), Run("今日", 4100, 6000));
    return DictationBoundaries.LeadingWake(noun, wakes) is null
        && DictationBoundaries.LeadingWake(paused, wakes) == new WakePrefix(2000, 5200)
        && DictationBoundaries.LeadingWake(fusedNoun, wakes) is null
        && DictationBoundaries.LeadingWake(fusedWake, wakes) == new WakePrefix(4000, 4000)
        && DictationBoundaries.LeadingWake(longWake, wakes) == new WakePrefix(4000, 4100);
}

static bool DictationSessionKeepsProbeWakeOutOfBody()
{
    var config = DictationConfig();
    var store = StoreWithRamp(0, 20000);
    RecognizedUtterance Probe(long id, string text, long sourceEnd, long tail, params LexicalRun[] runs) =>
        new(id, RecognitionExtent.Probe, new SampleRange(0, sourceEnd), text, runs.ToImmutableArray(), TailSilenceSamples: tail);
    var probeWake = Probe(1, "音声入力", 8000, 960, Run("音声入力", 1000, 6000));

    var duplicate = new DictationSession(config);
    duplicate.Apply(probeWake, store.Copy);
    var waited = duplicate.IsAwaitingBody && duplicate.AwaitingWakeEnd == 6000;
    duplicate.Apply(Recognized(2, RecognitionExtent.ClosedUtterance, 0, 14000, "テスト", false, Run("テスト", 1000, 12000)), store.Copy);

    var shorter = new DictationSession(config);
    shorter.Apply(probeWake, store.Copy);
    shorter.Apply(Recognized(3, RecognitionExtent.ClosedUtterance, 0, 5000, "テスト", false, Run("テスト", 1000, 4000)), store.Copy);

    var earlyBody = new DictationSession(config);
    earlyBody.Apply(probeWake, store.Copy);
    earlyBody.Apply(Probe(4, "音声入力", 9000, 0, Run("音声入力", 1000, 6000)), store.Copy);
    var bareIgnored = earlyBody.IsAwaitingBody && !earlyBody.IsActive;
    earlyBody.Apply(Probe(5, "音声入力明日", 9000, 0, Run("音声入力", 1000, 6000), Run("明日", 6500, 8500)), store.Copy);

    var midWord = new DictationSession(config);
    midWord.Apply(Probe(6, "音声入", 6000, 2400, Run("音声", 1000, 4000), Run("入", 4000, 5000)), store.Copy);

    return waited
        && duplicate.IsActive && duplicate.PendingBody == new SampleRange(6000, 14000)
        && shorter.IsAwaitingBody && !shorter.IsActive
        && bareIgnored && earlyBody.PendingBody == new SampleRange(6500, 9000)
        && !midWord.IsAwaitingBody && !midWord.IsActive;
}

static bool DictationRuntimeOpensWaitFromProbe()
{
    var frames = new List<PcmFrame>();
    AddFrames(frames, 3, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 40, loud: false);
    (int Code, IReadOnlyList<RecognitionRequest> Requests, string Output) Run(int? earlyWakeMs, bool probeFails = false)
    {
        var recognizer = new ScriptedDictationRecognizer(request => probeFails && request.Extent == RecognitionExtent.Probe
            ? Task.FromException<RecognizedUtterance>(new InvalidOperationException("probe decode failed"))
            : Task.FromResult(Utterance(request, "wake")));
        // A large earlyWakeMs leaves only the silence gaps; the first gap (frame 16) carries 60 ms of tail silence.
        var runtime = new WindowsDictationRuntime(DictationRuntimeTestConfig() with { EarlyWakeMs = earlyWakeMs }, new FixturePcmCapture(frames, [16]), recognizer, new RecordingDictationHandoff(), dryRun: true);
        var code = RunWithCapturedConsole(runtime, TimeSpan.FromSeconds(5), out var output);
        return (code, recognizer.Requests, output);
    }

    var on = Run(10000);
    var off = Run(null);
    var failed = Run(10000, probeFails: true);
    return on.Code == 0
        && on.Requests.Select(request => $"{request.Extent}:{request.TailSilenceSamples}").SequenceEqual(["Probe:960", "ClosedUtterance:0"])
        && on.Output.Contains("dictation recognition: enqueued id=1 extent=Probe", StringComparison.Ordinal)
        && on.Output.Contains("dictation session: early-wake id=1 tail=60ms", StringComparison.Ordinal)
        && on.Output.Contains("dictation session: wake-only id=1", StringComparison.Ordinal)
        && !on.Output.Contains("body-start", StringComparison.Ordinal)
        && off.Code == 0
        && off.Requests.Select(request => request.Extent).SequenceEqual([RecognitionExtent.ClosedUtterance])
        && !off.Output.Contains("extent=Probe", StringComparison.Ordinal)
        && off.Output.Contains("dictation session: wake-only id=1", StringComparison.Ordinal)
        && failed.Code == 0
        && failed.Output.Contains("dictation recognition: probe failed id=1", StringComparison.Ordinal)
        && failed.Requests[^1].Extent == RecognitionExtent.ClosedUtterance
        && failed.Output.Contains($"dictation session: wake-only id={failed.Requests[^1].Id}", StringComparison.Ordinal);
}

static bool DictationRuntimeQueuesPauseProbeWhileGapProbeDecodes()
{
    var frames = new List<PcmFrame>();
    AddFrames(frames, 3, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 40, loud: false);
    RecognizedUtterance Heard(RecognitionRequest request) =>
        new(request.Id, request.Extent, request.Range, "音声", [Run("音声", request.Range.Start, request.Range.End, "おんせい")], TailSilenceSamples: request.TailSilenceSamples);
    var recognizer = new ScriptedDictationRecognizer(async request =>
    {
        if (request.TailSilenceSamples == 2 * Segmenter.FrameLength)
        {
            await Task.Delay(300);
        }

        return Heard(request);
    });
    var config = DictationRuntimeTestConfig() with { EarlyWakeMs = 10000, WakeWords = ["音声", "音声入力"] };
    var runtime = new WindowsDictationRuntime(config, new FixturePcmCapture(frames), recognizer, new RecordingDictationHandoff(), dryRun: true, wakeReading: word => word);
    var code = RunWithCapturedConsole(runtime, TimeSpan.FromSeconds(5), out var output);
    return code == 0
        && recognizer.Requests.Select(request => $"{request.Extent}:{request.TailSilenceSamples}").SequenceEqual(["Probe:960", "Probe:2400", "ClosedUtterance:0"])
        && output.Contains("dictation session: early-wake id=2 tail=150ms", StringComparison.Ordinal);
}

static bool CheckModePrintsEarlyVerdict()
{
    using var temp = RuntimeTemp();
    var frames = new List<PcmFrame>();
    AddFrames(frames, 3, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 12, loud: false);
    var wav = Path.Combine(temp.Dir, "early.wav");
    File.WriteAllBytes(wav, Pcm16Wav.Encode(frames.SelectMany(frame => frame.Samples).ToArray()));
    var recognizer = Recognizing("wake");
    using var output = new StringWriter();
    var code = CheckMode.RunAsync([wav], DictationRuntimeTestConfig() with { EarlyWakeMs = 10000 }, recognizer, output).GetAwaiter().GetResult();
    // The 60 ms gap probe fires at frame 16 (510 ms); the 150 ms gap is skipped once the utterance has its early verdict.
    return code == 0
        && recognizer.Requests.Select(request => request.Extent).SequenceEqual([RecognitionExtent.Probe, RecognitionExtent.ClosedUtterance])
        && System.Text.RegularExpressions.Regex.IsMatch(output.ToString(), $"^{System.Text.RegularExpressions.Regex.Escape(wav)}\\t\\[\"early-wake@510ms\\+stt\\d+\", \"wake\"\\]\\r?\\n$");
}

static bool DictationRuntimeLogsReadingWakeOnly()
{
    var frames = new List<PcmFrame>();
    AddFrames(frames, 3, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 40, loud: false);
    var recognizer = new ScriptedDictationRecognizer(request =>
    {
        var start = request.Range.Start;
        var quarter = request.Range.Length / 4;
        return Task.FromResult(new RecognizedUtterance(request.Id, request.Extent, request.Range, "温泉に入る",
            [Run("温泉", start, start + quarter, "おんせん"), Run("に", start + quarter, start + 2 * quarter, "に"), Run("入", start + 2 * quarter, start + 3 * quarter, "はい"), Run("る", start + 3 * quarter, request.Range.End, "る")]));
    });
    var config = DictationRuntimeTestConfig(startTimeoutMs: 300) with { WakeWords = ["音声に入る"] };
    var runtime = new WindowsDictationRuntime(config, new FixturePcmCapture(frames, [24]), recognizer, new RecordingDictationHandoff(), dryRun: true,
        wakeReading: word => word == "音声に入る" ? "おんせいにはいる" : null);
    var code = RunWithCapturedConsole(runtime, TimeSpan.FromSeconds(5), out var output);
    return code == 0
        && output.Contains("dictation session: wake-only", StringComparison.Ordinal)
        && output.Contains(" via=reading d=1 wake=\"おんせいにはいる\"", StringComparison.Ordinal);
}

static bool DictationStandaloneStopTrimsAtAbsoluteStart()
{
    var config = DictationConfig();
    var session = StartedSession(config, out var store);
    var audio = session.Apply(Recognized(2, RecognitionExtent.ClosedUtterance, 19000, 27000, "入力ストップ", false, Run("入力", 21000, 23000), Run("ストップ", 23000, 26000)), store.Copy);
    return audio is not null
        && audio.Range == new SampleRange(10000, 21000)
        && audio.Samples.Length == 11000
        && audio.Samples[0] == 10000
        && audio.Samples[^1] == 20999;
}

static bool DedicatedTailStopTrimsGarbledTailAndHonorsTheFloor()
{
    var stops = new[] { "入力ストップ", "おわり" };
    var floor = DictationBoundaries.StopGrammarMinConfidence;
    const long sourceStart = 19000;
    const long sourceEnd = 30000;
    var garbled = WithTail(
        Recognized(2, RecognitionExtent.ClosedUtterance, sourceStart, sourceEnd, "まとめます有力紙TAP", false,
            Run("まとめ", 19000, 21000),
            Run("ます", 21000, 23000),
            Run("有力", 23000, 25500),
            Run("紙TAP", 25500, 28000)),
        true, floor, "入力ストップ。", 24000, 27000);
    var accepted = DictationBoundaries.TryDedicatedTailStop(garbled, stops, true);
    var absent = Recognized(3, RecognitionExtent.ClosedUtterance, sourceStart, sourceEnd, "まとめます", false, Run("まとめます", 19000, 23000));

    return floor == 0.25
        && accepted is { Range: var range, BodyText: "まとめます", Confidence: var confidence, Word: "入力ストップ。" }
        && range == new SampleRange(24000, 27000)
        && confidence == floor
        && accepted.BodyLexemes.Length == 2
        && DictationBoundaries.TryDedicatedTailStop(garbled with { TailStopConfidence = floor - 0.01 }, stops, true) is null
        && DictationBoundaries.TryDedicatedTailStop(garbled with { TailStopConfidence = null }, stops, true) is null
        && DictationBoundaries.TryDedicatedTailStop(garbled, stops, false) is null
        && DictationBoundaries.TryDedicatedTailStop(absent, stops, true) is null
        && DictationBoundaries.TryDedicatedTailStop(garbled with { TailStop = false }, stops, true) is null
        && DictationBoundaries.TryDedicatedTailStop(garbled with { TailStopStart = null, TailStopEnd = null }, stops, true) is null
        && DictationBoundaries.TryDedicatedTailStop(garbled with { Extent = RecognitionExtent.PrefixHead }, stops, true) is null
        && DictationBoundaries.TryDedicatedTailStop(garbled with { Extent = RecognitionExtent.Probe }, stops, true) is null
        && DictationBoundaries.TryDedicatedTailStop(garbled with { TailStopWord = "おしまい" }, stops, true) is null
        && DictationBoundaries.TryDedicatedTailStop(garbled with { TailStopEnd = sourceEnd + 1 }, stops, true) is null;
}

// Geometries from the exe over brown noise (w3-noise-stop-brown): stop audio 49919..67519, body heard to 34560.
static bool DedicatedTailStopInWindowNeedsTheStopToRunThroughAndQuietAfter()
{
    var stops = new[] { "入力ストップ" };
    var cutMidStop = WithTail(
        Recognized(2, RecognitionExtent.PrefixHead, 960, 56640, "音声入力今日は", true, Run("音声入力", 4960, 19040), Run("今日は", 19040, 34560)),
        true, 0.89, "入力ストップ", 30080, 47840);
    var afterStop = WithTail(
        Recognized(5, RecognitionExtent.PrefixHead, 41600, 105600, "スタッフ", false, Run("スタッフ", 56640, 66080)),
        true, 0.63, "入力ストップ", 57280, 66080);
    var accepted = DictationBoundaries.TryDedicatedTailStop(afterStop, stops, true);
    return DictationBoundaries.TryDedicatedTailStop(cutMidStop, stops, true) is null
        && accepted is { Range: var range, BodyText: "" }
        && range == new SampleRange(57280, 66080)
        && DictationBoundaries.TryDedicatedTailStop(afterStop with { Source = new SampleRange(41600, 72960) }, stops, true) is null
        && DictationBoundaries.TryDedicatedTailStop(afterStop with { Lexemes = [Run("スタッフ", 56640, 66080), Run("です", 70000, 99000)] }, stops, true) is null;
}

static bool DedicatedTailStopFinishesTheBodyOnlyWhenEnabled()
{
    var enabled = DictationConfig() with { Dictation = DictationConfig().Dictation! with { DedicatedStopRecognizer = true } };
    var tail = WithTail(
        Recognized(2, RecognitionExtent.ClosedUtterance, 19000, 30000, "本文有力紙TAP", false,
            Run("本文", 19000, 22000),
            Run("有力", 22000, 25000),
            Run("紙TAP", 25000, 28000)),
        true, 0.88, "入力ストップ", 24000, 27000);
    var session = StartedSession(enabled, out var store);
    var audio = session.Apply(tail, store.Copy);
    var enabledOk = audio is not null
        && audio.Reason == FinishReason.StandaloneStop
        && audio.Range == new SampleRange(10000, 24000)
        && audio.Samples.Length == 14000
        && audio.Samples[0] == 10000
        && audio.Samples[^1] == 23999
        && session.IsTerminal;

    var disabled = StartedSession(DictationConfig(), out var disabledStore);
    var disabledOk = disabled.Apply(tail, disabledStore.Copy) is null
        && disabled.PendingBody == new SampleRange(10000, 30000);

    var low = StartedSession(enabled, out var lowStore);
    var lowOk = low.Apply(tail with { TailStopConfidence = DictationBoundaries.StopGrammarMinConfidence - 0.01 }, lowStore.Copy) is null
        && low.IsActive
        && low.PendingBody == new SampleRange(10000, 30000);

    var both = StartedSession(enabled, out var bothStore);
    var bothAudio = both.Apply(WithTail(
        Recognized(3, RecognitionExtent.ClosedUtterance, 19000, 30000, "入力ストップ", false,
            Run("入力", 21000, 23000),
            Run("ストップ", 23000, 26000)),
        true, 0.9, "入力ストップ", 25000, 27000), bothStore.Copy);
    var standaloneWins = bothAudio is { Reason: FinishReason.StandaloneStop, Range: var bothRange }
        && bothRange == new SampleRange(10000, 21000);

    var early = StartedSession(enabled, out var earlyStore);
    var earlyOk = early.Apply(WithTail(
        Recognized(9, RecognitionExtent.ClosedUtterance, 0, 18000, "前文", false, Run("前文", 0, 9000)),
        true, 0.9, "入力ストップ", 9000, 14000), earlyStore.Copy) is null
        && early.IsActive
        && !early.IsTerminal
        && early.PendingBody == new SampleRange(10000, 20000);

    var breathStore = StoreWithRamp(0, 40000);
    var breath = new DictationSession(enabled);
    var breathAudio = breath.Apply(WithTail(
        Recognized(4, RecognitionExtent.ClosedUtterance, 0, 30000, "音声入力本文有力", false,
            Run("音声", 0, 4000),
            Run("入力", 4000, 10000),
            Run("本文", 10000, 18000),
            Run("有力", 18000, 26000)),
        true, 0.88, "入力ストップ", 22000, 28000), breathStore.Copy);
    var kept = DictationBoundaries.TryDedicatedTailStop(WithTail(
        Recognized(4, RecognitionExtent.ClosedUtterance, 0, 30000, "音声入力本文有力", false,
            Run("音声", 0, 4000),
            Run("入力", 4000, 10000),
            Run("本文", 10000, 18000),
            Run("有力", 18000, 26000)),
        true, 0.88, "入力ストップ", 22000, 28000), enabled.StopWords ?? [], true);
    var breathOk = breathAudio is { Reason: FinishReason.StandaloneStop, Range: var breathRange }
        && breathRange == new SampleRange(10000, 22000)
        && breathAudio.Samples[0] == 10000
        && breathAudio.Samples[^1] == 21999
        && kept is { BodyText: "音声入力本文" };

    var empty = new DictationSession(enabled);
    var emptyAudio = empty.Apply(WithTail(
        Recognized(8, RecognitionExtent.ClosedUtterance, 0, 16000, "音声入力です", false,
            Run("音声", 0, 4000),
            Run("入力", 4000, 10000),
            Run("です", 10000, 14000)),
        true, 0.9, "入力ストップ", 10000, 14000), breathStore.Copy);
    var emptyOk = emptyAudio is null
        && empty.IsTerminal
        && empty.Events.Last().Reason == FinishReason.Empty;

    return enabledOk && disabledOk && lowOk && standaloneWins && earlyOk && breathOk && emptyOk;
}

static bool DictationPrefixHeadStopIsRetained()
{
    var config = DictationConfig();
    var session = StartedSession(config, out var store);
    var audio = session.Apply(Recognized(2, RecognitionExtent.PrefixHead, 19000, 27000, "入力ストップ", false, Run("入力", 21000, 23000), Run("ストップ", 23000, 26000)), store.Copy);
    return audio is null && session.PendingBody == new SampleRange(10000, 27000);
}

// Mac ce14722: room noise above the threshold keeps one utterance open past the cap, so no closed utterance or tail arrives.
// The newest seconds come as PrefixHead windows; a stop word followed by 0.5 s with no recognized word ends the body.
static bool WindowStopEndsBodyUnderSteadyNoise()
{
    var config = DictationConfig();
    LexicalRun[] runs = [Run("晴れです", 20000, 28000), Run("入力", 30000, 33000), Run("ストップ", 33000, 38000)];
    var early = StartedSession(config, out var earlyStore);
    var stillTalking = early.Apply(Recognized(2, RecognitionExtent.PrefixHead, 20000, 44000, "晴れです入力ストップ", false, runs), earlyStore.Copy);
    var session = StartedSession(config, out var store);
    var audio = session.Apply(Recognized(3, RecognitionExtent.PrefixHead, 20000, 48000, "晴れです入力ストップ", false, runs), store.Copy);
    return stillTalking is null && early.IsActive
        && audio is { Reason: FinishReason.StandaloneStop } && audio.Range == new SampleRange(10000, 30000);
}

// The recognizer stretches a window's first word back over the unrecognized sound before it. Cutting at the window start
// would drop the end of the sentence said there, so the stop starts where its second word does, less one word's worth.
static bool WindowStopAtHeadKeepsPreviousSentence()
{
    var session = StartedSession(DictationConfig(), out var store);
    var audio = session.Apply(Recognized(2, RecognitionExtent.PrefixHead, 24000, 48000, "入力ストップ", false, Run("入力", 24000, 30000), Run("ストップ", 30000, 34000)), store.Copy);
    return audio is { Reason: FinishReason.StandaloneStop } && audio.Range == new SampleRange(10000, 28000);
}

static bool WindowStopIgnoresNegatives()
{
    var config = DictationConfig();
    var negatives = new[] { "スタッフ", "スタート", "ストップしないで", "ストック", "スポット", "すっぽり", "ちょっと", "ストレッチ", "スタンプ", "トップ", "入力した", "入力して", "はい", "うん", "ありがとう", "そうですね", "今日は晴れです", "ストーブ", "スリップ", "ステップ" };
    var stopRuns = new[] { Run("入力", 30000, 33000), Run("ストップ", 33000, 38000) };
    var windows = negatives.SelectMany(phrase => new[]
        {
            Recognized(2, RecognitionExtent.PrefixHead, 20000, 48000, phrase, false, Run(phrase, 20000, 36000)),
            Recognized(2, RecognitionExtent.PrefixHead, 20000, 48000, "今日は" + phrase, false, Run("今日は", 20000, 26000), Run(phrase, 30000, 36000))
        })
        .Append(Recognized(2, RecognitionExtent.PrefixHead, 20000, 48000, "今日は入力ストップです", false, Run("今日は", 20000, 26000), Run("入力", 26000, 28000), Run("ストップ", 28000, 32000), Run("です", 32000, 36000)))
        .Append(Recognized(2, RecognitionExtent.PrefixHead, 20000, 48000, "入力ストップ", true, stopRuns))
        .Append(Recognized(2, RecognitionExtent.PrefixHead, 20000, 48000, "入力ストップ", false, stopRuns) with { FromStopGrammar = true, Confidence = 0.1 });
    return windows.All(window =>
    {
        var session = StartedSession(config, out var store);
        return session.Apply(window, store.Copy) is null && session.IsActive;
    });
}

static bool DictationEmbeddedStopIsRetained()
{
    var config = DictationConfig();
    var session = StartedSession(config, out var store);
    var audio = session.Apply(Recognized(2, RecognitionExtent.ClosedUtterance, 21000, 30000, "入力ストップではありません", false, Run("入力", 21000, 23000), Run("ストップ", 23000, 26000), Run("ではありません", 26000, 30000)), store.Copy);
    return audio is null && session.PendingBody == new SampleRange(10000, 30000);
}

static bool DictationRejectedStopIsRetained()
{
    var config = DictationConfig();
    var session = StartedSession(config, out var store);
    var audio = session.Apply(Recognized(2, RecognitionExtent.ClosedUtterance, 21000, 26000, "入力ストップ", true, Run("入力", 21000, 23000), Run("ストップ", 23000, 26000)), store.Copy);
    return audio is null && session.PendingBody == new SampleRange(10000, 26000);
}

static bool DictationFinishAndCancelSemantics()
{
    var config = DictationConfig();
    var session = StartedSession(config, out var store);
    var finished = session.Finish(FinishReason.Silence, store.Copy);
    var cancelled = new DictationSession(config);
    cancelled.Cancel();
    return finished is not null
        && finished.Range == new SampleRange(10000, 20000)
        && cancelled.Events.Single().Reason == FinishReason.CancelCommand;
}

static bool DictationTerminalReasonsAreObservable()
{
    var config = DictationConfig();
    var silence = StartedSession(config, out var silenceStore);
    _ = silence.Finish(FinishReason.Silence, silenceStore.Copy);

    var finish = StartedSession(config, out var finishStore);
    _ = finish.Finish(FinishReason.FinishCommand, finishStore.Copy);

    var timeout = new DictationSession(config);
    var timeoutStore = StoreWithRamp(0, 12000);
    timeout.Apply(Recognized(1, RecognitionExtent.ClosedUtterance, 0, 10000, "音声入力", false, Run("音声", 0, 4000), Run("入力", 4000, 10000)), timeoutStore.Copy);
    _ = timeout.AdvanceTo(60000, timeoutStore.Copy);

    var maxConfig = config with { Dictation = config.Dictation! with { MaxSeconds = 0.5 } };
    var max = StartedSession(maxConfig, out var maxStore);
    _ = max.AdvanceTo(18000, maxStore.Copy);

    return silence.Events.Last().Reason == FinishReason.Silence
        && finish.Events.Last().Reason == FinishReason.FinishCommand
        && timeout.Events.Single().Reason == FinishReason.StartTimeout
        && max.Events.Last().Reason == FinishReason.MaximumDuration
        && max.Events.Last().Range == new SampleRange(10000, 18000);
}

static bool DictationRuntimeKeepsBodyWhileRecognitionIsDelayed()
{
    var config = DictationConfig() with
    {
        HangoverMs = 300,
        PrerollMs = 90,
        MinSpeechMs = 300,
        VadMinRMS = 0.005f,
        Dictation = DictationConfig().Dictation! with { EndSilenceMs = 5000, MaxSeconds = 10 }
    };
    var frames = TwoUtteranceFrames();
    var recognizer = new ScriptedDictationRecognizer(async request =>
    {
        await Task.Delay(150);
        if (request.Id == 1)
        {
            var bodyStart = request.Range.Start + Segmenter.FrameLength * 4;
            return new RecognizedUtterance(
                request.Id,
                request.Extent,
                request.Range,
                "音声入力本文",
                ImmutableArray.Create(
                    Run("音声", request.Range.Start, request.Range.Start + Segmenter.FrameLength),
                    Run("入力", request.Range.Start + Segmenter.FrameLength, request.Range.Start + Segmenter.FrameLength * 2),
                    Run("本文", bodyStart, request.Range.End)));
        }

        return new RecognizedUtterance(
            request.Id,
            request.Extent,
            request.Range,
            "入力ストップ",
            ImmutableArray.Create(
                Run("入力", request.Range.Start + Segmenter.FrameLength, request.Range.Start + Segmenter.FrameLength * 2),
                Run("ストップ", request.Range.Start + Segmenter.FrameLength * 2, request.Range.Start + Segmenter.FrameLength * 3)));
    });
    var handoff = new RecordingDictationHandoff();
    var runtime = new WindowsDictationRuntime(config, new FixturePcmCapture(frames, delayAfterFrame: 24), recognizer, handoff, dryRun: true);

    var code = RunWithTimeout(runtime, TimeSpan.FromSeconds(5));
    var audio = handoff.Submissions.SingleOrDefault();
    var firstStopRequest = recognizer.Requests.Single(request => request.Id == 2);
    var expectedStart = recognizer.Requests.Single(request => request.Id == 1).Range.Start + Segmenter.FrameLength * 4;
    var expectedEnd = firstStopRequest.Range.Start + Segmenter.FrameLength;
    return code == 0
        && audio is not null
        && audio.Range == new SampleRange(expectedStart, expectedEnd)
        && audio.Samples.Length == expectedEnd - expectedStart
        && recognizer.Requests.Count == 2;
}

static bool DictationRuntimeKeepsSecondBodyBeforeDelayedStop()
{
    var config = DictationConfig() with
    {
        HangoverMs = 300,
        PrerollMs = 90,
        MinSpeechMs = 300,
        VadMinRMS = 0.005f,
        Dictation = DictationConfig().Dictation! with { EndSilenceMs = 5000, MaxSeconds = 10 }
    };
    var recognizer = new ScriptedDictationRecognizer(async request =>
    {
        await Task.Delay(request.Id == 1 ? 250 : 20);
        return request.Id switch
        {
            1 => new RecognizedUtterance(
                request.Id,
                request.Extent,
                request.Range,
                "音声入力本文A",
                ImmutableArray.Create(
                    Run("音声", request.Range.Start, request.Range.Start + Segmenter.FrameLength),
                    Run("入力", request.Range.Start + Segmenter.FrameLength, request.Range.Start + Segmenter.FrameLength * 2),
                    Run("本文A", request.Range.Start + Segmenter.FrameLength * 4, request.Range.End))),
            2 => new RecognizedUtterance(
                request.Id,
                request.Extent,
                request.Range,
                "本文B",
                ImmutableArray.Create(Run("本文B", request.Range.Start + Segmenter.FrameLength, request.Range.End))),
            _ => new RecognizedUtterance(
                request.Id,
                request.Extent,
                request.Range,
                "入力ストップ",
                ImmutableArray.Create(
                    Run("入力", request.Range.Start + Segmenter.FrameLength, request.Range.Start + Segmenter.FrameLength * 2),
                    Run("ストップ", request.Range.Start + Segmenter.FrameLength * 2, request.Range.Start + Segmenter.FrameLength * 3)))
        };
    });
    var handoff = new RecordingDictationHandoff();
    var runtime = new WindowsDictationRuntime(config, new FixturePcmCapture(ThreeUtteranceFrames()), recognizer, handoff, dryRun: true);
    var code = RunWithTimeout(runtime, TimeSpan.FromSeconds(5));
    var audio = handoff.Submissions.SingleOrDefault();
    var bodyStart = recognizer.Requests[0].Range.Start + Segmenter.FrameLength * 4;
    var stopStart = recognizer.Requests[2].Range.Start + Segmenter.FrameLength;
    return code == 0
        && audio is not null
        && audio.Range == new SampleRange(bodyStart, stopStart)
        && audio.Samples.Length == stopStart - bodyStart
        && recognizer.Requests.Count == 3;
}

static bool DictationRuntimeStartTimeoutResetsForNextSession()
{
    var config = DictationConfig() with
    {
        HangoverMs = 300,
        PrerollMs = 90,
        MinSpeechMs = 300,
        VadMinRMS = 0.005f,
        Dictation = DictationConfig().Dictation! with { StartTimeoutMs = 300, EndSilenceMs = 1200, MaxSeconds = 10 }
    };
    var recognizer = new ScriptedDictationRecognizer(request => Task.FromResult(request.Id switch
    {
        1 => new RecognizedUtterance(
            request.Id,
            request.Extent,
            request.Range,
            "音声入力",
            ImmutableArray.Create(
                Run("音声", request.Range.Start, request.Range.Start + Segmenter.FrameLength),
                Run("入力", request.Range.Start + Segmenter.FrameLength, request.Range.End))),
        2 => new RecognizedUtterance(
            request.Id,
            request.Extent,
            request.Range,
            "音声入力本文",
            ImmutableArray.Create(
                Run("音声", request.Range.Start, request.Range.Start + Segmenter.FrameLength),
                Run("入力", request.Range.Start + Segmenter.FrameLength, request.Range.Start + Segmenter.FrameLength * 2),
                Run("本文", request.Range.Start + Segmenter.FrameLength * 3, request.Range.End))),
        _ => new RecognizedUtterance(
            request.Id,
            request.Extent,
            request.Range,
            "入力ストップ",
            ImmutableArray.Create(
                Run("入力", request.Range.Start + Segmenter.FrameLength, request.Range.Start + Segmenter.FrameLength * 2),
                Run("ストップ", request.Range.Start + Segmenter.FrameLength * 2, request.Range.Start + Segmenter.FrameLength * 3)))
    }));
    var handoff = new RecordingDictationHandoff();
    var frames = new List<PcmFrame>();
    AddFrames(frames, 3, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 22, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 12, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 12, loud: false);
    var runtime = new WindowsDictationRuntime(config, new FixturePcmCapture(frames, delayAfterFrame: 24), recognizer, handoff, dryRun: true);
    return RunWithTimeout(runtime, TimeSpan.FromSeconds(5)) == 0
        && handoff.Submissions.Count == 1
        && recognizer.Requests.Count == 3;
}

static bool DictationRuntimeMaxUsesLiveSpeechWhileRecognitionIsDelayed()
{
    var config = DictationConfig() with
    {
        HangoverMs = 300,
        PrerollMs = 90,
        MinSpeechMs = 300,
        VadMinRMS = 0.005f,
        Dictation = DictationConfig().Dictation! with { EndSilenceMs = 5000, MaxSeconds = 0.6 }
    };
    var frames = new List<PcmFrame>();
    AddFrames(frames, 3, loud: false);
    AddFrames(frames, 50, loud: true);
    AddFrames(frames, 12, loud: false);
    var recognizer = new ScriptedDictationRecognizer(async request =>
    {
        await Task.Delay(250);
        var bodyStart = request.Range.Start + Segmenter.FrameLength * 4;
        return new RecognizedUtterance(
            request.Id,
            request.Extent,
            request.Range,
            "音声入力長い本文",
            ImmutableArray.Create(
                Run("音声", request.Range.Start, request.Range.Start + Segmenter.FrameLength),
                Run("入力", request.Range.Start + Segmenter.FrameLength, request.Range.Start + Segmenter.FrameLength * 2),
                Run("長い本文", bodyStart, request.Range.End)));
    });
    var handoff = new RecordingDictationHandoff();
    var runtime = new WindowsDictationRuntime(config, new FixturePcmCapture(frames), recognizer, handoff, dryRun: true);
    var code = RunWithTimeout(runtime, TimeSpan.FromSeconds(5));
    var audio = handoff.Submissions.SingleOrDefault();
    var expectedStart = recognizer.Requests.Single().Range.Start + Segmenter.FrameLength * 4;
    var expectedEnd = expectedStart + (long)Math.Round(0.6 * Segmenter.Rate, MidpointRounding.AwayFromZero);
    return code == 0
        && audio is not null
        && audio.Range == new SampleRange(expectedStart, expectedEnd)
        && audio.Samples.Length == expectedEnd - expectedStart;
}

static bool DictationRuntimeStopAfterLoneWakeCancelsEmptySession()
{
    var config = DictationRuntimeTestConfig(startTimeoutMs: 3000, endSilenceMs: 5000, maxSeconds: 10);
    var recognizer = new ScriptedDictationRecognizer(request => Task.FromResult(request.Id == 1
        ? new RecognizedUtterance(
            request.Id,
            request.Extent,
            request.Range,
            "音声入力",
            ImmutableArray.Create(
                Run("音声", request.Range.Start, request.Range.Start + Segmenter.FrameLength),
                Run("入力", request.Range.Start + Segmenter.FrameLength, request.Range.End)))
        : new RecognizedUtterance(
            request.Id,
            request.Extent,
            request.Range,
            "入力ストップ",
            ImmutableArray.Create(
                Run("入力", request.Range.Start + Segmenter.FrameLength, request.Range.Start + Segmenter.FrameLength * 2),
                Run("ストップ", request.Range.Start + Segmenter.FrameLength * 2, request.Range.Start + Segmenter.FrameLength * 3)))));
    var handoff = new RecordingDictationHandoff();
    var runtime = new WindowsDictationRuntime(config, new FixturePcmCapture(TwoUtteranceFrames()), recognizer, handoff, dryRun: true);
    return RunWithTimeout(runtime, TimeSpan.FromSeconds(5)) == 0
        && handoff.Submissions.Count == 0
        && recognizer.Requests.Count == 2;
}

static bool DictationRuntimeBodyBeforeTimeoutWaitsForDelayedRecognition()
{
    var config = DictationRuntimeTestConfig(startTimeoutMs: 1200, endSilenceMs: 5000, maxSeconds: 10);
    var frames = new List<PcmFrame>();
    AddFrames(frames, 20, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 20, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 12, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 12, loud: false);
    var recognizer = new ScriptedDictationRecognizer(async request =>
    {
        if (request.Id is 1 or 2)
        {
            await Task.Delay(500);
        }

        return request.Id switch
        {
            1 => new RecognizedUtterance(
                request.Id,
                request.Extent,
                request.Range,
                "音声入力",
                ImmutableArray.Create(Run("音声入力", request.Range.Start, request.Range.End))),
            2 => new RecognizedUtterance(
                request.Id,
                request.Extent,
                request.Range,
                "本文",
                ImmutableArray.Create(Run("本文", request.Range.Start + Segmenter.FrameLength, request.Range.End))),
            _ => new RecognizedUtterance(
                request.Id,
                request.Extent,
                request.Range,
                "入力ストップ",
                ImmutableArray.Create(Run("入力ストップ", request.Range.Start + Segmenter.FrameLength, request.Range.Start + Segmenter.FrameLength * 3)))
        };
    });
    var handoff = new RecordingDictationHandoff();
    var runtime = new WindowsDictationRuntime(config, new FixturePcmCapture(frames), recognizer, handoff, dryRun: true);
    var code = RunWithTimeout(runtime, TimeSpan.FromSeconds(5));
    if (code != 0 || handoff.Submissions.Count != 1 || recognizer.Requests.Count != 3)
    {
        Console.Error.WriteLine($"body-before-timeout detail: code={code} submissions={handoff.Submissions.Count} requests={recognizer.Requests.Count}");
        foreach (var request in recognizer.Requests)
        {
            Console.Error.WriteLine($"request {request.Id}: {request.Extent} {request.Range.Start}..{request.Range.End}");
        }
    }

    return code == 0
        && handoff.Submissions.Count == 1
        && recognizer.Requests.Count == 3;
}

static bool DictationRuntimeRecoversAfterLongNonwakeAudio()
{
    var config = DictationRuntimeTestConfig(startTimeoutMs: 3000, endSilenceMs: 5000, maxSeconds: 0.5);
    var frames = new List<PcmFrame>();
    AddFrames(frames, 80, loud: true);
    AddFrames(frames, 14, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 12, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 12, loud: false);
    var recognizer = new ScriptedDictationRecognizer(request => Task.FromResult(request.Range.End <= 94 * Segmenter.FrameLength
        ? new RecognizedUtterance(request.Id, request.Extent, request.Range, "雑談", ImmutableArray.Create(Run("雑談", request.Range.Start, request.Range.End)))
        : request.Range.End <= 118 * Segmenter.FrameLength
            ? new RecognizedUtterance(
                request.Id,
                request.Extent,
                request.Range,
                "音声入力本文",
                ImmutableArray.Create(
                    Run("音声", request.Range.Start, request.Range.Start + Segmenter.FrameLength),
                    Run("入力", request.Range.Start + Segmenter.FrameLength, request.Range.Start + Segmenter.FrameLength * 2),
                    Run("本文", request.Range.Start + Segmenter.FrameLength * 3, request.Range.End)))
            : new RecognizedUtterance(
                request.Id,
                request.Extent,
                request.Range,
                "入力ストップ",
                ImmutableArray.Create(Run("入力ストップ", request.Range.Start + Segmenter.FrameLength, request.Range.Start + Segmenter.FrameLength * 3)))));
    var handoff = new RecordingDictationHandoff();
    var runtime = new WindowsDictationRuntime(config, new FixturePcmCapture(frames), recognizer, handoff, dryRun: true);
    return RunWithTimeout(runtime, TimeSpan.FromSeconds(5)) == 0
        && handoff.Submissions.Count == 1
        && recognizer.Requests.Count >= 3
        && handoff.Submissions[0].Range.Start >= 94 * Segmenter.FrameLength
        && handoff.Submissions[0].Range.End <= 118 * Segmenter.FrameLength;
}

static bool DictationRuntimeWaitsForOpenStopUtteranceBeforeSilence()
{
    var config = DictationRuntimeTestConfig(startTimeoutMs: 3000, endSilenceMs: 1200, maxSeconds: 10);
    var frames = new List<PcmFrame>();
    AddFrames(frames, 3, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 30, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 50, loud: false);
    var recognizer = new ScriptedDictationRecognizer(async request =>
    {
        if (request.Id == 2)
        {
            await Task.Delay(250);
        }

        return request.Id == 1
            ? new RecognizedUtterance(
                request.Id,
                request.Extent,
                request.Range,
                "音声入力本文",
                ImmutableArray.Create(
                    Run("音声", request.Range.Start, request.Range.Start + Segmenter.FrameLength),
                    Run("入力", request.Range.Start + Segmenter.FrameLength, request.Range.Start + Segmenter.FrameLength * 2),
                    Run("本文", request.Range.Start + Segmenter.FrameLength * 4, request.Range.End)))
            : new RecognizedUtterance(
                request.Id,
                request.Extent,
                request.Range,
                "入力ストップ",
                ImmutableArray.Create(Run("入力ストップ", request.Range.Start + Segmenter.FrameLength, request.Range.Start + Segmenter.FrameLength * 3)));
    });
    var handoff = new RecordingDictationHandoff();
    var runtime = new WindowsDictationRuntime(config, new FixturePcmCapture(frames), recognizer, handoff, dryRun: true);
    var code = RunWithTimeout(runtime, TimeSpan.FromSeconds(5));
    var audio = handoff.Submissions.SingleOrDefault();
    var expectedStart = recognizer.Requests[0].Range.Start + Segmenter.FrameLength * 4;
    var expectedStopStart = recognizer.Requests[1].Range.Start + Segmenter.FrameLength;
    return code == 0
        && audio is not null
        && audio.Reason == FinishReason.StandaloneStop
        && audio.Range == new SampleRange(expectedStart, expectedStopStart)
        && audio.Samples.Length == expectedStopStart - expectedStart
        && recognizer.Requests.Count == 2;
}

static bool DictationRuntimeFinishesOnDedicatedTailStop()
{
    var config = DictationRuntimeTestConfig(startTimeoutMs: 3000, endSilenceMs: 1200, maxSeconds: 10) with
    {
        Dictation = DictationRuntimeTestConfig().Dictation! with { DedicatedStopRecognizer = true, EndSilenceMs = 1200, StartTimeoutMs = 3000, MaxSeconds = 10 }
    };
    var frames = new List<PcmFrame>();
    AddFrames(frames, 3, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 30, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 50, loud: false);
    long tailStart = -1;
    long tailEnd = -1;
    var recognizer = new ScriptedDictationRecognizer(request =>
    {
        if (request.Id == 1)
        {
            return Task.FromResult(new RecognizedUtterance(
                request.Id,
                request.Extent,
                request.Range,
                "音声入力本文",
                ImmutableArray.Create(
                    Run("音声", request.Range.Start, request.Range.Start + Segmenter.FrameLength),
                    Run("入力", request.Range.Start + Segmenter.FrameLength, request.Range.Start + Segmenter.FrameLength * 2),
                    Run("本文", request.Range.Start + Segmenter.FrameLength * 4, request.Range.End))));
        }

        var start = request.Range.Start;
        var frame = Segmenter.FrameLength;
        tailStart = start + 6 * frame;
        tailEnd = start + 9 * frame;
        return Task.FromResult(new RecognizedUtterance(
            request.Id,
            request.Extent,
            request.Range,
            "続きです有力紙TAP",
            ImmutableArray.Create(
                Run("続き", start, start + 2 * frame),
                Run("です", start + 2 * frame, start + 4 * frame),
                Run("有力", start + 4 * frame, start + 7 * frame),
                Run("紙TAP", start + 7 * frame, start + 10 * frame)),
            TailStop: true,
            TailStopConfidence: 0.88,
            TailStopWord: "入力ストップ",
            TailStopStart: tailStart,
            TailStopEnd: tailEnd));
    });
    var handoff = new RecordingDictationHandoff();
    var runtime = new WindowsDictationRuntime(config, new FixturePcmCapture(frames), recognizer, handoff, dryRun: true);
    var code = RunWithCapturedConsole(runtime, TimeSpan.FromSeconds(5), out var output);
    var audio = handoff.Submissions.SingleOrDefault();
    var expectedStart = recognizer.Requests[0].Range.Start + Segmenter.FrameLength * 4;
    var stopLine = output.Split('\n').SingleOrDefault(line => line.Contains("dictation session: standalone-stop", StringComparison.Ordinal)) ?? "";
    return code == 0
        && recognizer.Requests.Count == 2
        && tailEnd <= recognizer.Requests[1].Range.End
        && audio is { Reason: FinishReason.StandaloneStop }
        && audio.Range == new SampleRange(expectedStart, tailStart)
        && audio.Samples.Length == tailStart - expectedStart
        && stopLine.Contains("tailStop=True", StringComparison.Ordinal)
        && stopLine.Contains("tailConf=0.88", StringComparison.Ordinal)
        && stopLine.Contains($"tailRange={tailStart}..{tailEnd}", StringComparison.Ordinal)
        && stopLine.Contains($"trimExcluded={tailStart}..{tailEnd}", StringComparison.Ordinal)
        && !stopLine.Contains("有力", StringComparison.Ordinal)
        && !stopLine.Contains("紙TAP", StringComparison.Ordinal)
        && !stopLine.Contains("続き", StringComparison.Ordinal)
        && !stopLine.Contains("入力ストップ", StringComparison.Ordinal)
        && output.Contains($"tailStop=True tailConf=0.88 tailRange={tailStart}..{tailEnd}", StringComparison.Ordinal)
        && output.Contains("tailStop=False tailConf=- tailRange=-", StringComparison.Ordinal)
        && !output.Contains("tailStopWord", StringComparison.Ordinal)
        && DictationDiagnosticsArePrivate(output);
}

static bool DictationRuntimeOneBreathTailStopKeepsForegroundWindow()
{
    var config = DictationRuntimeTestConfig(endSilenceMs: 1200) with
    {
        Dictation = DictationRuntimeTestConfig().Dictation! with { DedicatedStopRecognizer = true }
    };
    var frames = new List<PcmFrame>();
    AddFrames(frames, 3, loud: false);
    AddFrames(frames, 20, loud: true);
    AddFrames(frames, 40, loud: false);
    long tailStart = -1;
    var recognizer = new ScriptedDictationRecognizer(request =>
    {
        var start = request.Range.Start;
        var frame = Segmenter.FrameLength;
        tailStart = start + 7 * frame;
        return Task.FromResult(new RecognizedUtterance(
            request.Id,
            request.Extent,
            request.Range,
            "音声入力本文有力",
            ImmutableArray.Create(
                Run("音声", start, start + frame),
                Run("入力", start + frame, start + 2 * frame),
                Run("本文", start + 4 * frame, start + 6 * frame),
                Run("有力", start + 6 * frame, start + 8 * frame)),
            TailStop: true,
            TailStopConfidence: 0.88,
            TailStopWord: "入力ストップ",
            TailStopStart: tailStart,
            TailStopEnd: start + 9 * frame));
    });
    var handoff = new RecordingDictationHandoff();
    var runtime = new WindowsDictationRuntime(config, new FixturePcmCapture(frames), recognizer, handoff, dryRun: true, foregroundWindow: () => 0x55);
    var code = RunWithTimeout(runtime, TimeSpan.FromSeconds(5));
    var audio = handoff.Submissions.SingleOrDefault();
    var request = recognizer.Requests.Single();
    var expectedStart = request.Range.Start + Segmenter.FrameLength * 4;
    return code == 0
        && audio is { Reason: FinishReason.StandaloneStop, Target: 0x55 }
        && audio.Range == new SampleRange(expectedStart, tailStart)
        && audio.Samples.Length == tailStart - expectedStart;
}

static bool DictationRuntimeIgnoresLateStopAfterSilenceFinish()
{
    var config = DictationRuntimeTestConfig(startTimeoutMs: 3000, endSilenceMs: 1200, maxSeconds: 10);
    var beforeLateStop = new List<PcmFrame>();
    AddFrames(beforeLateStop, 3, loud: false);
    AddFrames(beforeLateStop, 12, loud: true);
    AddFrames(beforeLateStop, 60, loud: false);
    var lateStop = new List<PcmFrame>(beforeLateStop);
    AddFrames(lateStop, 12, loud: true);
    AddFrames(lateStop, 30, loud: false);
    lateStop = lateStop.Skip(beforeLateStop.Count).ToList();
    var recognizer = new ScriptedDictationRecognizer(request => Task.FromResult(request.Id == 1
        ? new RecognizedUtterance(
            request.Id,
            request.Extent,
            request.Range,
            "音声入力本文",
            ImmutableArray.Create(
                Run("音声", request.Range.Start, request.Range.Start + Segmenter.FrameLength),
                Run("入力", request.Range.Start + Segmenter.FrameLength, request.Range.Start + Segmenter.FrameLength * 2),
                Run("本文", request.Range.Start + Segmenter.FrameLength * 4, request.Range.End)))
        : new RecognizedUtterance(
            request.Id,
            request.Extent,
            request.Range,
            "入力ストップ",
            ImmutableArray.Create(Run("入力ストップ", request.Range.Start + Segmenter.FrameLength, request.Range.Start + Segmenter.FrameLength * 3)))));
    using var silenceSubmitted = new ManualResetEventSlim(false);
    var handoff = new RecordingDictationHandoff(audio =>
    {
        if (audio.Reason == FinishReason.Silence)
        {
            silenceSubmitted.Set();
        }
    });
    var capture = new GatedPcmCapture(beforeLateStop, lateStop, silenceSubmitted, [24]);
    var runtime = new WindowsDictationRuntime(config, capture, recognizer, handoff, dryRun: true);
    var code = RunWithCapturedConsole(runtime, TimeSpan.FromSeconds(5), out var output);
    var audio = handoff.Submissions.SingleOrDefault();
    var expectedStart = recognizer.Requests[0].Range.Start + Segmenter.FrameLength * 4;
    return code == 0
        && audio is not null
        && audio.Reason == FinishReason.Silence
        && audio.Range == new SampleRange(expectedStart, recognizer.Requests[0].Range.End)
        && audio.Samples.Length == recognizer.Requests[0].Range.End - expectedStart
        && handoff.Submissions.Count == 1
        && recognizer.Requests.Count == 2
        && capture.GateWasReached
        && silenceSubmitted.IsSet
        && DictationDiagnosticsArePrivate(output);
}

static bool DictationRuntimeKeepsBodyWhenRecognitionFailsInsideIt()
{
    var config = DictationRuntimeTestConfig(startTimeoutMs: 3000, endSilenceMs: 1200, maxSeconds: 10);
    var frames = new List<PcmFrame>();
    AddFrames(frames, 3, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 20, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 60, loud: false);
    var recognizer = new ScriptedDictationRecognizer(request => request.Id == 1
        ? Task.FromResult(new RecognizedUtterance(
            request.Id,
            request.Extent,
            request.Range,
            "音声入力本文",
            ImmutableArray.Create(
                Run("音声", request.Range.Start, request.Range.Start + Segmenter.FrameLength),
                Run("入力", request.Range.Start + Segmenter.FrameLength, request.Range.Start + Segmenter.FrameLength * 2),
                Run("本文", request.Range.Start + Segmenter.FrameLength * 4, request.Range.End))))
        : Task.FromException<RecognizedUtterance>(new InvalidOperationException("recognizer child exited")));
    var handoff = new RecordingDictationHandoff();
    var runtime = new WindowsDictationRuntime(config, new FixturePcmCapture(frames), recognizer, handoff, dryRun: true);
    var code = RunWithTimeout(runtime, TimeSpan.FromSeconds(5));
    var audio = handoff.Submissions.SingleOrDefault();
    var expectedStart = recognizer.Requests[0].Range.Start + Segmenter.FrameLength * 4;
    return code == 0
        && recognizer.Requests.Count == 2
        && audio is { Reason: FinishReason.Silence }
        && audio.Range.Start == expectedStart
        && audio.Range.End > recognizer.Requests[1].Range.Start + Segmenter.FrameLength
        && audio.Range.End <= recognizer.Requests[1].Range.End;
}

static bool DictationRuntimeKeepsEmbeddedStopInSilenceBody()
{
    var config = DictationRuntimeTestConfig(startTimeoutMs: 3000, endSilenceMs: 1200, maxSeconds: 10);
    var frames = new List<PcmFrame>();
    AddFrames(frames, 3, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 50, loud: false);
    var recognizer = new ScriptedDictationRecognizer(request => Task.FromResult(new RecognizedUtterance(
        request.Id,
        request.Extent,
        request.Range,
        "音声入力今日は入力ストップ晴れです",
        ImmutableArray.Create(
            Run("音声", request.Range.Start, request.Range.Start + Segmenter.FrameLength),
            Run("入力", request.Range.Start + Segmenter.FrameLength, request.Range.Start + Segmenter.FrameLength * 2),
            Run("今日は入力ストップ晴れです", request.Range.Start + Segmenter.FrameLength * 4, request.Range.End)))));
    var handoff = new RecordingDictationHandoff();
    var runtime = new WindowsDictationRuntime(config, new FixturePcmCapture(frames), recognizer, handoff, dryRun: true);
    var code = RunWithTimeout(runtime, TimeSpan.FromSeconds(5));
    var audio = handoff.Submissions.SingleOrDefault();
    var expectedStart = recognizer.Requests.Single().Range.Start + Segmenter.FrameLength * 4;
    return code == 0
        && audio is not null
        && audio.Reason == FinishReason.Silence
        && audio.Range.Start == expectedStart
        && audio.Range.End == recognizer.Requests.Single().Range.End;
}

static bool DictationRuntimeKeepsActiveBodyEmbeddedStopInSeparateUtterance()
{
    var config = DictationRuntimeTestConfig(startTimeoutMs: 3000, endSilenceMs: 600, maxSeconds: 10);
    var frames = new List<PcmFrame>();
    AddFrames(frames, 3, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 12, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 30, loud: false);
    var recognizer = new ScriptedDictationRecognizer(request => Task.FromResult(request.Id == 1
        ? new RecognizedUtterance(
            request.Id,
            request.Extent,
            request.Range,
            "音声入力本文",
            ImmutableArray.Create(
                Run("音声", request.Range.Start, request.Range.Start + Segmenter.FrameLength),
                Run("入力", request.Range.Start + Segmenter.FrameLength, request.Range.Start + Segmenter.FrameLength * 2),
                Run("本文", request.Range.Start + Segmenter.FrameLength * 4, request.Range.End)))
        : new RecognizedUtterance(
            request.Id,
            request.Extent,
            request.Range,
            "今日は入力ストップ晴れです",
            ImmutableArray.Create(
                Run("今日は", request.Range.Start + Segmenter.FrameLength, request.Range.Start + Segmenter.FrameLength * 2),
                Run("入力", request.Range.Start + Segmenter.FrameLength * 2, request.Range.Start + Segmenter.FrameLength * 3),
                Run("ストップ", request.Range.Start + Segmenter.FrameLength * 3, request.Range.Start + Segmenter.FrameLength * 4),
                Run("晴れです", request.Range.Start + Segmenter.FrameLength * 4, request.Range.End)))));
    var handoff = new RecordingDictationHandoff();
    var runtime = new WindowsDictationRuntime(config, new FixturePcmCapture(frames), recognizer, handoff, dryRun: true);
    var code = RunWithTimeout(runtime, TimeSpan.FromSeconds(5));
    var audio = handoff.Submissions.SingleOrDefault();
    var expectedStart = recognizer.Requests[0].Range.Start + Segmenter.FrameLength * 4;
    return code == 0
        && recognizer.Requests.Count == 2
        && audio is not null
        && audio.Reason == FinishReason.Silence
        && audio.Range.Start == expectedStart
        && audio.Range.End == recognizer.Requests[1].Range.End
        && handoff.Submissions.Count == 1;
}

static bool DictationRuntimeShortSilenceWaitsForOpenUtterance()
{
    var config = DictationRuntimeTestConfig(startTimeoutMs: 3000, endSilenceMs: 100, maxSeconds: 10);
    var prefix = new List<PcmFrame>();
    AddFrames(prefix, 3, loud: false);
    AddFrames(prefix, 12, loud: true);
    AddFrames(prefix, 12, loud: false);
    AddFrames(prefix, 12, loud: true);
    AddFrames(prefix, 1, loud: false);
    var suffix = new List<PcmFrame>(prefix);
    AddFrames(suffix, 11, loud: false);
    suffix = suffix.Skip(prefix.Count).ToList();
    using var bodyApplied = new ManualResetEventSlim(false);
    var recognizer = new ScriptedDictationRecognizer(request => Task.FromResult(request.Id == 1
        ? new RecognizedUtterance(
            request.Id,
            request.Extent,
            request.Range,
            "音声入力本文",
            ImmutableArray.Create(
                Run("音声", request.Range.Start, request.Range.Start + Segmenter.FrameLength),
                Run("入力", request.Range.Start + Segmenter.FrameLength, request.Range.Start + Segmenter.FrameLength * 2),
                Run("本文", request.Range.Start + Segmenter.FrameLength * 4, request.Range.End)))
        : new RecognizedUtterance(
            request.Id,
            request.Extent,
            request.Range,
            "入力ストップ",
            ImmutableArray.Create(Run("入力ストップ", request.Range.Start + Segmenter.FrameLength, request.Range.Start + Segmenter.FrameLength * 3)))));
    var handoff = new RecordingDictationHandoff();
    var capture = new GatedPcmCapture(prefix, suffix, bodyApplied);
    var runtime = new WindowsDictationRuntime(config, capture, recognizer, handoff, dryRun: true);
    var code = RunWithCapturedConsole(
        runtime,
        TimeSpan.FromSeconds(5),
        out var output,
        line =>
        {
            if (line.Contains("dictation session: body-start", StringComparison.Ordinal))
            {
                bodyApplied.Set();
            }
        });
    var audio = handoff.Submissions.SingleOrDefault();
    var expectedStart = recognizer.Requests[0].Range.Start + Segmenter.FrameLength * 4;
    var expectedStopStart = recognizer.Requests[1].Range.Start + Segmenter.FrameLength;
    return code == 0
        && audio is not null
        && audio.Reason == FinishReason.StandaloneStop
        && audio.Range == new SampleRange(expectedStart, expectedStopStart)
        && audio.Samples.Length == expectedStopStart - expectedStart
        && handoff.Submissions.Count == 1
        && recognizer.Requests.Count == 2
        && capture.GateWasReached
        && bodyApplied.IsSet
        && DictationDiagnosticsArePrivate(output);
}

static bool DictationRuntimeCaptureFaultDisposesCapture()
{
    var capture = new ThrowingPcmCapture();
    var runtime = new WindowsDictationRuntime(DictationRuntimeTestConfig(), capture, new ScriptedDictationRecognizer(request => Task.FromResult(
        new RecognizedUtterance(request.Id, request.Extent, request.Range, "", []))), new RecordingDictationHandoff(), dryRun: true);
    try
    {
        _ = RunWithTimeout(runtime, TimeSpan.FromSeconds(5));
        return false;
    }
    catch (AggregateException ex) when (ex.InnerException is InvalidOperationException inner)
    {
        return inner.Message.Contains("fixture capture failure", StringComparison.Ordinal)
            && capture.Disposed;
    }
    catch (InvalidOperationException ex)
    {
        return ex.Message.Contains("fixture capture failure", StringComparison.Ordinal)
            && capture.Disposed;
    }
}

static bool DictationRuntimeIgnoresStaleQueuedRecognitionAfterReset()
{
    var config = DictationRuntimeTestConfig(startTimeoutMs: 3000, endSilenceMs: 5000, maxSeconds: 10);
    var recognizer = new ScriptedDictationRecognizer(request =>
    {
        if (request.Id == 1)
        {
            throw new InvalidOperationException("fixture recognizer failure");
        }

        return Task.FromResult(new RecognizedUtterance(
            request.Id,
            request.Extent,
            request.Range,
            "音声入力本文",
            ImmutableArray.Create(
                Run("音声", request.Range.Start, request.Range.Start + Segmenter.FrameLength),
                Run("入力", request.Range.Start + Segmenter.FrameLength, request.Range.Start + Segmenter.FrameLength * 2),
                Run("本文", request.Range.Start + Segmenter.FrameLength * 3, request.Range.End))));
    });
    var handoff = new RecordingDictationHandoff();
    var frames = new List<PcmFrame>();
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 12, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 12, loud: false);
    var runtime = new WindowsDictationRuntime(config, new FixturePcmCapture(frames), recognizer, handoff, dryRun: true);
    return RunWithTimeout(runtime, TimeSpan.FromSeconds(5)) == 0
        && handoff.Submissions.Count == 1
        && handoff.Submissions[0].Range.Start >= recognizer.Requests[1].Range.Start;
}

static bool DictationRuntimePreservesQueuedSessionAfterDelayedStop()
{
    var config = DictationRuntimeTestConfig(startTimeoutMs: 3000, endSilenceMs: 5000, maxSeconds: 10);
    var recognizer = new ScriptedDictationRecognizer(async request =>
    {
        if (request.Id == 2)
        {
            await Task.Delay(400);
        }

        return request.Id switch
        {
            1 or 3 => new RecognizedUtterance(
                request.Id,
                request.Extent,
                request.Range,
                "音声入力本文",
                ImmutableArray.Create(
                    Run("音声", request.Range.Start, request.Range.Start + Segmenter.FrameLength),
                    Run("入力", request.Range.Start + Segmenter.FrameLength, request.Range.Start + Segmenter.FrameLength * 2),
                    Run("本文", request.Range.Start + Segmenter.FrameLength * 3, request.Range.End))),
            _ => new RecognizedUtterance(
                request.Id,
                request.Extent,
                request.Range,
                "入力ストップ",
                ImmutableArray.Create(Run("入力ストップ", request.Range.Start + Segmenter.FrameLength, request.Range.Start + Segmenter.FrameLength * 3)))
        };
    });
    var frames = new List<PcmFrame>();
    AddFrames(frames, 3, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 12, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 12, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 12, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 12, loud: false);
    var handoff = new RecordingDictationHandoff();
    var runtime = new WindowsDictationRuntime(config, new FixturePcmCapture(frames), recognizer, handoff, dryRun: true);
    return RunWithTimeout(runtime, TimeSpan.FromSeconds(5)) == 0
        && handoff.Submissions.Count == 2
        && recognizer.Requests.Count == 4;
}

static bool DictationPhasesFollowLoneWakeBodyAndStop()
{
    var observer = new PhaseRecorder();
    var handoff = new RecordingDictationHandoff();
    // Pauses after the wake utterance and after the first body frames, so each phase is published before the next batch lands.
    var runtime = new WindowsDictationRuntime(DictationRuntimeTestConfig(endSilenceMs: 5000), new FixturePcmCapture(ThreeUtteranceFrames(), [24, 28]), Recognizing("wake", "body", "stop"), handoff, dryRun: true, observer);
    return RunWithTimeout(runtime, TimeSpan.FromSeconds(5)) == 0
        && handoff.Submissions.Single().Reason == FinishReason.StandaloneStop
        && observer.Phases.SequenceEqual([DictationPhase.Waiting, DictationPhase.Recording, DictationPhase.Ended]);
}

static bool DictationPhasesFollowOneBreathDictationEndedBySilence()
{
    var frames = new List<PcmFrame>();
    AddFrames(frames, 3, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 50, loud: false);
    var observer = new PhaseRecorder();
    var handoff = new RecordingDictationHandoff();
    var runtime = new WindowsDictationRuntime(DictationRuntimeTestConfig(endSilenceMs: 1200), new FixturePcmCapture(frames, delayAfterFrame: 24), Recognizing("wakebody"), handoff, dryRun: true, observer);
    return RunWithTimeout(runtime, TimeSpan.FromSeconds(5)) == 0
        && handoff.Submissions.Single().Reason == FinishReason.Silence
        && observer.Phases.SequenceEqual([DictationPhase.Recording, DictationPhase.Idle]);
}

// The default wake is unreachable here, so "音声入力" wakes the action: its icon follows Waiting and Recording,
// including a one-breath wake that skips Waiting, and every other phase clears it.
static bool DictationActionIconFollowsWaitingAndRecording()
{
    var action = new WakeAction("grok", ["音声入力"], "alter://action/1");
    var config = DictationRuntimeTestConfig(endSilenceMs: 5000) with { WakeWords = ["ほげほげ"], Windows = new WindowsActions([action]) };
    var lone = new PhaseRecorder();
    var loneRuntime = new WindowsDictationRuntime(config, new FixturePcmCapture(ThreeUtteranceFrames(), [24, 28]), RecognizingClosed("wake", "body", "stop"), new RecordingDictationHandoff(), dryRun: true, lone);

    var frames = new List<PcmFrame>();
    AddFrames(frames, 3, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 50, loud: false);
    var breath = new PhaseRecorder();
    var breathRuntime = new WindowsDictationRuntime(config with { Dictation = config.Dictation! with { EndSilenceMs = 1200 } }, new FixturePcmCapture(frames, delayAfterFrame: 24), Recognizing("wakebody"), new RecordingDictationHandoff(), dryRun: true, breath);

    return RunWithTimeout(loneRuntime, TimeSpan.FromSeconds(5)) == 0
        && lone.Phases.SequenceEqual([DictationPhase.Waiting, DictationPhase.Recording, DictationPhase.Ended])
        && lone.ActionIcons.Select(a => a?.Name).SequenceEqual(["grok", "grok", null])
        && RunWithTimeout(breathRuntime, TimeSpan.FromSeconds(5)) == 0
        && breath.Phases.SequenceEqual([DictationPhase.Recording, DictationPhase.Idle])
        && breath.ActionIcons.Select(a => a?.Name).SequenceEqual(["grok", null]);
}

static bool DictationPhasesFollowLoneWakeEndedByStop()
{
    var observer = new PhaseRecorder();
    var handoff = new RecordingDictationHandoff();
    var runtime = new WindowsDictationRuntime(DictationRuntimeTestConfig(endSilenceMs: 5000), new FixturePcmCapture(TwoUtteranceFrames(), [24, 28]), Recognizing("wake", "stop"), handoff, dryRun: true, observer);
    return RunWithTimeout(runtime, TimeSpan.FromSeconds(5)) == 0
        && handoff.Submissions.Count == 0
        && observer.Phases.SequenceEqual([DictationPhase.Waiting, DictationPhase.Recording, DictationPhase.Ended]);
}

static bool DictationPhaseStaysRecordingOnRepeatedWake()
{
    var observer = new PhaseRecorder();
    var handoff = new RecordingDictationHandoff();
    var runtime = new WindowsDictationRuntime(DictationRuntimeTestConfig(endSilenceMs: 5000), new FixturePcmCapture(ThreeUtteranceFrames(), [24, 28, 50]), Recognizing("wake", "wake", "stop"), handoff, dryRun: true, observer);
    return RunWithTimeout(runtime, TimeSpan.FromSeconds(5)) == 0
        && handoff.Submissions.Count == 0
        && observer.Phases.SequenceEqual([DictationPhase.Waiting, DictationPhase.Recording, DictationPhase.Ended]);
}

// TwoUtteranceFrames: "wakebody" opens the body, the second utterance (frames 27-38) is answered by closedKind. Probes of the
// first utterance hear only body text; probes of the second hear the stop word. The pause after frame 40 lets the 60 ms gap probe land,
// the one after frame 49 the closed utterance, before EOF skips the loop-bottom phase publish.
static (int Code, string Output, IReadOnlyList<DictationPhase> Phases, IReadOnlyList<DictationAudio> Submissions, int StopSounds) RunStopProbe(int? earlyWakeMs, string closedKind)
{
    var secondUtterance = 26L * Segmenter.FrameLength;
    var recognizer = new ScriptedDictationRecognizer(request =>
    {
        if (request.Range.End <= secondUtterance)
            return Task.FromResult(Utterance(request, request.Extent == RecognitionExtent.Probe ? "body" : "wakebody"));
        if ((closedKind == "error" && request.Extent == RecognitionExtent.ClosedUtterance)
            || (closedKind == "probe-error" && request.TailSilenceSamples == DictationBoundaries.PrefixGapSamples))
            throw new InvalidOperationException("failed stop check");
        return Task.FromResult(Utterance(request, request.Extent == RecognitionExtent.Probe || closedKind == "stop" ? "stop" : "body"));
    });
    using var phasePublished = new SemaphoreSlim(0);
    var observer = new PhaseRecorder(_ => phasePublished.Release());
    var handoff = new RecordingDictationHandoff();
    int[] pauses = earlyWakeMs is null ? [24] : [24, 40, closedKind == "probe-error" ? 43 : 49];
    var runtime = new WindowsDictationRuntime(DictationRuntimeTestConfig(endSilenceMs: 1200) with { EarlyWakeMs = earlyWakeMs },
        new FixturePcmCapture(TwoUtteranceFrames(), pauses) { WaitAfterFrame = phasePublished.WaitAsync }, recognizer, handoff, dryRun: true, observer);
    var code = RunWithCapturedConsole(runtime, TimeSpan.FromSeconds(5), out var output);
    return (code, output, observer.Phases.ToArray(), handoff.Submissions.ToArray(), observer.StopSounds);
}

static bool DictationPhaseEndsOnConfirmedStop()
{
    var early = RunStopProbe(10000, "stop");
    var today = RunStopProbe(null, "stop");
    var lines = early.Output.Split('\n');
    var stopping = Array.FindIndex(lines, line => line.Contains("dictation phase: Stopping", StringComparison.Ordinal));
    var ended = Array.FindIndex(lines, line => line.Contains("dictation phase: Ended", StringComparison.Ordinal));
    var probe = Array.FindLastIndex(lines, line => line.Contains("extent=Probe", StringComparison.Ordinal) && line.Contains("complete", StringComparison.Ordinal));
    var closed = Array.FindLastIndex(lines, line => line.Contains("extent=ClosedUtterance", StringComparison.Ordinal) && line.Contains("complete", StringComparison.Ordinal));
    var handoff = Array.FindIndex(lines, line => line.Contains("dictation handoff:", StringComparison.Ordinal));
    return early.Code == 0 && today.Code == 0
        && stopping >= 0 && stopping < closed && probe >= 0 && probe < closed && closed < ended && ended < handoff
        && early.Phases.SequenceEqual([DictationPhase.Recording, DictationPhase.Stopping, DictationPhase.Ended])
        && today.Phases.SequenceEqual([DictationPhase.Recording, DictationPhase.Ended])
        && early.StopSounds == 1 && today.StopSounds == 1
        && early.Submissions.Select(audio => (audio.Reason, audio.Range)).SequenceEqual(today.Submissions.Select(audio => (audio.Reason, audio.Range)))
        && early.Submissions.Single().Reason == FinishReason.StandaloneStop;
}

static bool DictationPhaseStaysRecordingOnUnconfirmedStop()
{
    var early = RunStopProbe(10000, "body");
    var today = RunStopProbe(null, "body");
    return early.Code == 0 && today.Code == 0
        && early.Phases.SequenceEqual([DictationPhase.Recording, DictationPhase.Stopping, DictationPhase.Recording, DictationPhase.Idle])
        && today.Phases.SequenceEqual([DictationPhase.Recording, DictationPhase.Idle])
        && early.StopSounds == 0 && today.StopSounds == 0
        && early.Submissions.Select(audio => (audio.Reason, audio.Range)).SequenceEqual(today.Submissions.Select(audio => (audio.Reason, audio.Range)))
        && early.Submissions.Single().Reason == FinishReason.Silence;
}

static bool DictationPhaseClearsFailedStop() =>
    new[] { "error", "probe-error" }.All(failure =>
    {
        var result = RunStopProbe(10000, failure);
        return result.Code == 0 && result.StopSounds == 0 && result.Output.Contains("failed stop check")
            && result.Phases.SequenceEqual([DictationPhase.Recording, DictationPhase.Stopping, DictationPhase.Recording, DictationPhase.Idle])
            && result.Submissions is [{ Reason: FinishReason.Silence }];
    });

static bool DictationPhaseResumesAfterStopProbe()
{
    bool Run(bool late)
    {
        var frames = TwoUtteranceFrames().Take(41).ToList();
        AddFramesWithSample(frames, 6, 7000);
        AddFrames(frames, 12, loud: false);
        using var phasePublished = new SemaphoreSlim(0);
        var observer = new PhaseRecorder(_ => phasePublished.Release());
        var resumed = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var recognizer = new ScriptedDictationRecognizer(async request =>
        {
            if (request.Range.End == 41L * Segmenter.FrameLength)
            {
                if (late) await resumed.Task.WaitAsync(TimeSpan.FromSeconds(2));
                return Utterance(request, "stop");
            }
            return Utterance(request, request.Range.End == 25L * Segmenter.FrameLength ? "wakebody" : "body");
        });
        var handoff = new RecordingDictationHandoff();
        int[] pauses = late ? [24] : [24, 40, 41];
        var capture = new FixturePcmCapture(frames, pauses) { WaitAfterFrame = phasePublished.WaitAsync };
        var runtime = new WindowsDictationRuntime(DictationRuntimeTestConfig() with { EarlyWakeMs = 10000 },
            capture, recognizer, handoff, dryRun: true, observer);
        var code = RunWithCapturedConsole(runtime, TimeSpan.FromSeconds(5), out _, line =>
        {
            if (line.Contains($"speech-onset at={41 * Segmenter.FrameLength}")) resumed.TrySetResult();
        });
        return code == 0 && resumed.Task.IsCompleted && observer.StopSounds == 0
            && observer.Phases.SequenceEqual(late ? [DictationPhase.Recording, DictationPhase.Idle]
                : [DictationPhase.Recording, DictationPhase.Stopping, DictationPhase.Recording, DictationPhase.Idle])
            && handoff.Submissions is [{ Reason: FinishReason.Silence } audio] && audio.Samples.Contains((short)7000);
    }
    return Run(late: false) && Run(late: true);
}

static bool DictationPhaseCancelsPendingStop()
{
    using var phasePublished = new SemaphoreSlim(0);
    var hotkeys = new DictationHotkeys();
    var cancelled = false;
    var observer = new PhaseRecorder(phase =>
    {
        if (phase == DictationPhase.Stopping && phase.IsOpen())
            cancelled = hotkeys.OnKey(0x1B, KeyMods.None, down: true, nowMs: 0);
        phasePublished.Release();
    });
    var recognizer = new ScriptedDictationRecognizer(request => Task.FromResult(Utterance(request,
        request.Range.End > 26L * Segmenter.FrameLength && request.Range.End <= 49L * Segmenter.FrameLength
            ? "stop" : request.Extent == RecognitionExtent.Probe ? "body" : "wakebody")));
    var handoff = new RecordingDictationHandoff();
    var capture = new FixturePcmCapture(ThreeUtteranceFrames(), [24, 40, 41, 72]) { WaitAfterFrame = phasePublished.WaitAsync };
    var runtime = new WindowsDictationRuntime(DictationRuntimeTestConfig() with { EarlyWakeMs = 10000 },
        capture, recognizer, handoff, dryRun: true, observer, hotkeys: hotkeys, readShortcuts: () => null);
    return RunWithTimeout(runtime, TimeSpan.FromSeconds(5)) == 0 && cancelled && observer.StopSounds == 0
        && observer.Phases.SequenceEqual([DictationPhase.Recording, DictationPhase.Stopping, DictationPhase.Idle, DictationPhase.Recording, DictationPhase.Idle])
        && handoff.Submissions is [{ Reason: FinishReason.Silence } audio] && audio.Range.Start >= 49L * Segmenter.FrameLength;
}

static bool DictationPhasesFollowLoneWakeStartTimeout()
{
    var frames = new List<PcmFrame>();
    AddFrames(frames, 3, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 40, loud: false);
    var observer = new PhaseRecorder();
    var handoff = new RecordingDictationHandoff();
    var runtime = new WindowsDictationRuntime(DictationRuntimeTestConfig(startTimeoutMs: 300), new FixturePcmCapture(frames, delayAfterFrame: 24), Recognizing("wake"), handoff, dryRun: true, observer);
    return RunWithTimeout(runtime, TimeSpan.FromSeconds(5)) == 0
        && handoff.Submissions.Count == 0
        && observer.Phases.SequenceEqual([DictationPhase.Waiting, DictationPhase.Idle]);
}

// SAPI answers 0.8-2 s after an utterance closes, so the session opens when the audio-anchored deadlines are mostly spent.
// The recognizer here answers the first request only once the capture has delivered 0.9 s of post-utterance audio.
static ScriptedDictationRecognizer LateRecognizer(Func<bool> gateReached, string firstKind) =>
    new(async request =>
    {
        while (request.Id == 1 && !gateReached())
        {
            await Task.Delay(5);
        }

        return Utterance(request, request.Id == 1 ? firstKind : "body");
    });

static bool DictationRuntimeEndSilenceCountsFromBodyApplied()
{
    var before = new List<PcmFrame>();
    AddFrames(before, 3, loud: false);
    AddFrames(before, 12, loud: true);
    AddFrames(before, 42, loud: false);
    var after = new List<PcmFrame>(before);
    AddFrames(after, 20, loud: false);
    AddFrames(after, 12, loud: true);
    AddFrames(after, 60, loud: false);
    after = after.Skip(before.Count).ToList();
    using var bodyStarted = new ManualResetEventSlim(false);
    GatedPcmCapture? capture = null;
    var recognizer = LateRecognizer(() => capture?.GateWasReached == true, "wakebody");
    capture = new GatedPcmCapture(before, after, bodyStarted, [before.Count - 1]);
    var hotkeys = new DictationHotkeys();
    var swallowed = false;
    var observer = new PhaseRecorder();
    var handoff = new RecordingDictationHandoff();
    var runtime = new WindowsDictationRuntime(DictationRuntimeTestConfig(endSilenceMs: 1200), capture, recognizer, handoff, dryRun: true, observer, hotkeys: hotkeys, readShortcuts: () => null);
    var code = RunWithCapturedConsole(runtime, TimeSpan.FromSeconds(5), out var output, line =>
    {
        if (line.Contains("dictation session: body-start", StringComparison.Ordinal))
        {
            bodyStarted.Set();
        }

        // Ctrl+Space 0.96 s after the HUD appeared: 0.6 s of silence, then the user spoke 0.36 s more.
        if (line.Contains("dictation vad: speech-end at=42720", StringComparison.Ordinal))
        {
            swallowed = hotkeys.OnKey(0x20, KeyMods.Control, down: true, nowMs: 0);
        }
    });
    var audio = handoff.Submissions.SingleOrDefault();
    return code == 0
        && swallowed
        && audio is not null
        && audio.Reason == FinishReason.FinishCommand
        && audio.Range == new SampleRange(960, 42720)
        && output.Contains("dictation ended by hotkey after 2610 ms of audio", StringComparison.Ordinal)
        && observer.Phases.SequenceEqual([DictationPhase.Recording, DictationPhase.Ended]);
}

static bool DictationRuntimeStartTimeoutCountsFromWakeApplied()
{
    var before = new List<PcmFrame>();
    AddFrames(before, 3, loud: false);
    AddFrames(before, 12, loud: true);
    AddFrames(before, 42, loud: false);
    var after = new List<PcmFrame>(before);
    // The body starts 3.84 s after the wake audio ended but 2.49 s after the wake was applied.
    AddFrames(after, 83, loud: false);
    AddFrames(after, 12, loud: true);
    AddFrames(after, 80, loud: false);
    after = after.Skip(before.Count).ToList();
    using var wakeApplied = new ManualResetEventSlim(false);
    GatedPcmCapture? capture = null;
    var recognizer = LateRecognizer(() => capture?.GateWasReached == true, "wake");
    capture = new GatedPcmCapture(before, after, wakeApplied, [before.Count - 1]);
    var observer = new PhaseRecorder();
    var handoff = new RecordingDictationHandoff();
    var runtime = new WindowsDictationRuntime(DictationRuntimeTestConfig(startTimeoutMs: 3000, endSilenceMs: 1200), capture, recognizer, handoff, dryRun: true, observer);
    var code = RunWithCapturedConsole(runtime, TimeSpan.FromSeconds(5), out _, line =>
    {
        if (line.Contains("dictation session: wake-only", StringComparison.Ordinal))
        {
            wakeApplied.Set();
        }
    });
    var audio = handoff.Submissions.SingleOrDefault();
    return code == 0
        && audio is not null
        && audio.Reason == FinishReason.Silence
        && audio.Range == new SampleRange(66240, 77760)
        && observer.Phases.SequenceEqual([DictationPhase.Waiting, DictationPhase.Recording, DictationPhase.Idle]);
}

static bool DictationRuntimeLogsShortUtterancesButKeepsLongBodyPrivate()
{
    static string Capture(IReadOnlyList<PcmFrame> frames, out RecordingDictationHandoff handoff, out int code)
    {
        handoff = new RecordingDictationHandoff();
        var runtime = new WindowsDictationRuntime(DictationRuntimeTestConfig(endSilenceMs: 1200), new FixturePcmCapture(frames, [24, 28]), Recognizing("wake", "body"), handoff, dryRun: true);
        code = RunWithCapturedConsole(runtime, TimeSpan.FromSeconds(5), out var output);
        return output;
    }

    // A body longer than the 2.5 s segmenter cap arrives as PrefixHead and is never written to the log.
    var longBody = new List<PcmFrame>();
    AddFrames(longBody, 3, loud: false);
    AddFrames(longBody, 12, loud: true);
    AddFrames(longBody, 12, loud: false);
    AddFrames(longBody, 110, loud: true);
    AddFrames(longBody, 12, loud: false);

    var shortOutput = Capture(TwoUtteranceFrames(), out var shortHandoff, out var shortCode);
    var longOutput = Capture(longBody, out var longHandoff, out var longCode);
    return shortCode == 0 && longCode == 0
        && shortHandoff.Submissions.Single().Reason == FinishReason.Silence
        && longHandoff.Submissions.Single().Reason == FinishReason.Silence
        && shortOutput.Contains("leadingWake=True standaloneStop=False stopRange=- pendingBefore=1 text=\"音声入力\" conf=- grammar=dictation", StringComparison.Ordinal)
        && shortOutput.Contains("extent=ClosedUtterance", StringComparison.Ordinal)
        && shortOutput.Contains("text=\"本文\" conf=- grammar=dictation", StringComparison.Ordinal)
        && shortOutput.Contains("text=\"音声入力\" conf=- grammar=dictation reading=\"おんせい にゅうりょく\"", StringComparison.Ordinal)
        && shortOutput.Contains("text=\"本文\" conf=- grammar=dictation reading=\"ほんぶん\"", StringComparison.Ordinal)
        && longOutput.Contains("extent=PrefixHead", StringComparison.Ordinal)
        && !longOutput.Contains("本文", StringComparison.Ordinal)
        && !longOutput.Contains("ほんぶん", StringComparison.Ordinal);
}

static bool DictationRuntimeAppliesReloadedConfigWhenIdle()
{
    var frames = new List<PcmFrame>();
    AddFrames(frames, 3, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 12, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 60, loud: false);
    var edited = DictationRuntimeTestConfig(endSilenceMs: 600) with { WakeWords = ["テスト"] };
    var reloads = 0;
    var recognizer = new ScriptedDictationRecognizer(request => Task.FromResult(request.Id == 1
        ? new RecognizedUtterance(1, request.Extent, request.Range, "雑音", [Run("雑音", request.Range.Start, request.Range.End)])
        : new RecognizedUtterance(request.Id, request.Extent, request.Range, "テスト本文",
            [Run("テスト", request.Range.Start, request.Range.Start + 2400), Run("本文", request.Range.Start + 2400, request.Range.End)])));
    var handoff = new RecordingDictationHandoff();
    var runtime = new WindowsDictationRuntime(DictationRuntimeTestConfig(endSilenceMs: 5000), new FixturePcmCapture(frames, [24, 48]), recognizer, handoff, dryRun: true,
        reloadConfig: () => ++reloads == 1 ? edited : null,
        // Real MS-IME holds the loop ~150 ms at the reload, and the unpaced fixture then skips the second idle poll counted below.
        wakeReading: _ => null);
    var code = RunWithCapturedConsole(runtime, TimeSpan.FromSeconds(5), out var output);
    var audio = handoff.Submissions.SingleOrDefault();
    return code == 0
        && reloads == 2
        && audio is not null
        && audio.Reason == FinishReason.Silence
        && audio.Range.Start == recognizer.Requests[1].Range.Start + 2400
        && output.Contains("dictation timing: startTimeoutMs=3000 endSilenceMs=600", StringComparison.Ordinal);
}

static bool DictationRuntimeLogsWakeReadings()
{
    var frames = new List<PcmFrame>();
    AddFrames(frames, 3, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 60, loud: false);
    var recognizer = new ScriptedDictationRecognizer(request => Task.FromResult(
        new RecognizedUtterance(request.Id, request.Extent, request.Range, "雑音", [Run("雑音", request.Range.Start, request.Range.End)])));
    var runtime = new WindowsDictationRuntime(DictationRuntimeTestConfig(), new FixturePcmCapture(frames, [24]), recognizer, new RecordingDictationHandoff(), dryRun: true,
        wakeReading: word => word == "音声入力" ? "おんせいにゅうりょく" : null);
    var code = RunWithCapturedConsole(runtime, TimeSpan.FromSeconds(5), out var output);
    return code == 0
        && output.Contains("dictation timing: startTimeoutMs=3000 endSilenceMs=1200", StringComparison.Ordinal)
        && output.Contains("wakeReadings=\"音声入力=おんせいにゅうりょく\"", StringComparison.Ordinal);
}

static bool DictationRuntimeSkipsWakeWhileMicInUse()
{
    var config = DictationRuntimeTestConfig(endSilenceMs: 600) with { SkipWhileMicInUseBy = ["Superwhisper.exe"] };
    var asked = new List<string[]>();
    var busy = true;
    var handoff = new RecordingDictationHandoff();
    var observer = new PhaseRecorder();
    var runtime = new WindowsDictationRuntime(config, new FixturePcmCapture(ThreeUtteranceFrames(), [24, 48, 72]), Recognizing("wakebody", "wakebody", "body"), handoff, dryRun: true, observer,
        micInUseBy: names =>
        {
            asked.Add(names.ToArray());
            var answer = busy ? "Superwhisper" : null;
            busy = false;
            return answer;
        });
    var code = RunWithCapturedConsole(runtime, TimeSpan.FromSeconds(5), out var output);
    return code == 0
        && asked.Count == 2
        && asked.All(names => names.SequenceEqual(["Superwhisper.exe"]))
        && output.Contains("skipped: Superwhisper is using the microphone", StringComparison.Ordinal)
        && handoff.Submissions.Count == 1
        && handoff.Submissions[0].Range.Start >= 12000
        && observer.Phases.First() == DictationPhase.Recording;
}

static bool DictationRuntimeSkipsWakeForExcludedApp()
{
    var config = DictationRuntimeTestConfig(endSilenceMs: 600) with
    {
        Dictation = DictationRuntimeTestConfig(endSilenceMs: 600).Dictation! with { ExcludeProcessNames = ["KeePass.exe"] }
    };
    var windows = new Queue<nint>([0x10, 0x20]);
    var handoff = new RecordingDictationHandoff();
    var runtime = new WindowsDictationRuntime(config, new FixturePcmCapture(ThreeUtteranceFrames(), [24, 48, 72]), Recognizing("wakebody", "wakebody", "body"), handoff, dryRun: true,
        foregroundWindow: () => windows.Count > 0 ? windows.Dequeue() : 0,
        windowProcess: window => window == 0x10 ? "keepass" : "notepad");
    var code = RunWithCapturedConsole(runtime, TimeSpan.FromSeconds(5), out var output);
    return code == 0
        && output.Contains("dictation skipped: keepass is excluded", StringComparison.Ordinal)
        && handoff.Submissions.Count == 1
        && handoff.Submissions[0].Target == 0x20;
}

static bool DictationRuntimeSkipsAutomaticPhraseBegunWhileMicInUse()
{
    var frames = new List<PcmFrame>();
    void Add(int count, short value) => TestFrames.AddSquare(frames, count, value);
    Add(4, 0); Add(12, 9000); Add(22, 0); Add(12, 9000); Add(22, 0);
    var config = new VoiceSwitchConfig(["wake"], "en-US", "unused", MaxSeconds: 2.5,
        HangoverMs: 120, PrerollMs: 60, MinSpeechMs: 90, VadMinRMS: 0.005f, SkipWhileMicInUseBy: ["Superwhisper.exe"],
        Dictation: new(EndSilenceMs: 240, NoWakeWord: new(AutoIdle: true, MinHandoffMs: 0)));
    // Superwhisper holds the mic only for the first check: it releases it mid-phrase.
    var calls = 0;
    var runtime = new WindowsDictationRuntime(config, new FixturePcmCapture(frames, [22, 36, 56, 70]), Recognizing("body", "body", "body", "body"),
        new RecordingDictationHandoff(), dryRun: true, inputIdleSeconds: () => 4, wakeReading: value => value,
        micInUseBy: _ => calls++ == 0 ? "Superwhisper" : null, voicedWindows: _ => 1);
    var code = RunWithCapturedConsole(runtime, TimeSpan.FromSeconds(10), out var output);
    var sessions = output.Split('\n').Where(line => line.Contains("dictation session: automatic ") && line.Contains(" range=")).ToArray();
    // W2-1: the first phrase (frames 4..15) never opens; W2-2: the next phrase, past the bridge, does.
    return code == 0
        && output.Contains("automatic wake blocked: Superwhisper", StringComparison.Ordinal)
        && sessions.Length == 1
        && sessions[0].Contains(" range=17280..", StringComparison.Ordinal);
}

static bool ResidentSkipsWakeWhileMicInUse()
{
    using var temp = RuntimeTemp();
    File.WriteAllText(temp.ConfigPath, """{"wakeWords":["音声入力"],"locale":"ja_JP","command":"wake","skipWhileMicInUseBy":["Superwhisper"]}""");
    var commands = new List<string>();
    var previous = Console.Out;
    using var writer = new StringWriter();
    Console.SetOut(writer);
    int code;
    try
    {
        code = new ResidentRuntime(temp.ConfigPath, temp.Load(), 1, _ => StartChild("ready-recognize-wake"), commands.Add, _ => { }, false, CancellationToken.None,
            micInUseBy: names => names.Contains("Superwhisper") ? "Superwhisper" : null).Run();
    }
    finally
    {
        Console.SetOut(previous);
    }

    return code == 0
        && commands.Count == 0
        && writer.ToString().Contains("skipped: Superwhisper is using the microphone", StringComparison.Ordinal);
}

static TestOutcome MicInUseSeesOwnCaptureOnWindows()
{
    if (!OperatingSystem.IsWindows())
    {
        return TestOutcome.Skip("requires Windows audio sessions");
    }

    if (WinMmCapture.InputDevices().Count == 0)
    {
        return TestOutcome.Skip("no input device is connected");
    }

    var self = Process.GetCurrentProcess().ProcessName;
    var before = MicInUse.By([self]);
    string? during;
    var capture = WinMmCapture.Open();
    try
    {
        Thread.Sleep(500);
        during = MicInUse.By([self + ".exe"]);
    }
    finally
    {
        capture.DisposeAsync().AsTask().GetAwaiter().GetResult();
    }

    Thread.Sleep(500);
    var after = MicInUse.By([self]);
    return before is null && during == self && after is null && MicInUse.By(["no-such-recorder"]) is null
        ? TestOutcome.Pass()
        : TestOutcome.Fail($"before={before} during={during} after={after}");
}

static bool DictationRuntimeDoesNotReloadWhileDictating()
{
    var frames = ThreeUtteranceFrames().ToList();
    var reloads = new List<string>();
    var runtime = new WindowsDictationRuntime(DictationRuntimeTestConfig(endSilenceMs: 5000), new FixturePcmCapture(frames, [24, 48, 72]),
        Recognizing("wakebody", "body", "stop"), new RecordingDictationHandoff(), dryRun: true, new PhaseRecorder(),
        reloadConfig: () =>
        {
            reloads.Add("asked");
            return null;
        });
    return RunWithTimeout(runtime, TimeSpan.FromSeconds(5)) == 0
        && reloads.Count == 1;
}

static bool ConfigFileReloadKeepsPreviousOnError()
{
    var dir = Directory.CreateTempSubdirectory("voice-switch-config-reload-");
    try
    {
        var path = Path.Combine(dir.FullName, "config.json");
        var stamp = DateTime.UtcNow.AddMinutes(-10);
        void Write(string json)
        {
            File.WriteAllText(path, json);
            stamp = stamp.AddSeconds(5);
            File.SetLastWriteTimeUtc(path, stamp);
        }

        Write("""{"wakeWords":["音声入力"],"command":"wake","dictation":{}}""");
        var file = new ConfigFile(path);
        var unchanged = file.ReloadIfChanged();
        Write("""{"wakeWords":[],"command":"wake","dictation":{}}""");
        var invalid = file.ReloadIfChanged();
        Write("""{"wakeWords":["テスト"],"command":"wake","dictation":{"endSilenceMs":900}}""");
        var valid = file.ReloadIfChanged();
        return unchanged is null
            && invalid is null
            && valid is { WakeWords: ["テスト"], Dictation.EndSilenceMs: 900 };
    }
    finally
    {
        dir.Delete(recursive: true);
    }
}

static bool DictationPhasesAndTargetAcrossTwoDictations()
{
    var frames = ThreeUtteranceFrames().ToList();
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 12, loud: false);
    // Why: a cold start can outlast a timed pause and batch the wake and stop into a single Ended notification.
    using var phasePublished = new SemaphoreSlim(0);
    var observer = new PhaseRecorder(_ => phasePublished.Release());
    var handoff = new RecordingDictationHandoff();
    var window = 0x41;
    var runtime = new WindowsDictationRuntime(
        DictationRuntimeTestConfig(endSilenceMs: 5000),
        new FixturePcmCapture(frames, [24, 48, 72]) { WaitAfterFrame = phasePublished.WaitAsync },
        Recognizing("wakebody", "stop", "wakebody", "stop"),
        handoff,
        dryRun: true,
        observer,
        foregroundWindow: () => ++window);
    return RunWithTimeout(runtime, TimeSpan.FromSeconds(5)) == 0
        && handoff.Submissions.Select(audio => audio.Target).SequenceEqual([(nint)0x42, (nint)0x43])
        && handoff.Submissions.All(audio => audio.Reason == FinishReason.StandaloneStop)
        && observer.Phases.SequenceEqual([DictationPhase.Recording, DictationPhase.Ended, DictationPhase.Recording, DictationPhase.Ended])
        // A dry-run handoff is not a Superwhisper result, so the HUD's Processing arc is dropped rather than turned into Done.
        && observer.Deliveries.SequenceEqual([DeliveryState.Processing, DeliveryState.Dropped, DeliveryState.Processing, DeliveryState.Dropped])
        && observer.BusyNotices == 0;
}

static bool DictationHotkeysParseShortcutNames() =>
    DictationHotkeys.Parse("Control+Space") == new KeyChord(0x20, KeyMods.Control)
    && DictationHotkeys.Parse("Escape") == new KeyChord(0x1B, KeyMods.None)
    && DictationHotkeys.Parse("Control+Shift+KeyM") == new KeyChord(0x4D, KeyMods.Control | KeyMods.Shift)
    && DictationHotkeys.Parse("Alt+KeyR") == new KeyChord(0x52, KeyMods.Alt)
    && DictationHotkeys.Parse("Meta+Digit3") == new KeyChord(0x33, KeyMods.Win)
    && DictationHotkeys.Parse("F12") == new KeyChord(0x7B, KeyMods.None)
    && DictationHotkeys.Parse("Ctrl+Enter") == new KeyChord(0x0D, KeyMods.Control)
    && DictationHotkeys.Parse("Control+Banana") is null
    && DictationHotkeys.Parse("Hyper+Space") is null
    && DictationHotkeys.Parse("Control") is null
    && DictationHotkeys.Parse("F25") is null
    && DictationHotkeys.Parse("") is null;

static bool ConfigPauseShortcutParses()
{
    var path = Path.Combine(Path.GetTempPath(), $"voice-switch-pause-{Guid.NewGuid():N}.json");
    try
    {
        File.WriteAllText(path, """{"wakeWords":["音声入力"],"command":"x","pauseShortcut":"Control+Shift+F7"}""");
        var set = ConfigLoader.Load(path).PauseShortcut;
        File.WriteAllText(path, """{"wakeWords":["音声入力"],"command":"x"}""");
        return set is { } name && DictationHotkeys.Parse(name) == new KeyChord(0x76, KeyMods.Control | KeyMods.Shift)
            && ConfigLoader.Load(path).PauseShortcut is null;
    }
    finally { File.Delete(path); }
}

static bool DictationHotkeysLoadPreferencesWithFallback()
{
    var defaults = DictationHotkeys.Load(null);
    var custom = DictationHotkeys.Load("""{"toggleRecordingShortcut":"Alt+KeyR","pushToTalkShortcut":"F1"}""");
    var broken = DictationHotkeys.Load("{not json");
    return defaults == (new KeyChord(0x20, KeyMods.Control), new KeyChord(0x1B, KeyMods.None))
        && custom == (new KeyChord(0x52, KeyMods.Alt), new KeyChord(0x1B, KeyMods.None))
        && broken == defaults;
}

static bool DictationHotkeysSwallowArmedPressesAndKeyUps()
{
    var hotkeys = new DictationHotkeys();
    var disarmed = hotkeys.OnKey(0x20, KeyMods.Control, down: true, nowMs: 0);
    hotkeys.Begin(DictationHotkeys.Load(null));
    var wrongChord = hotkeys.OnKey(0x20, KeyMods.Control | KeyMods.Shift, down: true, nowMs: 10);
    var armedDown = hotkeys.OnKey(0x20, KeyMods.Control, down: true, nowMs: 20);
    var taken = hotkeys.Take();
    var takenAgain = hotkeys.Take();
    hotkeys.End();
    var repeatAfterEnd = hotkeys.OnKey(0x20, KeyMods.Control, down: true, nowMs: 500);
    var releasableWhileOwed = hotkeys.Releasable(500);
    var keyUp = hotkeys.OnKey(0x20, KeyMods.None, down: false, nowMs: 600);
    var secondKeyUp = hotkeys.OnKey(0x20, KeyMods.None, down: false, nowMs: 700);
    var releasableAfterUp = hotkeys.Releasable(700);

    hotkeys.Begin(DictationHotkeys.Load(null));
    var escape = hotkeys.OnKey(0x1B, KeyMods.None, down: true, nowMs: 1000);
    var cancel = hotkeys.Take();
    hotkeys.End();
    var staleRepeat = hotkeys.OnKey(0x1B, KeyMods.None, down: true, nowMs: 3100);
    var releasableAfterExpiry = hotkeys.Releasable(3100);
    return !disarmed
        && !wrongChord
        && armedDown
        && taken == DictationCommand.Finish
        && takenAgain is null
        && repeatAfterEnd
        && !releasableWhileOwed
        && keyUp
        && !secondKeyUp
        && releasableAfterUp
        && escape
        && cancel == DictationCommand.Cancel
        && !staleRepeat
        && releasableAfterExpiry;
}

static bool DictationHotkeysFinishOnlyPassesEscape()
{
    var hotkeys = new DictationHotkeys();
    hotkeys.Begin(DictationHotkeys.Load(null), finishOnly: true);
    var escape = hotkeys.OnKey(0x1B, KeyMods.None, down: true, nowMs: 0);
    var afterEscape = hotkeys.Take();
    var toggle = hotkeys.OnKey(0x20, KeyMods.Control, down: true, nowMs: 10);
    var keyUp = hotkeys.OnKey(0x20, KeyMods.None, down: false, nowMs: 20);
    var secondKeyUp = hotkeys.OnKey(0x20, KeyMods.None, down: false, nowMs: 30);
    var taken = hotkeys.Take();
    hotkeys.End();
    var afterEnd = hotkeys.OnKey(0x20, KeyMods.Control, down: true, nowMs: 40);
    return !escape && afterEscape is null
        && toggle && keyUp && !secondKeyUp && taken == DictationCommand.Finish
        && !afterEnd;
}

static bool DictationHotkeyFinishWhileRecordingSubmitsFinishCommand()
{
    var frames = new List<PcmFrame>();
    AddFrames(frames, 3, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 40, loud: false);
    var hotkeys = new DictationHotkeys();
    var observer = new PhaseRecorder(phase =>
    {
        if (phase == DictationPhase.Recording)
        {
            hotkeys.OnKey(0x20, KeyMods.Control, down: true, nowMs: 0);
            hotkeys.OnKey(0x20, KeyMods.Control, down: false, nowMs: 50);
        }
    });
    var handoff = new RecordingDictationHandoff();
    var runtime = new WindowsDictationRuntime(DictationRuntimeTestConfig(endSilenceMs: 5000), new FixturePcmCapture(frames, delayAfterFrame: 24), Recognizing("wakebody"), handoff, dryRun: true, observer, hotkeys: hotkeys, readShortcuts: () => null);
    var code = RunWithCapturedConsole(runtime, TimeSpan.FromSeconds(5), out var output);
    var audio = handoff.Submissions.SingleOrDefault();
    return code == 0
        && audio is not null
        && audio.Reason == FinishReason.FinishCommand
        && audio.Range == new SampleRange(960, 12000)
        && output.Contains("dictation ended by hotkey after 690 ms of audio", StringComparison.Ordinal)
        && observer.Phases.SequenceEqual([DictationPhase.Recording, DictationPhase.Ended]);
}

static bool DictationHotkeyCancelWhileRecordingSubmitsNothing()
{
    var frames = new List<PcmFrame>();
    AddFrames(frames, 3, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 40, loud: false);
    var hotkeys = new DictationHotkeys();
    var observer = new PhaseRecorder(phase =>
    {
        if (phase == DictationPhase.Recording)
        {
            hotkeys.OnKey(0x1B, KeyMods.None, down: true, nowMs: 0);
        }
    });
    var handoff = new RecordingDictationHandoff();
    var runtime = new WindowsDictationRuntime(DictationRuntimeTestConfig(endSilenceMs: 5000), new FixturePcmCapture(frames, delayAfterFrame: 24), Recognizing("wakebody"), handoff, dryRun: true, observer, hotkeys: hotkeys, readShortcuts: () => null);
    var code = RunWithCapturedConsole(runtime, TimeSpan.FromSeconds(5), out var output);
    return code == 0
        && handoff.Submissions.Count == 0
        && output.Contains("dictation cancelled", StringComparison.Ordinal)
        && observer.Phases.SequenceEqual([DictationPhase.Recording, DictationPhase.Idle]);
}

static bool DictationHotkeyFinishWhileWaiting()
{
    var frames = new List<PcmFrame>();
    AddFrames(frames, 3, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 40, loud: false);
    var hotkeys = new DictationHotkeys();
    var swallowed = false;
    var pending = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
    var closed = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
    var observer = new PhaseRecorder(phase =>
    {
        if (phase == DictationPhase.Waiting)
        {
            swallowed = hotkeys.OnKey(0x20, KeyMods.Control, down: true, nowMs: 0);
            pending.TrySetResult();
        }
        if (phase == DictationPhase.Idle && swallowed) closed.TrySetResult();
    });
    var handoff = new RecordingDictationHandoff();
    var pauses = new Queue<Task>([pending.Task, closed.Task]);
    var beforeTimeout = true;
    var capture = new FixturePcmCapture(frames, [24, 26])
    {
        WaitAfterFrame = async token =>
        {
            var condition = pauses.Dequeue();
            beforeTimeout &= await Task.WhenAny(condition, Task.Delay(1000, token)) == condition;
        }
    };
    var runtime = new WindowsDictationRuntime(DictationRuntimeTestConfig(startTimeoutMs: 300), capture,
        Recognizing("wake"), handoff, dryRun: true, observer, hotkeys: hotkeys, readShortcuts: () => null);
    return RunWithTimeout(runtime, TimeSpan.FromSeconds(5)) == 0
        && swallowed && beforeTimeout && pauses.Count == 0
        && handoff.Submissions.Count == 0
        && observer.Phases.SequenceEqual([DictationPhase.Waiting, DictationPhase.Idle]);
}

static bool DictationHotkeyFinishAfterSpeechHandsOffBeforeBody()
{
    var frames = new List<PcmFrame>();
    AddFrames(frames, 3, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 12, loud: false);
    AddFrames(frames, 8, loud: true);
    AddFrames(frames, 40, loud: false);
    var hotkeys = new DictationHotkeys();
    var observer = new PhaseRecorder(phase =>
    {
        if (phase == DictationPhase.Recording)
        {
            hotkeys.OnKey(0x20, KeyMods.Control, down: true, nowMs: 0);
        }
    });
    // The wake word ends at 4800, well before its utterance closes at 12000 after the hangover.
    var recognizer = new ScriptedDictationRecognizer(async request =>
    {
        if (request.Id == 1)
        {
            return new RecognizedUtterance(1, request.Extent, request.Range, "音声入力", [Run("音声入力", 0, 4800)]);
        }

        await Task.Delay(1000);
        return Utterance(request, "body");
    });
    var handoff = new RecordingDictationHandoff();
    // Pauses let the wake land and then the key arrive two body frames in, as it would at 30 ms per frame.
    var capture = new FixturePcmCapture(frames, [24, 28]);
    var runtime = new WindowsDictationRuntime(DictationRuntimeTestConfig(endSilenceMs: 5000), capture, recognizer, handoff, dryRun: true, observer, hotkeys: hotkeys, readShortcuts: () => null);
    var code = RunWithCapturedConsole(runtime, TimeSpan.FromSeconds(5), out var output);
    var audio = handoff.Submissions.SingleOrDefault();
    var handedOff = output.IndexOf("dictation ended by hotkey", StringComparison.Ordinal);
    var bodyQueued = output.IndexOf("dictation recognition: enqueued id=2", StringComparison.Ordinal);
    // The body's speech starts at frame 27 (12960); the 90 ms preroll keeps the three frames before it.
    return code == 0
        && audio is not null
        && audio.Reason == FinishReason.FinishCommand
        && audio.Range.Start == 11520
        && audio.Range.End is >= 13440 and <= 14400
        && handedOff >= 0
        && bodyQueued > handedOff
        && output.Contains("dictation recognition: stale id=2", StringComparison.Ordinal)
        && !output.Contains("dictation session: body-start", StringComparison.Ordinal)
        && observer.Phases.SequenceEqual([DictationPhase.Waiting, DictationPhase.Recording, DictationPhase.Ended]);
}

static bool DictationHotkeysDisarmWhenRuntimeStopsMidDictation()
{
    var frames = new List<PcmFrame>();
    AddFrames(frames, 3, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 12, loud: false);
    using var neverReleased = new ManualResetEventSlim(false);
    var hotkeys = new DictationHotkeys();
    var observer = new PhaseRecorder();
    var runtime = new WindowsDictationRuntime(DictationRuntimeTestConfig(), new GatedPcmCapture(frames, [], neverReleased, [24]), Recognizing("wake"), new RecordingDictationHandoff(), dryRun: true, observer, hotkeys: hotkeys, readShortcuts: () => null);
    using var pause = new CancellationTokenSource(TimeSpan.FromMilliseconds(700));
    var code = runtime.RunAsync(pause.Token).GetAwaiter().GetResult();
    return code == 0
        && observer.Phases.SequenceEqual([DictationPhase.Waiting, DictationPhase.Idle])
        && hotkeys.Releasable(0)
        && !hotkeys.OnKey(0x20, KeyMods.Control, down: true, nowMs: 0);
}

static bool DictationStopSoundRingsOnStopOnly()
{
    var observer = new PhaseRecorder { StopSound = true };
    var handoff = new RecordingDictationHandoff();
    var runtime = new WindowsDictationRuntime(DictationRuntimeTestConfig(endSilenceMs: 5000), new FixturePcmCapture(ThreeUtteranceFrames(), [24, 28]), Recognizing("wake", "body", "stop"), handoff, dryRun: true, observer);
    var stopped = RunWithTimeout(runtime, TimeSpan.FromSeconds(5)) == 0 && observer.StopSounds == 1 && handoff.Submissions.Single().Reason == FinishReason.StandaloneStop;

    // A lone wake that times out never reaches a stop, so it stays silent.
    var silent = new PhaseRecorder { StopSound = true };
    var wakeOnly = new WindowsDictationRuntime(DictationRuntimeTestConfig(endSilenceMs: 5000), new FixturePcmCapture(TwoUtteranceFrames(), [24]), Recognizing("wake"), new RecordingDictationHandoff(), dryRun: true, silent);
    using var cts = new CancellationTokenSource(TimeSpan.FromMilliseconds(700));
    wakeOnly.RunAsync(cts.Token).GetAwaiter().GetResult();
    return stopped && silent.StopSounds == 0;
}

static RecognizedUtterance Utterance(RecognitionRequest request, string kind) => kind switch
{
    "wake" => new(request.Id, request.Extent, request.Range, "音声入力", [Run("音声入力", request.Range.Start, request.Range.End, "おんせい にゅうりょく")], TailSilenceSamples: request.TailSilenceSamples),
    "body" => new(request.Id, request.Extent, request.Range, "本文", [Run("本文", request.Range.Start + Segmenter.FrameLength, request.Range.End, "ほんぶん")], TailSilenceSamples: request.TailSilenceSamples),
    "stop" => new(request.Id, request.Extent, request.Range, "入力ストップ", [Run("入力ストップ", request.Range.Start + Segmenter.FrameLength, request.Range.Start + Segmenter.FrameLength * 3)], TailSilenceSamples: request.TailSilenceSamples),
    _ => new(request.Id, request.Extent, request.Range, "音声入力本文", [Run("音声入力", request.Range.Start, request.Range.Start + Segmenter.FrameLength), Run("本文", request.Range.Start + Segmenter.FrameLength, request.Range.End)], TailSilenceSamples: request.TailSilenceSamples)
};

// kinds[i] answers request i+1; the last kind repeats for any later request.
static ScriptedDictationRecognizer Recognizing(params string[] kinds) =>
    new(request => Task.FromResult(Utterance(request, kinds[Math.Min((int)request.Id, kinds.Length) - 1])));

// kinds[i] answers closed utterance i+1; probes hear nothing, so an action's silence-gap probes do not take the script.
static ScriptedDictationRecognizer RecognizingClosed(params string[] kinds)
{
    var closed = 0;
    return new(request => Task.FromResult(request.Extent == RecognitionExtent.Probe
        ? new RecognizedUtterance(request.Id, request.Extent, request.Range, "", [], TailSilenceSamples: request.TailSilenceSamples)
        : Utterance(request, kinds[Math.Min(Interlocked.Increment(ref closed), kinds.Length) - 1])));
}

static bool DictationCaptureFollowsPinnedMicrophoneWhileConnected()
{
    string[] devices = ["マイク (Yeti Nano)", "ヘッドセット (USB Audio)"];
    return WinMmCapture.EffectiveDevice(null, devices, "マイク (Yeti Nano)") == "マイク (Yeti Nano)"
        && WinMmCapture.EffectiveDevice("ヘッドセット (USB Audio)", devices, "マイク (Yeti Nano)") == "ヘッドセット (USB Audio)"
        && WinMmCapture.EffectiveDevice("ヘッドセット (USB Audio)", ["マイク (Yeti Nano)"], "マイク (Yeti Nano)") == "マイク (Yeti Nano)"
        && WinMmCapture.EffectiveDevice(null, [], null) is null;
}

static TestOutcome DictationCaptureListsInputDevicesOnWindows()
{
    if (!OperatingSystem.IsWindows())
    {
        return TestOutcome.Skip("requires WinMM");
    }

    var devices = WinMmCapture.InputDevices();
    if (devices.Count == 0)
    {
        return TestOutcome.Skip("no input device is connected");
    }

    var effective = WinMmCapture.EffectiveDevice(null);
    var pinned = WinMmCapture.EffectiveDevice(devices[^1]);
    var missing = WinMmCapture.EffectiveDevice("voice-switch test device that is not connected");
    return effective is not null && devices.Contains(effective) && pinned == devices[^1] && missing == effective
        ? TestOutcome.Pass()
        : TestOutcome.Fail($"devices=[{string.Join(", ", devices)}] default={effective} pinned={pinned} missing={missing}");
}

static bool DictationWinMmNativeLayoutAndInputDataMessage() =>
    DictationWinMmUsesInputDataCallbackMessage()
    && WinMmCapture.WaveFormatSizeForTest() == 18
    && WinMmCapture.WaveHeaderSizeForTest() == 48;

static bool DictationWinMmUsesInputDataCallbackMessage() =>
    WinMmCapture.IsInputDataMessageForTest(0x3C0)
    && !WinMmCapture.IsInputDataMessageForTest(0x3BD);

static bool DictationWinMmDisposeWaitsForWorkerBeforeFreeingBuffers()
{
    var native = new FakeWaveInNative { BlockRequeue = true };
    var capture = WinMmCapture.OpenForTest(native);
    native.SignalOneBuffer();
    if (!native.RequeueEntered.Wait(TimeSpan.FromSeconds(2)))
    {
        return false;
    }

    var dispose = capture.DisposeAsync().AsTask();
    Thread.Sleep(100);
    var didNotResetOrFreeWhileWorkerBlocked = native.ResetCount == 0 && native.UnprepareCount == 0 && native.CloseCount == 0;
    native.ReleaseRequeue.Set();
    if (!dispose.Wait(TimeSpan.FromSeconds(2)))
    {
        return false;
    }

    return didNotResetOrFreeWhileWorkerBlocked
        && !native.AddBufferAfterFinalReset
        && !native.PrematureUnprepare
        && native.ResetCount == 1
        && native.UnprepareCount == 4
        && native.CloseCount == 1;
}

static bool DictationSampleStoreRejectsDiscontinuity()
{
    var store = new SampleStore();
    store.Append(0, [1, 2, 3]);
    try
    {
        store.Append(4, [5]);
        return false;
    }
    catch (InvalidOperationException)
    {
        return true;
    }
}

static bool DictationStaleRecognitionIsSafeError()
{
    var config = DictationConfig();
    var session = StartedSession(config, out var store);
    _ = session.Finish(FinishReason.FinishCommand, store.Copy);
    _ = session.Apply(Recognized(99, RecognitionExtent.ClosedUtterance, 21000, 22000, "遅延", false, Run("遅延", 21000, 22000)), store.Copy);
    return session.Events.Last().Reason == FinishReason.StaleRecognition;
}

static bool DictationWavBytesAreExact()
{
    var wav = Pcm16Wav.Encode([1, -2]);
    return Encoding.ASCII.GetString(wav, 0, 4) == "RIFF"
        && Encoding.ASCII.GetString(wav, 8, 4) == "WAVE"
        && BitConverter.ToInt32(wav, 24) == 16000
        && BitConverter.ToInt32(wav, 28) == 32000
        && BitConverter.ToInt16(wav, 32) == 2
        && BitConverter.ToInt16(wav, 34) == 16
        && Encoding.ASCII.GetString(wav, 36, 4) == "data"
        && BitConverter.ToInt32(wav, 40) == 4
        && BitConverter.ToInt16(wav, 44) == 1
        && BitConverter.ToInt16(wav, 46) == -2;
}

static bool DictationStrictWavParsingAndSourceContinuity()
{
    using var temp = RuntimeTemp();
    var wavPath = Path.Combine(temp.Dir, "input.wav");
    File.WriteAllBytes(wavPath, Pcm16Wav.Encode(Enumerable.Range(0, Segmenter.FrameLength * 2 + 17).Select(i => (short)i).ToArray()));
    var decoded = Pcm16Wav.DecodeStrict(new FileInfo(wavPath), Segmenter.FrameLength * 3);
    var capture = new WavPcmCapture(wavPath, paced: false);
    var frames = CollectFrames(capture).ToArray();
    var malformed = Path.Combine(temp.Dir, "bad.wav");
    File.WriteAllBytes(malformed, Encoding.ASCII.GetBytes("not a wav file"));
    var rejected = false;
    try
    {
        _ = Pcm16Wav.DecodeStrict(new FileInfo(malformed), Segmenter.FrameLength);
    }
    catch (InvalidDataException)
    {
        rejected = true;
    }

    return rejected
        && decoded.Length == Segmenter.FrameLength * 2 + 17
        && frames.Length == 3
        && frames[0].Start == 0
        && frames[1].Start == Segmenter.FrameLength
        && frames[2].Start == Segmenter.FrameLength * 2
        && frames[2].Samples.Length == 17;
}

static bool DictationSegmenterUsesPartialEofSampleDuration()
{
    var config = new VoiceSwitchConfig(["test"], null, "true", MaxSeconds: 2.5, HangoverMs: 300, PrerollMs: 0, MinSpeechMs: 300, VadRatio: 3, VadMinRMS: 0.005f);
    var shortSegmenter = new Segmenter(config);
    var fullSegmenter = new Segmenter(config);
    var loud = Enumerable.Repeat(0.2f, Segmenter.FrameLength).ToArray();

    for (var i = 0; i < 9; i++)
    {
        _ = shortSegmenter.Push(loud);
    }

    _ = shortSegmenter.Push([0.2f]);
    for (var i = 0; i < 10; i++)
    {
        _ = fullSegmenter.Push(loud);
    }

    var tooShort = shortSegmenter.Flush();
    var exact = fullSegmenter.Flush();
    return tooShort is null
        && exact is { Kind: "utterance" }
        && exact.Samples.Length == Segmenter.FrameLength * 10;
}

// Live failure 2026-10-04 18:35: ambient above vadMinRMS from the first frame read as speech forever, because the
// floor only adapts while quiet. The runtime rebases once SAPI hears no wake word in the over-cap head.
static bool DictationSegmenterRebasesFloorAfterSteadyNoiseFromFirstFrame()
{
    var config = new VoiceSwitchConfig(["test"], null, "true", MaxSeconds: 2.5, HangoverMs: 300, PrerollMs: 300, MinSpeechMs: 300, VadRatio: 3, VadMinRMS: 0.005f);
    var segmenter = new Segmenter(config);
    var noise = Enumerable.Repeat(0.01f, Segmenter.FrameLength).ToArray();
    var voice = Enumerable.Repeat(0.1f, Segmenter.FrameLength).ToArray();
    SegmenterEvent? head = null;
    var headAt = -1;
    for (var i = 0; i < 120 && head is null; i++)
    {
        head = segmenter.Push(noise);
        headAt = i;
    }

    var stillLocked = true;
    for (var i = 0; i < 30; i++)
    {
        stillLocked &= segmenter.Push(noise) is null && segmenter.LastWasSpeech;
    }

    segmenter.RebaseFloor();
    var quietAfter = 0;
    for (var i = 0; i < 12; i++)
    {
        _ = segmenter.Push(noise);
        quietAfter += segmenter.LastWasSpeech ? 0 : 1;
    }

    SegmenterEvent? wake = null;
    for (var i = 0; i < 12; i++)
    {
        _ = segmenter.Push(voice);
    }

    for (var i = 0; i < 11 && wake is null; i++)
    {
        wake = segmenter.Push(noise);
    }

    return head is { Kind: "head" }
        && headAt is >= 90 and <= 100
        && stillLocked
        && quietAfter == 12
        && wake is { Kind: "utterance" }
        && wake.Samples.Length >= Segmenter.FrameLength * 12;
}

static bool DictationRuntimeHearsWakeAfterLongSteadyNoise()
{
    var frames = new List<PcmFrame>();
    AddFrames(frames, 3, loud: false);
    AddFramesWithSample(frames, 150, 400);
    AddFrames(frames, 12, loud: true);
    AddFramesWithSample(frames, 40, 400);
    AddFrames(frames, 30, loud: false);
    var recognizer = new ScriptedDictationRecognizer(request => Task.FromResult(request.Extent == RecognitionExtent.PrefixHead
        ? new RecognizedUtterance(request.Id, request.Extent, request.Range, "", [])
        : Utterance(request, "wake")));
    var observer = new PhaseRecorder();
    var handoff = new RecordingDictationHandoff();
    var runtime = new WindowsDictationRuntime(DictationRuntimeTestConfig(startTimeoutMs: 300), new FixturePcmCapture(frames, [95, 96, 97, 175, 176]), recognizer, handoff, dryRun: true, observer);
    var code = RunWithCapturedConsole(runtime, TimeSpan.FromSeconds(5), out var output);
    return code == 0
        && recognizer.Requests.Count >= 2
        && recognizer.Requests[0].Extent == RecognitionExtent.PrefixHead
        && recognizer.Requests[0].Range.Length <= 3 * Segmenter.Rate
        && output.Contains("dictation vad: cap reached", StringComparison.Ordinal)
        && output.Contains("dictation vad: floor rebased", StringComparison.Ordinal)
        && handoff.Submissions.Count == 0
        && observer.Phases.SequenceEqual([DictationPhase.Waiting, DictationPhase.Idle]);
}

// Mac de4c434: steady room noise above a low floor opened an automatic session, ran it to maxSeconds without agreed words,
// and reopened it on the next frame, forever.
static (int Opened, int Handed, string Log) RunAutomaticOverRoomNoise(bool speechAfter)
{
    var frames = new List<PcmFrame>();
    void Add(int count, short value) => TestFrames.AddSquare(frames, count, value);
    Add(4, 0);
    // Six maxSeconds (3 s) of the same noise: one session, then none.
    Add(600, 400);
    if (speechAfter) { Add(70, 9000); Add(30, 0); }
    var config = new VoiceSwitchConfig(["wake"], "en-US", "unused", MaxSeconds: 2.5,
        HangoverMs: 120, PrerollMs: 60, MinSpeechMs: 90, VadMinRMS: 0.005f, StopWords: ["stop"],
        Dictation: new(EndSilenceMs: 240, MaxSeconds: 3, NoWakeWord: new(AutoIdle: true, MinHandoffMs: 0)));
    var handoff = new RecordingDictationHandoff();
    var recognizer = new ScriptedDictationRecognizer(request =>
        Task.FromResult(new RecognizedUtterance(request.Id, request.Extent, request.Range, "body", [new LexicalRun("body", request.Range)])));
    var delays = Enumerable.Range(0, frames.Count / 10).Select(i => i * 10).ToArray();
    var runtime = new WindowsDictationRuntime(config, new FixturePcmCapture(frames, delays), recognizer, handoff, false, new PhaseRecorder(),
        inputIdleSeconds: () => 4, wakeReading: value => value, micInUseBy: _ => null, voicedWindows: _ => 1,
        agreedCharacters: samples => Task.FromResult(samples.Any(sample => Math.Abs((int)sample) > 4000) ? 5 : 0));
    _ = RunWithCapturedConsole(runtime, TimeSpan.FromSeconds(30), out var output);
    var opened = output.Split('\n').Count(line => line.Contains("dictation session: automatic ", StringComparison.Ordinal)
        && line.Contains("range=", StringComparison.Ordinal) && !line.Contains("confirmed", StringComparison.Ordinal));
    return (opened, handoff.Submissions.Count, output);
}

static bool AutomaticNoiseAtMaxSecondsRebasesFloor()
{
    var (opened, handed, log) = RunAutomaticOverRoomNoise(speechAfter: false);
    return opened == 1 && handed == 0
        && log.Contains("dictation session: end reason=MaximumDuration", StringComparison.Ordinal)
        && log.Contains("dictation dropped: automatic audio had no agreed words", StringComparison.Ordinal)
        && log.Contains("dictation vad: floor rebased", StringComparison.Ordinal);
}

static bool AutomaticSpeechOpensAfterNoiseRebase()
{
    var (opened, handed, log) = RunAutomaticOverRoomNoise(speechAfter: true);
    return opened == 2 && handed == 1 && log.Contains("dictation vad: floor rebased", StringComparison.Ordinal);
}

// Live failure 2026-10-26 17:53-17:54: room noise kept every pause under the 300 ms hangover, so the utterance ran past the cap,
// only its head was recognized, and the stop word at its end was never heard; the session ran to maxSeconds.
static bool DictationRuntimeStopsOnStopWordAfterCap()
{
    var frames = new List<PcmFrame>();
    AddFrames(frames, 3, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 12, loud: false);
    AddFrames(frames, 120, loud: true);
    AddFrames(frames, 15, loud: false);
    AddFrames(frames, 60, loud: false);
    var closed = 0;
    var recognizer = new ScriptedDictationRecognizer(request => Task.FromResult(request.Extent == RecognitionExtent.PrefixHead
        ? Utterance(request, "body")
        : ++closed == 1
            ? Utterance(request, "wake-body")
            : new RecognizedUtterance(request.Id, request.Extent, request.Range, "入力ストップ",
                [Run("入力ストップ", request.Range.End - Segmenter.FrameLength * 13, request.Range.End - Segmenter.FrameLength * 10)])));
    var handoff = new RecordingDictationHandoff();
    var runtime = new WindowsDictationRuntime(DictationRuntimeTestConfig(), new FixturePcmCapture(frames, [26, 161]), recognizer, handoff, dryRun: true);
    var code = RunWithTimeout(runtime, TimeSpan.FromSeconds(5));
    var audio = handoff.Submissions.SingleOrDefault();
    var tail = recognizer.Requests.LastOrDefault(request => request.Extent == RecognitionExtent.ClosedUtterance);
    return code == 0
        && recognizer.Requests.Any(request => request.Extent == RecognitionExtent.PrefixHead)
        && tail is not null
        && tail.Range.End >= 147 * Segmenter.FrameLength
        && audio is { Reason: FinishReason.StandaloneStop }
        && audio.Range.End == tail.Range.End - Segmenter.FrameLength * 13;
}

static bool DelayedHeadBeforeTail(bool wakes)
{
    var frames = new List<PcmFrame>();
    AddFrames(frames, 120, loud: true);
    AddFrames(frames, 20, loud: false);
    var recognizer = new ScriptedDictationRecognizer(async request =>
    {
        if (request.Extent == RecognitionExtent.PrefixHead)
        {
            await Task.Delay(150);
            return Utterance(request, wakes ? "wake-body" : "body");
        }
        return Utterance(request, wakes ? "stop" : "wake-body");
    });
    var handoff = new RecordingDictationHandoff();
    var runtime = new WindowsDictationRuntime(DictationRuntimeTestConfig(), new FixturePcmCapture(frames), recognizer, handoff, dryRun: true);
    if (RunWithCapturedConsole(runtime, TimeSpan.FromSeconds(5), out var output) != 0) return false;
    if (!wakes) return handoff.Submissions.Count == 0 && !output.Contains("音声入力本文", StringComparison.Ordinal);
    return handoff.Submissions is [{ Reason: FinishReason.StandaloneStop } audio]
        && audio.Range.End == recognizer.Requests.Last().Range.Start + Segmenter.FrameLength;
}

static bool DictationRuntimeFinalizesBodyAtSyntheticEof()
{
    using var temp = RuntimeTemp();
    var wavPath = Path.Combine(temp.Dir, "eof.wav");
    var samples = new List<short>();
    samples.AddRange(Enumerable.Repeat((short)1, Segmenter.FrameLength * 3));
    samples.AddRange(Enumerable.Repeat((short)8000, Segmenter.FrameLength * 12));
    File.WriteAllBytes(wavPath, Pcm16Wav.Encode(samples.ToArray()));
    var recognizer = new ScriptedDictationRecognizer(request => Task.FromResult(new RecognizedUtterance(
        request.Id,
        request.Extent,
        request.Range,
        "音声入力本文",
        ImmutableArray.Create(
            Run("音声", request.Range.Start, request.Range.Start + Segmenter.FrameLength),
            Run("入力", request.Range.Start + Segmenter.FrameLength, request.Range.Start + Segmenter.FrameLength * 2),
            Run("本文", request.Range.Start + Segmenter.FrameLength * 4, request.Range.End)))));
    var handoff = new RecordingDictationHandoff();
    var runtime = new WindowsDictationRuntime(
        DictationRuntimeTestConfig(endSilenceMs: 5000),
        new WavPcmCapture(wavPath, paced: false),
        recognizer,
        handoff,
        dryRun: true);
    var code = RunWithTimeout(runtime, TimeSpan.FromSeconds(5));
    var audio = handoff.Submissions.SingleOrDefault();
    return code == 0
        && recognizer.Requests.Count == 1
        && audio is not null
        && audio.Reason == FinishReason.Silence
        && audio.Range.Start == recognizer.Requests[0].Range.Start + Segmenter.FrameLength * 4
        && audio.Range.End == recognizer.Requests[0].Range.End;
}

static bool DictationRuntimeKeepsPartialEofPcmRangeExact()
{
    using var temp = RuntimeTemp();
    var wavPath = Path.Combine(temp.Dir, "partial-eof.wav");
    var samples = new List<short>();
    samples.AddRange(Enumerable.Repeat((short)1, Segmenter.FrameLength * 3));
    samples.AddRange(Enumerable.Range(0, Segmenter.FrameLength * 12 + 1).Select(i => (short)(1000 + i)));
    File.WriteAllBytes(wavPath, Pcm16Wav.Encode(samples.ToArray()));
    var recognizer = new ScriptedDictationRecognizer(request => Task.FromResult(new RecognizedUtterance(
        request.Id,
        request.Extent,
        request.Range,
        "音声入力本文",
        ImmutableArray.Create(
            Run("音声", request.Range.Start, request.Range.Start + Segmenter.FrameLength),
            Run("入力", request.Range.Start + Segmenter.FrameLength, request.Range.Start + Segmenter.FrameLength * 2),
            Run("本文", request.Range.Start + Segmenter.FrameLength * 4, request.Range.End)))));
    var handoff = new RecordingDictationHandoff();
    var runtime = new WindowsDictationRuntime(
        DictationRuntimeTestConfig(endSilenceMs: 5000),
        new WavPcmCapture(wavPath, paced: false),
        recognizer,
        handoff,
        dryRun: true);
    var code = RunWithTimeout(runtime, TimeSpan.FromSeconds(5));
    var audio = handoff.Submissions.SingleOrDefault();
    var expectedStart = recognizer.Requests[0].Range.Start + Segmenter.FrameLength * 4;
    var expectedSamples = samples.Skip((int)expectedStart).Take(samples.Count - (int)expectedStart).ToArray();
    return code == 0
        && audio is not null
        && audio.Range == new SampleRange(expectedStart, samples.Count)
        && audio.Samples.SequenceEqual(expectedSamples);
}

static bool DictationLocalRecordingHandoffWritesByteExactBodies()
{
    using var temp = RuntimeTemp();
    var output = Path.Combine(temp.Dir, "out");
    var samples = ImmutableArray.Create<short>(1, -2, 300);
    var audio = new DictationAudio(Guid.NewGuid(), new SampleRange(100, 103), samples, FinishReason.StandaloneStop);
    var result = new LocalRecordingHandoff(output, "source.wav").SubmitAsync(audio, CancellationToken.None).GetAwaiter().GetResult();
    var wav = Directory.EnumerateFiles(output, "*.wav").Single();
    var metadata = Directory.EnumerateFiles(output, "*.json").Single();
    using var doc = System.Text.Json.JsonDocument.Parse(File.ReadAllText(metadata));
    var root = doc.RootElement;
    return result.Status == HandoffStatus.RecordedLocally
        && File.ReadAllBytes(wav).SequenceEqual(Pcm16Wav.Encode(samples.AsSpan()))
        && root.GetProperty("SourceStart").GetInt64() == 100
        && root.GetProperty("SourceEnd").GetInt64() == 103
        && root.GetProperty("SourcePcmSha256").GetString() == Pcm16Wav.Sha256Hex(samples.AsSpan())
        && root.GetProperty("FinishReason").GetString() == FinishReason.StandaloneStop.ToString();
}

static bool DictationLocalRecordingHandoffAllowsConsecutiveBodies()
{
    using var temp = RuntimeTemp();
    var output = Path.Combine(temp.Dir, "out");
    var handoff = new LocalRecordingHandoff(output);
    var first = handoff.SubmitAsync(new DictationAudio(Guid.NewGuid(), new SampleRange(0, 1), ImmutableArray.Create<short>(11)), CancellationToken.None).GetAwaiter().GetResult();
    Thread.Sleep(2);
    var second = handoff.SubmitAsync(new DictationAudio(Guid.NewGuid(), new SampleRange(2, 4), ImmutableArray.Create<short>(22, 33)), CancellationToken.None).GetAwaiter().GetResult();
    return first.Status == HandoffStatus.RecordedLocally
        && second.Status == HandoffStatus.RecordedLocally
        && Directory.EnumerateFiles(output, "*.wav").Count() == 2
        && Directory.EnumerateFiles(output, "*.json").Count() == 2;
}

static bool NoiseProcessorOffIsBitExact()
{
    var samples = ImmutableArray.Create<short>(short.MinValue, -123, 0, 123, short.MaxValue);
    var frames = new List<AnalysisFrame>();
    var processor = new NoiseProcessor(new NoiseReductionOptions(), frames.Add, 0.005);
    processor.Push(new PcmFrame(0, samples[..2]));
    processor.Push(new PcmFrame(2, samples[2..]));
    processor.Complete();
    processor.Complete();
    var rejected = false;
    try
    {
        processor.Push(new PcmFrame(samples.Length, ImmutableArray.Create<short>(1)));
    }
    catch (InvalidOperationException)
    {
        rejected = true;
    }

    var original = frames.SelectMany(item => item.Original).ToArray();
    var analysis = frames.SelectMany(item => item.Analysis).ToArray();
    return rejected
        && frames.Select(item => item.Start).SequenceEqual([0L, 2L])
        && original.SequenceEqual(samples)
        && analysis.SequenceEqual(samples);
}

static bool NoiseProcessorConservativeWolaPreservesUnityBoundaries()
{
    foreach (var length in new[] { 0, 1, 159, 160, 161, 319, 320, 321, 479, 480, 481, 960, 1237 })
    {
        var samples = SeededSamples(length, 0x12345678u);
        var output = RunNoiseProcessor(samples, [997], out _);
        if (output.Length != samples.Length || !WithinOneLsb(output, samples))
        {
            return false;
        }
    }

    var zero = ImmutableArray.CreateRange(Enumerable.Repeat((short)0, 481));
    return RunNoiseProcessor(zero, [17], out _).All(sample => sample == 0);
}

static bool NoiseProcessorCalibratedGainPreservesConjugates()
{
    var processor = new NoiseProcessor(new NoiseReductionOptions(NoiseReductionMode.ConservativeWiener), _ => { }, 0.005);
    var type = typeof(NoiseProcessor);
    var real = (double[])type.GetField("real", BindingFlags.Instance | BindingFlags.NonPublic)!.GetValue(processor)!;
    var imag = (double[])type.GetField("imag", BindingFlags.Instance | BindingFlags.NonPublic)!.GetValue(processor)!;
    var power = (double[])type.GetField("power", BindingFlags.Instance | BindingFlags.NonPublic)!.GetValue(processor)!;
    var noisePsd = (double[])type.GetField("noisePsd", BindingFlags.Instance | BindingFlags.NonPublic)!.GetValue(processor)!;
    var previousEnhancedPower = (double[])type.GetField("previousEnhancedPower", BindingFlags.Instance | BindingFlags.NonPublic)!.GetValue(processor)!;
    var previousGain = (double[])type.GetField("previousGain", BindingFlags.Instance | BindingFlags.NonPublic)!.GetValue(processor)!;
    type.GetField("calibrated", BindingFlags.Instance | BindingFlags.NonPublic)!.SetValue(processor, true);

    const int bin = 37;
    real[bin] = 3.0;
    imag[bin] = 2.0;
    real[NoiseProcessor.FftLength - bin] = 3.0;
    imag[NoiseProcessor.FftLength - bin] = -2.0;
    power[bin] = 2.0;
    noisePsd[bin] = 1.0;
    previousEnhancedPower[bin] = 4.0;

    type.GetMethod("ApplyGain", BindingFlags.Instance | BindingFlags.NonPublic)!.Invoke(processor, [false]);

    const double expectedGain = 3.88 / 4.88;
    var expectedHistory = expectedGain * expectedGain * power[bin];
    var conjugatesMatch = Math.Abs(real[bin] - real[NoiseProcessor.FftLength - bin]) < 1e-12
        && Math.Abs(imag[bin] + imag[NoiseProcessor.FftLength - bin]) < 1e-12
        && Math.Abs(previousGain[bin] - expectedGain) < 1e-12
        && Math.Abs(previousEnhancedPower[bin] - expectedHistory) < 1e-12;

    NoiseProcessor.FftForTest(real, imag, inverse: true);
    var imaginaryResidual = imag.Max(value => Math.Abs(value));
    return conjugatesMatch && imaginaryResidual < 1e-12;
}

static bool NoiseProcessorCalibratedOutputRemainsRealWaveform()
{
    var samples = new short[Segmenter.FrameLength * 95];
    for (var i = 0; i < samples.Length; i++)
    {
        samples[i] = (short)Math.Round(50 * Math.Sin(i * 2.0 * Math.PI / 47.0), MidpointRounding.AwayFromZero);
        if (i >= Segmenter.FrameLength * 70)
        {
            samples[i] = (short)Math.Round(samples[i] + 4000 * Math.Sin(i * 2.0 * Math.PI / 80.0), MidpointRounding.AwayFromZero);
        }
    }

    var frames = new List<AnalysisFrame>();
    var processor = new NoiseProcessor(new NoiseReductionOptions(NoiseReductionMode.ConservativeWiener), frames.Add, 0.005);
    for (var offset = 0; offset < samples.Length; offset += 777)
    {
        var count = Math.Min(777, samples.Length - offset);
        processor.Push(new PcmFrame(offset, samples.AsSpan(offset, count).ToArray().ToImmutableArray()));
    }

    processor.Complete();
    var output = frames.SelectMany(frame => frame.Analysis).ToArray();
    var original = frames.SelectMany(frame => frame.Original).ToArray();
    return processor.Status.Calibrated
        && processor.Status.Saturations == 0
        && output.Length == samples.Length
        && original.SequenceEqual(samples)
        && output.Skip(Segmenter.FrameLength * 75).Any(sample => sample != 0)
        && output.Skip(Segmenter.FrameLength * 75).Zip(samples.Skip(Segmenter.FrameLength * 75), (a, b) => a != b).Any(changed => changed);
}

static bool NoiseProcessorPartitionsAreStable()
{
    var samples = CalibratedPartitionSamples();
    var whole = RunNoiseProcessorFrames(samples, new[] { samples.Length }, out var wholeStatus);
    if (!wholeStatus.Calibrated)
    {
        return false;
    }

    foreach (var partitions in new[]
    {
        new[] { 1 },
        new[] { 7 },
        new[] { 159 },
        new[] { 160 },
        new[] { 320 },
        new[] { 480 },
        new[] { 997 },
        new[] { 1, 7, 159, 160, 320, 480, 997, 31 }
    })
    {
        var chunked = RunNoiseProcessorFrames(samples, partitions, out var status);
        if (!status.Calibrated || chunked.Count != whole.Count)
        {
            return false;
        }

        for (var i = 0; i < whole.Count; i++)
        {
            if (chunked[i].Start != whole[i].Start
                || !chunked[i].Original.SequenceEqual(whole[i].Original)
                || !chunked[i].Analysis.SequenceEqual(whole[i].Analysis))
            {
                return false;
            }
        }
    }

    return true;
}

static ImmutableArray<short> CalibratedPartitionSamples()
{
    var samples = new short[Segmenter.FrameLength * 170 + 37];
    for (var i = 0; i < samples.Length; i++)
    {
        var quiet = 70 * Math.Sin(i * 2.0 * Math.PI / 53.0);
        var speech = i >= Segmenter.FrameLength * 100 ? 4000 * Math.Sin(i * 2.0 * Math.PI / 101.0) : 0;
        samples[i] = (short)Math.Round(quiet + speech, MidpointRounding.AwayFromZero);
    }

    return samples.ToImmutableArray();
}

static bool NoiseProcessorHandlesHighAbsoluteIndexes()
{
    const long start = (long)int.MaxValue + 12345;
    const int impulseIndex = 777;
    var samples = Enumerable.Repeat((short)0, 2000).ToArray();
    samples[impulseIndex] = 20000;
    var frames = RunNoiseProcessorFrames(samples.ToImmutableArray(), new[] { 1, 997, 53 }, out var status, start);
    var original = frames.SelectMany(frame => frame.Original).ToArray();
    var analysis = frames.SelectMany(frame => frame.Analysis).ToArray();
    var starts = frames.Select(frame => frame.Start).ToArray();
    var maxIndex = 0;
    for (var i = 1; i < analysis.Length; i++)
    {
        if (Math.Abs(analysis[i]) > Math.Abs(analysis[maxIndex]))
        {
            maxIndex = i;
        }
    }

    return status.ProcessedSamples == samples.Length
        && status.InternalStateHighWaterSamples <= NoiseProcessor.InternalStateSampleBudget
        && starts.First() == start
        && starts.Last() == start + Segmenter.FrameLength * (starts.Length - 1L)
        && original.SequenceEqual(samples)
        && maxIndex == impulseIndex
        && Math.Abs(analysis[impulseIndex] - samples[impulseIndex]) <= 1;
}

static bool NoiseProcessorBoundsRetainedStateOnLongStreams()
{
    const int totalFrames = 10 * 60 * 16000 / Segmenter.FrameLength;
    var emitted = 0L;
    var rawUnchanged = true;
    var processor = new NoiseProcessor(new NoiseReductionOptions(NoiseReductionMode.ConservativeWiener), frame =>
    {
        for (var i = 0; i < frame.Original.Length; i++)
        {
            if (frame.Original[i] != LongStreamSample(frame.Start + i))
            {
                rawUnchanged = false;
            }
        }

        emitted += frame.Original.Length;
    }, 0.005);

    for (var frame = 0; frame < totalFrames; frame++)
    {
        var start = frame * Segmenter.FrameLength;
        var samples = Enumerable.Range(0, Segmenter.FrameLength)
            .Select(i => LongStreamSample(start + i))
            .ToImmutableArray();
        processor.Push(new PcmFrame(start, samples));
    }

    processor.Complete();
    var status = processor.Status;
    return rawUnchanged
        && emitted == (long)totalFrames * Segmenter.FrameLength
        && status.InternalStateHighWaterSamples <= NoiseProcessor.InternalStateSampleBudget
        && status.RetainedInputSamples <= NoiseProcessor.InternalStateSampleBudget
        && status.RetainedOlaSamples <= NoiseProcessor.InternalStateSampleBudget;
}

static bool NoiseProcessorImpulseIndexIsStable()
{
    foreach (var index in new[] { 0, 1, 159, 160, 161, 319, 320, 777, 959 })
    {
        var samples = Enumerable.Repeat((short)0, 1000).ToArray();
        samples[index] = 20000;
        var output = RunNoiseProcessor(samples.ToImmutableArray(), [37], out _);
        var maxIndex = 0;
        for (var i = 1; i < output.Length; i++)
        {
            if (Math.Abs(output[i]) > Math.Abs(output[maxIndex]))
            {
                maxIndex = i;
            }
        }

        if (maxIndex != index || Math.Abs(output[index] - samples[index]) > 1)
        {
            return false;
        }
    }

    return true;
}

static short LongStreamSample(long index) =>
    (short)Math.Round(60 * Math.Sin(index * 2.0 * Math.PI / 53.0), MidpointRounding.AwayFromZero);

static bool NoiseProcessorFftMatchesNaiveDftOracle()
{
    var real = new double[NoiseProcessor.FftLength];
    var imag = new double[NoiseProcessor.FftLength];
    for (var i = 0; i < 8; i++)
    {
        real[i] = i - 3;
        imag[i] = (i % 3) - 1;
    }

    var expected = NaiveDft(real, imag, inverse: false);
    NoiseProcessor.FftForTest(real, imag, inverse: false);
    for (var k = 0; k < 16; k++)
    {
        if (Math.Abs(real[k] - expected.Real[k]) > 1e-9 || Math.Abs(imag[k] - expected.Imag[k]) > 1e-9)
        {
            return false;
        }
    }

    NoiseProcessor.FftForTest(real, imag, inverse: true);
    for (var i = 0; i < 8; i++)
    {
        if (Math.Abs(real[i] - (i - 3)) > 1e-9 || Math.Abs(imag[i] - ((i % 3) - 1)) > 1e-9)
        {
            return false;
        }
    }

    return true;
}

static bool NoiseProcessorConservativeGainIsBounded()
{
    var samples = new short[Segmenter.FrameLength * 100];
    for (var i = 0; i < samples.Length; i++)
    {
        var quietNoise = (short)(((i * 1103515245 + 12345) >> 16) % 100);
        samples[i] = quietNoise;
        if (i >= Segmenter.FrameLength * 70)
        {
            samples[i] = (short)(quietNoise + 5000 * Math.Sin(i * 2.0 * Math.PI / 97.0));
        }
    }

    var output = RunNoiseProcessor(samples.ToImmutableArray(), [480], out var status);
    return status.Calibrated
        && status.Saturations == 0
        && output.Length == samples.Length
        && output.All(sample => sample >= short.MinValue && sample <= short.MaxValue)
        && output.Skip(Segmenter.FrameLength * 75).Zip(samples.Skip(Segmenter.FrameLength * 75), (a, b) => a != b).Any(changed => changed);
}

static bool DictationNoiseAnalysisNeverReplacesHandoffSource()
{
    var config = DictationRuntimeTestConfig() with
    {
        NoiseReduction = new NoiseReductionOptions(NoiseReductionMode.ConservativeWiener),
        Dictation = new DictationConfig(EndSilenceMs: 300, MaxSeconds: 10, StartTimeoutMs: 3000)
    };
    var frames = new List<PcmFrame>();
    AddNoiseCalibrationFrames(frames, 90);
    AddFrames(frames, 16, loud: true);
    AddFrames(frames, 20, loud: false);
    var source = frames.SelectMany(frame => frame.Samples).ToArray();
    var recognizer = new ScriptedDictationRecognizer(request => Task.FromResult(new RecognizedUtterance(
        request.Id,
        request.Extent,
        request.Range,
        "音声入力本文",
        ImmutableArray.Create(
            Run("音声", request.Range.Start, request.Range.Start + Segmenter.FrameLength),
            Run("入力", request.Range.Start + Segmenter.FrameLength, request.Range.Start + Segmenter.FrameLength * 2),
            Run("本文", request.Range.Start + Segmenter.FrameLength * 3, request.Range.End)))));
    var handoff = new RecordingDictationHandoff();
    var runtime = new WindowsDictationRuntime(config, new FixturePcmCapture(frames), recognizer, handoff, dryRun: true);
    var code = RunWithTimeout(runtime, TimeSpan.FromSeconds(5));
    var audio = handoff.Submissions.SingleOrDefault();
    var request = recognizer.Requests.SingleOrDefault();
    if (code != 0 || audio is null || request is null)
    {
        return false;
    }

    var requestOriginal = source.Skip((int)request.Range.Start).Take(request.Samples.Length).ToArray();
    var handoffOriginal = source.Skip((int)audio.Range.Start).Take(audio.Samples.Length).ToArray();
    return !request.Samples.SequenceEqual(requestOriginal)
        && audio.Samples.SequenceEqual(handoffOriginal);
}

static bool DictationNoiseOnLocalRecordingIsByteExact()
{
    using var temp = RuntimeTemp();
    var output = Path.Combine(temp.Dir, "out");
    var config = DictationRuntimeTestConfig() with
    {
        NoiseReduction = new NoiseReductionOptions(NoiseReductionMode.ConservativeWiener),
        Dictation = new DictationConfig(EndSilenceMs: 300, MaxSeconds: 10, StartTimeoutMs: 3000)
    };
    var frames = new List<PcmFrame>();
    AddNoiseCalibrationFrames(frames, 90);
    AddFrames(frames, 16, loud: true);
    AddFrames(frames, 20, loud: false);
    var source = frames.SelectMany(frame => frame.Samples).ToArray();
    var recognizer = new ScriptedDictationRecognizer(request => Task.FromResult(new RecognizedUtterance(
        request.Id,
        request.Extent,
        request.Range,
        "音声入力本文",
        ImmutableArray.Create(
            Run("音声", request.Range.Start, request.Range.Start + Segmenter.FrameLength),
            Run("入力", request.Range.Start + Segmenter.FrameLength, request.Range.Start + Segmenter.FrameLength * 2),
            Run("本文", request.Range.Start + Segmenter.FrameLength * 3, request.Range.End)))));
    var runtime = new WindowsDictationRuntime(config, new FixturePcmCapture(frames), recognizer, new LocalRecordingHandoff(output), dryRun: false);
    var code = RunWithTimeout(runtime, TimeSpan.FromSeconds(5));
    var request = recognizer.Requests.SingleOrDefault();
    var wav = Directory.Exists(output) ? Directory.EnumerateFiles(output, "*.wav").SingleOrDefault() : null;
    var metadata = Directory.Exists(output) ? Directory.EnumerateFiles(output, "*.json").SingleOrDefault() : null;
    if (code != 0 || request is null || wav is null || metadata is null)
    {
        return false;
    }

    using var doc = System.Text.Json.JsonDocument.Parse(File.ReadAllText(metadata));
    var root = doc.RootElement;
    var sourceStart = root.GetProperty("SourceStart").GetInt64();
    var sourceEnd = root.GetProperty("SourceEnd").GetInt64();
    var expected = source.Skip((int)sourceStart).Take((int)(sourceEnd - sourceStart)).ToArray();
    var recorded = Pcm16Wav.DecodeStrict(new FileInfo(wav), expected.Length + 1).ToArray();
    return !request.Samples.SequenceEqual(source.Skip((int)request.Range.Start).Take(request.Samples.Length))
        && recorded.SequenceEqual(expected)
        && root.GetProperty("SourcePcmSha256").GetString() == Pcm16Wav.Sha256Hex(expected.AsSpan())
        && root.GetProperty("OutputWavSha256").GetString() == Pcm16Wav.Sha256Hex(File.ReadAllBytes(wav));
}

static void AddNoiseCalibrationFrames(List<PcmFrame> frames, int count)
{
    for (var i = 0; i < count; i++)
    {
        var start = frames.Count * Segmenter.FrameLength;
        var samples = Enumerable.Range(0, Segmenter.FrameLength)
            .Select(j => (short)Math.Round(70 * Math.Sin((start + j) * 2.0 * Math.PI / 53.0), MidpointRounding.AwayFromZero))
            .ToImmutableArray();
        frames.Add(new PcmFrame(start, samples));
    }
}

static ImmutableArray<short> RunNoiseProcessor(ImmutableArray<short> samples, int[] partitions, out NoiseProcessorStatus status, long start = 0)
{
    var frames = RunNoiseProcessorFrames(samples, partitions, out status, start);
    return frames.SelectMany(item => item.Analysis).ToImmutableArray();
}

static List<AnalysisFrame> RunNoiseProcessorFrames(ImmutableArray<short> samples, int[] partitions, out NoiseProcessorStatus status, long start = 0)
{
    var frames = new List<AnalysisFrame>();
    var processor = new NoiseProcessor(new NoiseReductionOptions(NoiseReductionMode.ConservativeWiener), frames.Add, 0.005);
    processor.Reset(start);
    var offset = 0;
    var partitionIndex = 0;
    while (offset < samples.Length)
    {
        var size = Math.Min(partitions[partitionIndex % partitions.Length], samples.Length - offset);
        processor.Push(new PcmFrame(start + offset, samples.AsSpan(offset, size).ToArray().ToImmutableArray()));
        offset += size;
        partitionIndex++;
    }

    processor.Complete();
    status = processor.Status;
    return frames;
}

static ImmutableArray<short> SeededSamples(int length, uint seed)
{
    var values = new short[length];
    var state = seed == 0 ? 1u : seed;
    for (var i = 0; i < values.Length; i++)
    {
        state ^= state << 13;
        state ^= state >> 17;
        state ^= state << 5;
        values[i] = (short)((int)(state % 20001) - 10000);
    }

    return values.ToImmutableArray();
}

static bool WithinOneLsb(IReadOnlyList<short> actual, IReadOnlyList<short> expected)
{
    if (actual.Count != expected.Count)
    {
        return false;
    }

    for (var i = 0; i < actual.Count; i++)
    {
        if (Math.Abs(actual[i] - expected[i]) > 1)
        {
            return false;
        }
    }

    return true;
}

static (double[] Real, double[] Imag) NaiveDft(double[] real, double[] imag, bool inverse)
{
    var outputReal = new double[NoiseProcessor.FftLength];
    var outputImag = new double[NoiseProcessor.FftLength];
    var sign = inverse ? 1.0 : -1.0;
    for (var k = 0; k < NoiseProcessor.FftLength; k++)
    {
        for (var n = 0; n < NoiseProcessor.FftLength; n++)
        {
            var angle = sign * 2.0 * Math.PI * k * n / NoiseProcessor.FftLength;
            var cos = Math.Cos(angle);
            var sin = Math.Sin(angle);
            outputReal[k] += real[n] * cos - imag[n] * sin;
            outputImag[k] += real[n] * sin + imag[n] * cos;
        }
    }

    if (inverse)
    {
        for (var i = 0; i < outputReal.Length; i++)
        {
            outputReal[i] /= NoiseProcessor.FftLength;
            outputImag[i] /= NoiseProcessor.FftLength;
        }
    }

    return (outputReal, outputImag);
}

static bool DictationSyntheticCaptureCancellationDisposesSource()
{
    using var temp = RuntimeTemp();
    var wavPath = Path.Combine(temp.Dir, "long.wav");
    File.WriteAllBytes(wavPath, Pcm16Wav.Encode(Enumerable.Repeat((short)1, Segmenter.FrameLength * 40).ToArray()));
    var capture = new WavPcmCapture(wavPath, paced: true);
    var runtime = new WindowsDictationRuntime(
        DictationRuntimeTestConfig(),
        capture,
        new ScriptedDictationRecognizer(request => Task.FromResult(new RecognizedUtterance(request.Id, request.Extent, request.Range, "", []))),
        new RecordingDictationHandoff(),
        dryRun: true);
    using var cancel = new CancellationTokenSource(TimeSpan.FromMilliseconds(80));
    var code = runtime.RunAsync(cancel.Token).GetAwaiter().GetResult();
    return code == 0 && capture.DisposedForTest;
}

static bool DictationHandoffTranscribesAndDeletesWav()
{
    using var temp = RuntimeTemp();
    var root = Path.Combine(temp.Dir, "handoff");
    var recordings = Path.Combine(temp.Dir, "recordings");
    ProcessStartInfo? seen = null;
    var handoff = FakeSuperwhisper(root, recordings, psi =>
    {
        seen = psi;
        WriteSuperwhisperMeta(recordings, DateTimeOffset.UtcNow.ToUnixTimeSeconds().ToString(), """{"llmResult":"こんにちは"}""");
        return Process.GetCurrentProcess();
    });
    var audio = new DictationAudio(Guid.NewGuid(), new SampleRange(0, 2), ImmutableArray.Create<short>(1, 2));
    HandoffResult? result = null;
    var (_, output) = CaptureConsole(() => { result = SubmitHandoff(handoff, audio); return 0; });
    var wav = Path.Combine(root, $"{audio.SessionId:N}.wav");
    return result!.Status == HandoffStatus.Transcribed
        && output.Contains("dictation: 5 chars in ", StringComparison.Ordinal)
        && !File.Exists(wav)
        && seen!.ArgumentList.SequenceEqual(["superwhisper://file//" + Path.GetFullPath(wav)]);
}

static bool DictationHandoffRoutesResultText()
{
    using var temp = RuntimeTemp();
    var root = Path.Combine(temp.Dir, "handoff");
    var recordings = Path.Combine(temp.Dir, "recordings");
    Func<ProcessStartInfo, Process?> start = _ =>
    {
        WriteSuperwhisperMeta(recordings, DateTimeOffset.UtcNow.ToUnixTimeSeconds().ToString(), """{"llmResult":"dotfiles で変更をコミットして"}""");
        return Process.GetCurrentProcess();
    };
    var routed = new List<string>();
    var recording = new RegisteredSuperwhisperHandoff(root, recordings, start, delay: _ => Task.CompletedTask,
        onTranscribed: text => { routed.Add(text); return Task.FromResult(RouteResult.Sent); });
    var throwing = new RegisteredSuperwhisperHandoff(root, recordings, start, delay: _ => Task.CompletedTask,
        onTranscribed: _ => throw new InvalidOperationException("wsl.exe is missing"));
    var audio = new DictationAudio(Guid.NewGuid(), new SampleRange(0, 2), ImmutableArray.Create<short>(1, 2));
    HandoffResult? first = null;
    HandoffResult? second = null;
    var (_, output) = CaptureConsole(() =>
    {
        first = SubmitHandoff(recording, audio);
        second = SubmitHandoff(throwing, audio with { SessionId = Guid.NewGuid() });
        return 0;
    });
    return routed.SequenceEqual(["dotfiles で変更をコミットして"])
        && first!.Status == HandoffStatus.Transcribed
        && second!.Status == HandoffStatus.Transcribed
        && output.Contains("tmux: route failed: wsl.exe is missing", StringComparison.Ordinal);
}

static bool DictationHandoffKeepsWavWithoutResult()
{
    using var temp = RuntimeTemp();
    var root = Path.Combine(temp.Dir, "handoff");
    var recordings = Path.Combine(temp.Dir, "recordings");
    WriteSuperwhisperMeta(recordings, (DateTimeOffset.UtcNow.ToUnixTimeSeconds() - 60).ToString(), """{"result":"older run"}""");
    var launches = 0;
    var handoff = FakeSuperwhisper(root, recordings, _ => { launches++; return Process.GetCurrentProcess(); });
    var audio = new DictationAudio(Guid.NewGuid(), new SampleRange(0, 2), ImmutableArray.Create<short>(5, 6));
    HandoffResult? result = null;
    var (_, output) = CaptureConsole(() => { result = SubmitHandoff(handoff, audio); return 0; });
    var wav = Path.Combine(root, $"{audio.SessionId:N}.wav");
    return result!.Status == HandoffStatus.NoResult
        && launches == 1
        && result.Path == wav
        && output.Contains($"dictation: no superwhisper result within 30 s, kept {wav}", StringComparison.Ordinal)
        && Pcm16Wav.DecodeStrict(new FileInfo(wav), 100).SequenceEqual(audio.Samples);
}

// Superwhisper drops the first sentence of quiet speech behind the 300 ms preroll (voice-switch.log 2026-10-12, probes
// with the real app); the file it reads must start at most 120 ms before the first speech sample.
static bool DictationHandoffWavTrimsQuietHead()
{
    using var temp = RuntimeTemp();
    var root = Path.Combine(temp.Dir, "handoff");
    var recordings = Path.Combine(temp.Dir, "recordings");
    var handoff = FakeSuperwhisper(root, recordings, _ => Process.GetCurrentProcess());
    var quiet = Enumerable.Range(0, 4800).Select(i => (short)(i % 2 == 0 ? 20 : -20));
    var speech = Enumerable.Range(0, 8000).Select(i => (short)(i % 2 == 0 ? 3000 : -3000));
    var samples = quiet.Concat(speech).ToImmutableArray();
    var audio = new DictationAudio(Guid.NewGuid(), new SampleRange(0, samples.Length), samples);
    var (_, _) = CaptureConsole(() => { _ = SubmitHandoff(handoff, audio); return 0; });
    var written = Pcm16Wav.DecodeStrict(new FileInfo(Path.Combine(root, $"{audio.SessionId:N}.wav")), samples.Length + 1);
    var head = written.TakeWhile(sample => Math.Abs(sample) < 3000).Count();
    return head == 1920 && written.Skip(head).SequenceEqual(speech);
}

static bool WhisperHandoffKeepsSoftEdges()
{
    using var temp = RuntimeTemp();
    var root = Path.Combine(temp.Dir, "handoff");
    var handoff = FakeSuperwhisper(root, Path.Combine(temp.Dir, "recordings"), _ => Process.GetCurrentProcess());
    var frames = new List<PcmFrame>();
    TestFrames.AddSquare(frames, 40, 20);
    TestFrames.AddSquare(frames, 12, 4000);
    var bodyStart = frames.Count * Segmenter.FrameLength;
    var body = Enumerable.Range(0, 48000).Select(i => (short)((i is >= 16000 and < 32000 ? 1000 : 33) * (i % 2 == 0 ? 1 : -1))).ToArray();
    foreach (var block in body.Chunk(Segmenter.FrameLength))
        frames.Add(new(frames.Count * Segmenter.FrameLength, block.ToImmutableArray()));
    TestFrames.AddSquare(frames, 20, 20);
    var stop = frames.Count * Segmenter.FrameLength;
    TestFrames.AddSquare(frames, 12, 5000);
    TestFrames.AddSquare(frames, 20, 20);
    var recognizer = new ScriptedDictationRecognizer(request => Task.FromResult(request.Id == 1
        ? new RecognizedUtterance(request.Id, request.Extent, request.Range, "音声入力本文",
            [Run("音声入力", request.Range.Start, bodyStart), Run("本文", bodyStart, bodyStart + body.Length)])
        : new RecognizedUtterance(request.Id, request.Extent, request.Range, "入力ストップ",
            [Run("入力ストップ", stop, stop + 12 * Segmenter.FrameLength)])));
    var config = DictationRuntimeTestConfig() with { WhisperMode = true, MaxSeconds = 6 };
    var runtime = new WindowsDictationRuntime(config, new FixturePcmCapture(frames), recognizer, handoff, dryRun: false);
    if (RunWithTimeout(runtime, TimeSpan.FromSeconds(5)) != 0) return false;
    var wav = Directory.GetFiles(root, "*.wav").Single();
    var written = Pcm16Wav.DecodeStrict(new FileInfo(wav), frames.Count * Segmenter.FrameLength);
    return written.Length == body.Length + 2400 && written.Take(body.Length).SequenceEqual(body)
        && written.Skip(body.Length).All(sample => Math.Abs(sample) == 20);
}

static bool WhisperHandoffSkipsNoise()
{
    using var temp = RuntimeTemp();
    var root = Path.Combine(temp.Dir, "handoff");
    var sent = false;
    var handoff = FakeSuperwhisper(root, Path.Combine(temp.Dir, "recordings"), _ => { sent = true; return Process.GetCurrentProcess(); });
    var samples = new short[16000];
    Array.Fill(samples, (short)20, 8000, 8000);
    samples[9000] = 10000;
    var audio = new DictationAudio(Guid.NewGuid(), new SampleRange(0, samples.Length), samples.ToImmutableArray()) { WhisperRms = 30f / 32768 };
    var result = SubmitHandoff(handoff, audio);
    return !sent && result.Path is null && (!Directory.Exists(root) || !Directory.EnumerateFiles(root, "*.wav").Any());
}

static bool DictationHandoffRestoresFocusWhilePolling(int readyAfter)
{
    using var temp = RuntimeTemp();
    var recordings = Path.Combine(temp.Dir, "recordings");
    var targets = new List<nint>();
    var handoff = FakeSuperwhisper(Path.Combine(temp.Dir, "handoff"), recordings, _ => Process.GetCurrentProcess(), target =>
    {
        targets.Add(target);
        if (targets.Count == readyAfter)
        {
            WriteSuperwhisperMeta(recordings, DateTimeOffset.UtcNow.ToUnixTimeSeconds().ToString(), """{"result":"ok"}""");
        }
    });
    var result = SubmitHandoff(handoff, new DictationAudio(Guid.NewGuid(), new SampleRange(0, 1), ImmutableArray.Create<short>(1), Target: 0x1234));
    return result.Status == HandoffStatus.Transcribed
        && targets.Count == readyAfter
        && targets.All(target => target == 0x1234);
}

static TestOutcome SuperwhisperResultFixture()
{
    using var temp = RuntimeTemp();
    var recordings = Path.Combine(temp.Dir, "recordings");
    var path = Path.Combine(temp.Dir, "config.json");
    string[]? LoadModes(object preserveTranscriptModeNames)
    {
        File.WriteAllText(path, JsonSerializer.Serialize(new
        {
            wakeWords = new[] { "test" }, command = "wake", dictation = new { preserveTranscriptModeNames }
        }));
        return ConfigLoader.Load(path).Dictation!.PreserveTranscriptModeNames;
    }
    foreach (var invalid in new object[] { "整文", new object[] { "整文", 1 }, new string?[] { "整文", null } })
    {
        try { LoadModes(invalid); return TestOutcome.Fail("invalid cleanup mode names must be rejected"); }
        catch (InvalidDataException) { }
    }
    IReadOnlyDictionary<string, string>? LoadReplacements(string json)
    {
        File.WriteAllText(path, """{"wakeWords":["test"],"command":"wake","dictation":{"transcriptReplacements":""" + json + "}}");
        return ConfigLoader.Load(path).Dictation!.TranscriptReplacements;
    }
    if (LoadReplacements("""{"a":"x"}""") is not { Count: 1 } single || single["a"] != "x")
        return TestOutcome.Fail("the object form of transcriptReplacements is read as written");
    if (LoadReplacements("""[{"before":["a","b"],"after":"x"},{"before":"c","after":"y"},{"before":"c","after":"z"}]""") is not { Count: 3 } several
        || several["a"] != "x" || several["b"] != "x" || several["c"] != "z")
        return TestOutcome.Fail("the list form of transcriptReplacements reads one spoken form or several");
    foreach (var invalid in new[] { """{"a":["x"]}""", """[{"before":"a"}]""", """[{"after":"x"}]""", """[{"before":[1],"after":"x"}]""", """["a"]""", "\"a\"" })
    {
        try { LoadReplacements(invalid); return TestOutcome.Fail("invalid transcriptReplacements must be rejected: " + invalid); }
        catch (InvalidDataException) { }
    }
    var protectedModes = LoadModes(new[] { "整文", "自動整文", "", " " });
    foreach (var item in ParityFixture("superwhisper_result.json").EnumerateArray())
    {
        var result = item.GetProperty("result").GetString()!;
        var llmResult = item.GetProperty("llm").GetString()!;
        var modeName = item.GetProperty("modeName").GetString();
        WriteSuperwhisperMeta(recordings, "100", JsonSerializer.Serialize(new
        {
            duration = 3000, modeName, result, llmResult, languageModelProcessingTime = 200
        }));
        var replacements = item.TryGetProperty("replacements", out var map) ? map.Deserialize<Dictionary<string, string>>() : null;
        var retained = false;
        var normal = RegisteredSuperwhisperHandoff.FindResult(recordings, 100, waitForLlm: true, transcriptReplacements: replacements,
            onRetained: () => retained = true);
        var disabled = RegisteredSuperwhisperHandoff.FindResult(recordings, 100, waitForLlm: true,
            preserveTranscriptModeNames: [], onRetained: () => retained = true);
        if (disabled != normal) return TestOutcome.Fail("an empty list must preserve default behavior");
        if (retained) return TestOutcome.Fail("the default mode must not mark an original");
        var actual = RegisteredSuperwhisperHandoff.FindResult(recordings, 100, waitForLlm: true,
            preserveTranscriptModeNames: protectedModes, transcriptReplacements: replacements, onRetained: () => retained = true);
        if (normal != (llmResult.Length == 0 ? result : llmResult)
            || retained != item.GetProperty("keepOriginal").GetBoolean()
            || actual != (item.GetProperty("keepOriginal").GetBoolean() ? result : llmResult))
            return TestOutcome.Fail(item.GetProperty("name").GetString()!);
    }

    WriteSuperwhisperMeta(recordings, "101", """{"modeName":"整文","duration":3000,"result":"送らないで","llmResult":"送って"}""");
    if (RegisteredSuperwhisperHandoff.FindResult(recordings, 100, preserveTranscriptModeNames: ["", " "]) != "送って")
        return TestOutcome.Fail("blank names alone must leave protection disabled");
    if (RegisteredSuperwhisperHandoff.FindResult(recordings, 100, preserveTranscriptModeNames: protectedModes) is not null)
        return TestOutcome.Fail("two new recordings cannot be attributed to one handoff");
    WriteSuperwhisperMeta(recordings, "101", """{"modeName":"匿名化","duration":3000,"result":"内線1234","languageModelKey":"test"}""");
    if (RegisteredSuperwhisperHandoff.FindResult(recordings, 101, acceptPending: true, preserveTranscriptModeNames: protectedModes) is not null)
        return TestOutcome.Fail("an unfinished redaction cannot expose the original on timeout");
    WriteSuperwhisperMeta(recordings, "101", """{"modeName":"匿名化","duration":3000,"result":"内線1234","llmResult":"","languageModelProcessingTime":200}""");
    if (RegisteredSuperwhisperHandoff.FindResult(recordings, 101, acceptPending: true, preserveTranscriptModeNames: protectedModes) is not null)
        return TestOutcome.Fail("an empty redaction cannot expose the original");
    WriteSuperwhisperMeta(recordings, "101", """{"duration":3000,"result":"未確定"}""");
    if (RegisteredSuperwhisperHandoff.FindResult(recordings, 101, preserveTranscriptModeNames: protectedModes) is not null)
        return TestOutcome.Fail("an unknown mode cannot expose the original");
    WriteSuperwhisperMeta(recordings, "101", """{"modeName":"整文","duration":3000,"result":"原文"}""");
    var marked = false;
    if (RegisteredSuperwhisperHandoff.FindResult(recordings, 101, preserveTranscriptModeNames: protectedModes,
            onRetained: () => marked = true) != "原文" || marked)
        return TestOutcome.Fail("a single protected plain recording is deliverable");
    foreach (var extra in new[] { "\"languageModelProcessingTime\":200", "\"llmResult\":\"\"",
        "\"llmResult\":\"\",\"languageModelProcessingTime\":0", "\"llmResult\":\"\",\"languageModelProcessingTime\":true",
        "\"llmResult\":\"\",\"languageModelProcessingTime\":null" })
    {
        WriteSuperwhisperMeta(recordings, "101", $$"""{"modeName":"整文","duration":3000,"result":"原文",{{extra}}}""");
        _ = RegisteredSuperwhisperHandoff.FindResult(recordings, 101, preserveTranscriptModeNames: protectedModes,
            onRetained: () => marked = true);
        if (marked) return TestOutcome.Fail("no recovery prompt without an explicit empty rewrite and a finished model");
    }
    Directory.CreateDirectory(Path.Combine(recordings, "102"));
    if (RegisteredSuperwhisperHandoff.FindResult(recordings, 101, preserveTranscriptModeNames: protectedModes) is not null)
        return TestOutcome.Fail("an empty recording folder also prevents delivery");
    WriteSuperwhisperMeta(recordings, "102", "{");
    return Check(RegisteredSuperwhisperHandoff.FindResult(recordings, 101, preserveTranscriptModeNames: protectedModes) is null);
}

static bool SuperwhisperSwitchedAction()
{
    using var temp = RuntimeTemp();
    var recordings = Path.Combine(temp.Dir, "recordings");
    var modes = Directory.CreateDirectory(Path.Combine(temp.Dir, "modes")).FullName;
    File.WriteAllText(Path.Combine(modes, "safe.json"), """{"key":"safe","name":"匿名化","languageModelID":"model","autoPaste":false}""");
    File.WriteAllText(Path.Combine(modes, "plain.json"), """{"key":"plain","name":"そのまま"}""");
    var jsons = Directory.GetFiles(modes).Select(File.ReadAllText).ToArray();
    if (!SuperwhisperModes.UsesLanguageModel("safe", jsons, activeMode: "plain")
        || !SuperwhisperModes.UsesLanguageModel("plain", jsons, activeMode: "safe")) return false;
    var prefs = Path.Combine(temp.Dir, "prefs.json");
    File.WriteAllText(prefs, """{"activeMode":"plain"}""");
    var run = DateTimeOffset.UtcNow.ToUnixTimeSeconds().ToString();
    var sent = new List<string>();
    var ticks = 0;
    var handoff = new RegisteredSuperwhisperHandoff(Path.Combine(temp.Dir, "handoff"), recordings, info =>
    {
        var arg = info.ArgumentList[0];
        if (arg.Contains("mode?key=")) File.WriteAllText(prefs, JsonSerializer.Serialize(new { activeMode = arg.Split("key=")[1] }));
        else WriteSuperwhisperMeta(recordings, run, """{"modeName":"匿名化","duration":3000,"result":"内線1234"}""");
        return new Process();
    }, delay: _ =>
    {
        if (++ticks == 18) File.WriteAllText(prefs, """{"activeMode":"plain"}""");
        if (ticks == 22) WriteSuperwhisperMeta(recordings, run, """{"modeName":"匿名化","duration":3000,"result":"内線1234","llmResult":"非公開"}""");
        return Task.CompletedTask;
    }, post: (_, text, _) => { sent.Add(text); return Task.CompletedTask; },
        preferencesPath: prefs, modesDir: modes, preserveTranscriptModeNames: ["整文", "自動整文"]);
    var action = new WakeAction("test", ["test"], "https://example.invalid", SuperwhisperMode: "safe", TokenEnv: "TEST");
    var audio = new DictationAudio(Guid.NewGuid(), new SampleRange(0, 2), [1, 2], Action: action);
    var result = SubmitHandoff(handoff, audio);
    return result.Status == HandoffStatus.Transcribed && DictationHistory.Shared.Select(audio.SessionId) == "非公開"
        && sent.SequenceEqual(["非公開"]);
}

static bool SuperwhisperResultHandoff(bool replace = false, RouteResult? route = null, bool clear = false, bool automatic = false)
{
    using var temp = RuntimeTemp();
    var recordings = Path.Combine(temp.Dir, "recordings");
    var now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
    WriteSuperwhisperMeta(recordings, (now + 2).ToString(), """{"duration":3000,"llmResult":"以前の録音"}""");
    var modes = Directory.CreateDirectory(Path.Combine(temp.Dir, "modes"));
    var modeName = automatic ? "自動整文" : "整文";
    File.WriteAllText(Path.Combine(modes.FullName, "mode.json"),
        JsonSerializer.Serialize(new { key = "edit", name = modeName, languageModelID = "test", autoPaste = !automatic }));
    var prefs = Path.Combine(temp.Dir, "preferences.json");
    File.WriteAllText(prefs, """{"activeMode":"edit"}""");
    var ticks = 0;
    var routed = new List<string>();
    var handoff = new RegisteredSuperwhisperHandoff(Path.Combine(temp.Dir, "handoff"), recordings, _ =>
    {
        WriteSuperwhisperMeta(recordings, now.ToString(), """{"duration":3000,"result":"未確定"}""");
        return new Process();
    }, delay: _ =>
    {
        if (++ticks == 21)
        {
            if (clear) DictationHistory.Shared.Clear();
            if (replace) Directory.Move(Path.Combine(recordings, now.ToString()), Path.Combine(temp.Dir, "closed"));
            WriteSuperwhisperMeta(recordings, (replace ? now + 1 : now).ToString(),
                JsonSerializer.Serialize(new { modeName, duration = 3000, result = "送らないで", llmResult = "送って" }));
        }
        return Task.CompletedTask;
    }, onTranscribed: text => { routed.Add(text); return Task.FromResult(route ?? RouteResult.Sent); },
        preferencesPath: prefs, modesDir: modes.FullName, superwhisperMode: "edit",
        preserveTranscriptModeNames: ["整文", "自動整文"]);
    var audio = new DictationAudio(Guid.NewGuid(), new SampleRange(0, 2), [1, 2],
        Origin: automatic ? new WakeOrigin(WakeRule.AutoB, 4) : null);
    var result = SubmitHandoff(handoff, audio);
    if (automatic) return result.Status == HandoffStatus.Transcribed
        && DictationHistory.Shared.Select(audio.SessionId) == "送らないで" && routed.Count == 0;
    if (replace) return result.Status == HandoffStatus.NoResult && DictationHistory.Shared.Select(audio.SessionId) is null && routed.Count == 0;
    var history = DictationHistory.Shared;
    if (clear) return history.Snapshot().Count == 0 && routed.Count == 0;
    var entry = history.Snapshot().FirstOrDefault();
    if (entry?.Id != audio.SessionId || !entry.OriginalRetained || !entry.ShowsSavedIndicator) return false;
    history.Add(Guid.NewGuid(), "別の発話", audio.Wake);
    if (history.Snapshot().First().ShowsSavedIndicator || history.Select(audio.SessionId) != "送らないで") return false;
    history.Clear();
    return result.Status == HandoffStatus.Transcribed && history.Select(audio.SessionId) is null
        && routed.SequenceEqual(["送らないで"]);
}

static bool SuperwhisperFindResultPicksNewestNonEmpty()
{
    using var temp = RuntimeTemp();
    var recordings = Path.Combine(temp.Dir, "recordings");
    WriteSuperwhisperMeta(recordings, "100", """{"result":"old"}""");
    WriteSuperwhisperMeta(recordings, "105", """{"llmResult":"","result":"b"}""");
    WriteSuperwhisperMeta(recordings, "107", """{"llmResult":"half""");
    WriteSuperwhisperMeta(recordings, "abc", """{"result":"not a run"}""");
    return RegisteredSuperwhisperHandoff.FindResult(recordings, 103) == "b"
        && RegisteredSuperwhisperHandoff.FindResult(recordings, 99) == "b"
        && RegisteredSuperwhisperHandoff.FindResult(recordings, 108) is null
        && RegisteredSuperwhisperHandoff.FindResult(Path.Combine(temp.Dir, "missing"), 0) is null;
}

static bool SuperwhisperFindResultWaitsForLanguageModel()
{
    using var temp = RuntimeTemp();
    var recordings = Path.Combine(temp.Dir, "recordings");
    WriteSuperwhisperMeta(recordings, "200", """{"result":"raw","processingTime":900}""");
    var beforeLlm = RegisteredSuperwhisperHandoff.FindResult(recordings, 199, waitForLlm: true);
    var withoutWaiting = RegisteredSuperwhisperHandoff.FindResult(recordings, 199);
    WriteSuperwhisperMeta(recordings, "200", """{"result":"raw","llmResult":"整形済み","languageModelProcessingTime":1700}""");
    var afterLlm = RegisteredSuperwhisperHandoff.FindResult(recordings, 199, waitForLlm: true);
    WriteSuperwhisperMeta(recordings, "201", """{"result":"raw2","llmResult":"","languageModelProcessingTime":1200}""");
    var emptyLlm = RegisteredSuperwhisperHandoff.FindResult(recordings, 201, waitForLlm: true);
    return beforeLlm is null && withoutWaiting == "raw" && afterLlm == "整形済み" && emptyLlm == "raw2";
}

static bool DictationHandoffSweepsOldFiles()
{
    using var temp = RuntimeTemp();
    var root = Path.Combine(temp.Dir, "handoff");
    Directory.CreateDirectory(root);
    // The sweep deletes only names the handoff writes (<session GUID in N format>.wav).
    var old = Path.Combine(root, $"{Guid.NewGuid():N}.wav");
    var fresh = Path.Combine(root, "fresh.wav");
    File.WriteAllBytes(old, [1]);
    File.WriteAllBytes(fresh, [2]);
    File.SetLastWriteTimeUtc(old, DateTime.UtcNow.AddMinutes(-11));
    _ = new RegisteredSuperwhisperHandoff(root, Path.Combine(temp.Dir, "recordings"));
    return !File.Exists(old) && File.Exists(fresh);
}

static bool DictationHandoffSweepKeepsModeRestore()
{
    using var temp = RuntimeTemp();
    var root = Path.Combine(temp.Dir, "handoff");
    Directory.CreateDirectory(root);
    var old = Path.Combine(root, $"{Guid.NewGuid():N}.wav");
    var journal = Path.Combine(root, "mode-restore.json");
    File.WriteAllBytes(old, [1]);
    File.WriteAllText(journal, """{"Previous":"a","Temporary":"b"}""");
    var stamp = DateTime.UtcNow.AddMinutes(-11);
    File.SetLastWriteTimeUtc(old, stamp);
    File.SetLastWriteTimeUtc(journal, stamp);
    var prefs = Path.Combine(temp.Dir, "prefs.json");
    File.WriteAllText(prefs, """{"activeMode":"other"}""");
    var handoff = new RegisteredSuperwhisperHandoff(root, Path.Combine(temp.Dir, "recordings"), preferencesPath: prefs, delay: _ => Task.CompletedTask);
    if (File.Exists(old) || !File.Exists(journal)) return false;
    return handoff.RecoverAsync(CancellationToken.None).GetAwaiter().GetResult() && !File.Exists(journal);
}

static bool DictationJournalWriteAfterFailureStaysConfigured()
{
    using var temp = RuntimeTemp();
    var configured = Path.Combine(temp.Dir, "configured");
    var fallback = Path.Combine(temp.Dir, "fallback");
    Directory.CreateDirectory(configured);
    Directory.CreateDirectory(fallback);
    var stamp = new DateTimeOffset(2026, 11, 28, 12, 0, 0, TimeSpan.Zero);
    var dayFile = stamp.ToString("yyyy-MM-dd", System.Globalization.CultureInfo.InvariantCulture) + ".jsonl";
    var configuredFile = Path.Combine(configured, dayFile);
    var fallbackFile = Path.Combine(fallback, dayFile);
    // Force one failing write to the configured folder: a symlink at today's
    // path makes TryAppend refuse it, so the line goes to the fallback folder.
    // Linux FileShare locks do not reproduce Windows sharing violations, so a
    // symlink stands in for the locked file.
    var linkTarget = Path.Combine(temp.Dir, "link-target.jsonl");
    File.WriteAllText(linkTarget, "");
    File.CreateSymbolicLink(configuredFile, linkTarget);
    var journal = DictationJournal.Open(configured, _ => { }, JournalPlatform.Windows, defaultDirectory: fallback);
    journal.Append(new JournalEntry(Guid.NewGuid(), stamp, "first line", "ウェイク", null, null));
    File.Delete(configuredFile);
    journal.Append(new JournalEntry(Guid.NewGuid(), stamp.AddMinutes(1), "second line", "ウェイク", null, null));
    return File.Exists(configuredFile)
        && File.ReadAllText(configuredFile).Contains("second line", StringComparison.Ordinal)
        && File.Exists(fallbackFile)
        && File.ReadAllText(fallbackFile).Contains("first line", StringComparison.Ordinal);
}

static bool RuntimeLaunchesSuperwhisperForConsecutiveDictations()
{
    using var temp = RuntimeTemp();
    var root = Path.Combine(temp.Dir, "handoff");
    var recordings = Path.Combine(temp.Dir, "recordings");
    var launches = 0;
    var handoff = FakeSuperwhisper(root, recordings, _ =>
    {
        var run = Interlocked.Increment(ref launches);
        WriteSuperwhisperMeta(recordings, (DateTimeOffset.UtcNow.ToUnixTimeSeconds() + run).ToString(), $$"""{"result":"run {{run}}"}""");
        return Process.GetCurrentProcess();
    });
    var recognize = TwoDictationRecognizer();
    // The second dictation must arrive after the first handoff finished, or the runtime drops it by design.
    var recognizer = new ScriptedDictationRecognizer(async request =>
    {
        if (request.Id == 3)
        {
            while (Volatile.Read(ref launches) == 0 || Directory.EnumerateFiles(root, "*.wav").Any()) await Task.Delay(10);
            await Task.Delay(100);
        }

        return await recognize.RecognizeAsync(request, CancellationToken.None);
    });
    var runtime = new WindowsDictationRuntime(DictationRuntimeTestConfig(endSilenceMs: 5000), new WavPcmCapture(TwoDictationWav(temp.Dir), paced: false), recognizer, handoff, dryRun: false);
    var code = RunWithCapturedConsole(runtime, TimeSpan.FromSeconds(10), out var output);
    return code == 0
        && launches == 2
        && output.Split('\n').Count(line => line.Contains("dictation handoff: Transcribed")) == 2
        && !Directory.EnumerateFiles(root, "*.wav").Any();
}

static bool DictationHandoffRejectsUnsupportedIntakePath()
{
    using var temp = RuntimeTemp();
    var launches = 0;
    var root = Path.Combine(temp.Dir, "sp ace#%日本語");
    var handoff = FakeSuperwhisper(root, Path.Combine(temp.Dir, "recordings"), _ => { launches++; return Process.GetCurrentProcess(); });
    var result = SubmitHandoff(handoff, new DictationAudio(Guid.NewGuid(), new SampleRange(0, 3), ImmutableArray.Create<short>(1, 2, 3)));
    return result.Status == HandoffStatus.FailedBeforeDispatch
        && launches == 0
        && !Directory.Exists(root)
        && result.Message.Contains("ASCII path", StringComparison.Ordinal);
}

static bool DictationHandoffRootFallsBackToIntakeSafePath()
{
    using var temp = RuntimeTemp();
    var ascii = Path.Combine(temp.Dir, "handoff");
    var profile = Path.Combine(temp.Dir, "Jöhn Smith", "handoff");
    var shortName = Path.Combine(temp.Dir, "JHNSMI~1", "handoff");
    var shared = Path.Combine(temp.Dir, "shared", "S-1-5-21-1");
    var asked = new List<string>();
    var kept = RegisteredSuperwhisperHandoff.DecideRoot(ascii, path => { asked.Add(path); return null; }, shared).Path;
    var shortened = RegisteredSuperwhisperHandoff.DecideRoot(profile, path => { asked.Add(path); return shortName; }, shared).Path;
    var unsafeShort = RegisteredSuperwhisperHandoff.DecideRoot(profile, _ => Path.Combine(temp.Dir, "Jöhn~1"), shared).Path;
    var noShort = RegisteredSuperwhisperHandoff.DecideRoot(profile, _ => null, shared).Path;
    return kept == ascii
        && shortened == shortName
        && asked.SequenceEqual([profile])
        && Directory.Exists(profile)
        && unsafeShort == shared
        && noShort == shared
        && Directory.Exists(shared);
}

static TestOutcome DictationHandoffRootResolvesOnWindows()
{
    if (!OperatingSystem.IsWindows())
    {
        return TestOutcome.Skip("requires native Windows short names and ACLs");
    }

    using var temp = RuntimeTemp();
    var profile = Path.Combine(temp.Dir, "sp ace 日本", "handoff");
    var shared = Path.Combine(temp.Dir, "shared", "S-1-5-21-1");
    var root = RegisteredSuperwhisperHandoff.DecideRoot(profile, RegisteredSuperwhisperHandoff.ShortPath, shared).Path;
    var handoff = FakeSuperwhisper(root, Path.Combine(temp.Dir, "recordings"), _ => Process.GetCurrentProcess());
    var result = SubmitHandoff(handoff, new DictationAudio(Guid.NewGuid(), new SampleRange(0, 3), ImmutableArray.Create<short>(1, 2, 3)));
    return root != profile && result.Status != HandoffStatus.FailedBeforeDispatch
        ? TestOutcome.Pass()
        : TestOutcome.Fail($"root={root} status={result.Status} {result.Message}");
}

static bool DictationHandoffLaunchFailureDeletesWav()
{
    using var temp = RuntimeTemp();
    var root = Path.Combine(temp.Dir, "handoff");
    var handoff = FakeSuperwhisper(root, Path.Combine(temp.Dir, "recordings"), _ => throw new InvalidOperationException("boom"));
    var result = SubmitHandoff(handoff, new DictationAudio(Guid.NewGuid(), new SampleRange(0, 2), ImmutableArray.Create<short>(1, 2)));
    return result.Status == HandoffStatus.FailedBeforeDispatch
        && result.Message == "boom"
        && !Directory.EnumerateFileSystemEntries(root).Any();
}


static bool SuperwhisperModeResolvePrefersKeyOverName()
{
    var modes = new[]
    {
        """{"key":"new-mode-1","name":"voice_switch","autoPaste":false}""",
        """{"key":"default","name":"Default"}""",
        """{"key":"other","name":"new-mode-1"}""",
    };
    return SuperwhisperModes.ResolveKey("new-mode-1", modes) == "new-mode-1"
        && SuperwhisperModes.ResolveKey("voice_switch", modes) == "new-mode-1"
        && SuperwhisperModes.ResolveKey("VOICE_SWITCH", modes) == "new-mode-1"
        && SuperwhisperModes.ResolveKey("missing", modes) is null
        && SuperwhisperModes.ActiveMode("""{"activeMode":"default"}""") == "default"
        && SuperwhisperModes.ActiveMode("""{"activeMode":""}""") is null
        && SuperwhisperModes.ActiveMode(null) is null
        && SuperwhisperModes.ActiveMode("{not json") is null;
}

static bool SuperwhisperModeDecidePastesOnlyWhenNotRouted() =>
    SuperwhisperModes.Decide(modeRequested: true, RouteDisposition.Sent) == DictationDelivery.Pane
    && SuperwhisperModes.Decide(modeRequested: true, RouteDisposition.NotRouted) == DictationDelivery.Paste
    && SuperwhisperModes.Decide(modeRequested: true, RouteDisposition.SendFailed) == DictationDelivery.Paste
    && SuperwhisperModes.Decide(modeRequested: false, RouteDisposition.NotRouted) == DictationDelivery.Superwhisper
    && SuperwhisperModes.Decide(modeRequested: false, RouteDisposition.SendFailed) == DictationDelivery.Superwhisper
    && SuperwhisperModes.Decide(modeRequested: false, RouteDisposition.Sent) == DictationDelivery.Pane;

static bool SuperwhisperModeDecideDoesNotPasteAfterNoBodySkip()
{
    // Pane matched + null body must not become Paste of the full dictation.
    var skipped = PaneRoute.RequireSendBody(new RouteDecision("%2", "unique hit"), null);
    var disposition = PaneRoute.Disposition(skipped, sent: false).Disposition;
    return disposition == RouteDisposition.SkippedNoBody
        && SuperwhisperModes.Decide(modeRequested: true, disposition) == DictationDelivery.Pane
        && SuperwhisperModes.Decide(modeRequested: false, disposition) == DictationDelivery.Pane;
}

static bool ConfigLoadsOptionalSuperwhisperMode()
{
    using var temp = RuntimeTemp();
    var withMode = Path.Combine(temp.Dir, "with.json");
    var withoutMode = Path.Combine(temp.Dir, "without.json");
    File.WriteAllText(withMode, """
    {
      "wakeWords": ["音声入力"],
      "command": "wake",
      "dictation": {
        "recordingsDir": "rec",
        "superwhisperMode": "voice_switch"
      }
    }
    """);
    File.WriteAllText(withoutMode, """
    {
      "wakeWords": ["音声入力"],
      "command": "wake",
      "dictation": { "recordingsDir": "rec" }
    }
    """);
    var loaded = ConfigLoader.Load(withMode);
    var plain = ConfigLoader.Load(withoutMode);
    return loaded.Dictation!.SuperwhisperMode == "voice_switch"
        && plain.Dictation!.SuperwhisperMode is null;
}

static bool ConfigLoadsDedicatedStopRecognizer()
{
    using var temp = RuntimeTemp();
    string Write(string name, string json)
    {
        var path = Path.Combine(temp.Dir, name);
        File.WriteAllText(path, json);
        return path;
    }

    var on = ConfigLoader.Load(Write("on.json", """
    {
      "wakeWords": ["音声入力"],
      "command": "wake",
      "dictation": {
        // Windows only
        "dedicatedStopRecognizer": true
      }
    }
    """));
    var off = ConfigLoader.Load(Write("off.json", """
    {
      "wakeWords": ["音声入力"],
      "command": "wake",
      "dictation": { "dedicatedStopRecognizer": false }
    }
    """));
    var absent = ConfigLoader.Load(Write("absent.json", """
    {
      "wakeWords": ["音声入力"],
      "command": "wake",
      "dictation": { "recordingsDir": "rec" }
    }
    """));
    return on.Dictation!.DedicatedStopRecognizer
        && !off.Dictation!.DedicatedStopRecognizer
        && !absent.Dictation!.DedicatedStopRecognizer
        && new DictationConfig().DedicatedStopRecognizer == false;
}

static bool ConfigLoadsEchoCancellation()
{
    using var temp = RuntimeTemp();
    VoiceSwitchConfig Load(string name, string dictation)
    {
        var path = Path.Combine(temp.Dir, name);
        File.WriteAllText(path, $$"""{ "wakeWords": ["音声入力"], "command": "wake", "dictation": {{dictation}} }""");
        return ConfigLoader.Load(path);
    }

    return Load("on.json", """{ "echoCancellation": true }""").Dictation!.EchoCancellation != false
        && Load("off.json", """{ "echoCancellation": false }""").Dictation!.EchoCancellation == false
        && Load("absent.json", """{ "recordingsDir": "rec" }""").Dictation!.EchoCancellation != false;
}

// 48 kHz stereo and 44.1 kHz mono both come out as 16 kHz mono at the same level, so 30 ms is one segmenter frame.
static bool EchoCancelledDownsamplerKeepsRateAndLevel()
{
    bool Check(int rate, int channels)
    {
        var input = new float[rate * channels];
        for (var i = 0; i < rate; i++)
            for (var c = 0; c < channels; c++) input[i * channels + c] = 0.5f;
        var output = new List<short>();
        new EchoCancelledCapture.Downsampler(rate).Push(input, channels, output);
        return Math.Abs(output.Count - Segmenter.Rate) <= 1 && output.All(s => Math.Abs(s - 16384) <= 1);
    }

    return Check(48000, 2) && Check(44100, 1);
}

static bool DedicatedStopScriptStaysOnItsOwnEngine()
{
    var script = (string)typeof(SpeechPowerShellDictationRecognizer)
        .GetField("Script", BindingFlags.NonPublic | BindingFlags.Static)!
        .GetValue(null)!;
    var dedicated = script.IndexOf("private void RunDedicatedStop", StringComparison.Ordinal);
    var next = script.IndexOf("private void OnTailRecognized", StringComparison.Ordinal);
    if (dedicated < 0 || next <= dedicated)
    {
        return false;
    }

    var body = script.Substring(dedicated, next - dedicated);
    return script.Contains("VOICE_SWITCH_DEDICATED_STOP", StringComparison.Ordinal)
        && script.Contains("VOICE_SWITCH_STOP_MIN_CONFIDENCE", StringComparison.Ordinal)
        && script.Contains("tailStopStart=$collector.TailStopStart", StringComparison.Ordinal)
        && script.Contains("tailStopEnd=$collector.TailStopEnd", StringComparison.Ordinal)
        && body.Contains("AppendWildcard()", StringComparison.Ordinal)
        && body.Contains("new Choices(stopWords)", StringComparison.Ordinal)
        && !body.Contains("DictationGrammar", StringComparison.Ordinal)
        && !body.Contains("?.", StringComparison.Ordinal)
        && !body.Contains("out var", StringComparison.Ordinal)
        && !script.Contains("$\"", StringComparison.Ordinal);
}

static bool ConfigLoadsWindowsActions()
{
    const string uuid = "alter://action/26B00BAB-5655-4581-BCA0-F3880E746CC9";
    static string WithActions(string actions) =>
        $$$"""{"wakeWords":["音声入力"],"command":"wake","windows":{"actions":[{{{actions}}}]}}""";
    using var temp = RuntimeTemp();
    VoiceSwitchConfig Load(string json)
    {
        var path = Path.Combine(temp.Dir, $"{Guid.NewGuid():N}.json");
        File.WriteAllText(path, json);
        return ConfigLoader.Load(path);
    }

    var plain = Load("""{"wakeWords":["音声入力"],"command":"wake"}""");
    var action = Load(WithActions($$"""{"name":"progress","wakeWords":["progress","プログレス"],"url":"{{uuid}}"}""")).Windows?.Actions?.Single();
    var moded = Load(WithActions($$"""{"name":"p","wakeWords":["p"],"url":"{{uuid}}","superwhisperMode":"input-voice-switch"}""")).Windows!.Actions!.Single();
    return plain.Windows?.Actions is null
        && action is { Name: "progress", Url: uuid, SuperwhisperMode: null }
        && action.WakeWords.SequenceEqual(["progress", "プログレス"])
        && moded.SuperwhisperMode == "input-voice-switch"
        && Rejects(WithActions("""{"name":"a","wakeWords":["x"],"url":"file:///tmp/a"}"""), "windows.actions[0].url")
        && Rejects(WithActions("""{"name":"a","wakeWords":["x"],"url":""}"""), "windows.actions[0].url")
        && Rejects(WithActions("""{"name":"a","wakeWords":["x"],"url":"alter://a b"}"""), "windows.actions[0].url")
        && Rejects(WithActions("""{"name":"a","wakeWords":["x"],"url":"alter://a%2"}"""), "windows.actions[0].url")
        && Rejects(WithActions("""{"name":"a","wakeWords":["x"],"url":"alter://"}"""), "windows.actions[0].url")
        && Rejects(WithActions($$"""{"name":"a","wakeWords":[],"url":"{{uuid}}"}"""), "windows.actions[0].wakeWords");
}

static bool WakeActionUrlCarriesInput()
{
    const string uuid = "alter://action/26B00BAB-5655-4581-BCA0-F3880E746CC9";
    static string[] InputValues(string url) =>
        url[(url.IndexOf('?') + 1)..].Split('&').Where(item => item.StartsWith("input=", StringComparison.Ordinal)).Select(item => item["input=".Length..]).ToArray();
    const string sentence = "今日 a&b=c+d#e?f";
    var built = new WakeAction("progress", ["progress"], uuid).InputUrl(sentence);
    var rebuilt = new WakeAction("p", ["p"], uuid + "?input=Sample%20text&k=v").InputUrl("new");
    return InputValues(built) is [var value]
        && Uri.UnescapeDataString(value) == sentence
        && built.IndexOfAny(['&', '+', '#', ' ']) < 0
        && new WakeAction("p", ["p"], uuid).InputUrl("!*'()") == uuid + "?input=%21%2A%27%28%29"
        && InputValues(rebuilt).SequenceEqual(["new"])
        && rebuilt == uuid + "?k=v&input=new";
}

static bool DictationActionWakeSelectsAction()
{
    var progress = new WakeAction("progress", ["プログレス"], "alter://action/1");
    var memo = new WakeAction("memo", ["音声入力メモ"], "alter://action/2");
    var config = DictationConfig() with { Windows = new WindowsActions([memo, progress]) };
    var store = StoreWithRamp(0, 40000);

    var leading = new DictationSession(config);
    leading.Apply(Recognized(1, RecognitionExtent.PrefixHead, 0, 20000, "プログレス今日は", false, Run("プログレス", 0, 4000), Run("今日は", 6000, 20000)), store.Copy);
    var leadingAudio = leading.Finish(FinishReason.Silence, store.Copy);

    var bare = new DictationSession(config);
    bare.Apply(Recognized(2, RecognitionExtent.ClosedUtterance, 0, 8000, "プログレス", false, Run("プログレス", 0, 8000)), store.Copy);
    var bareWaiting = bare.IsAwaitingBody && bare.Action == progress;
    bare.Apply(Recognized(3, RecognitionExtent.ClosedUtterance, 12000, 20000, "プログレス今日は", false, Run("プログレス", 12000, 15000), Run("今日は", 16000, 20000)), store.Copy);

    var byMemo = new DictationSession(config);
    byMemo.Apply(Recognized(4, RecognitionExtent.PrefixHead, 0, 20000, "音声入力メモ今日", false, Run("音声入力", 0, 4000), Run("メモ", 4000, 6000), Run("今日", 8000, 20000)), store.Copy);

    var probe = new DictationSession(config);
    probe.Apply(new RecognizedUtterance(5, RecognitionExtent.Probe, new SampleRange(0, 8000), "プログレス", [Run("プログレス", 0, 5000)], TailSilenceSamples: 3000), store.Copy);

    return leadingAudio is { Action: var a, Range: var r } && a == progress && r == new SampleRange(6000, 20000)
        && bareWaiting && bare.IsActive && bare.PendingBody == new SampleRange(16000, 20000)
        && byMemo.IsActive && byMemo.Action == memo && byMemo.PendingBody?.Start == 8000
        && !probe.IsActive && probe.IsAwaitingBody && probe.Action == progress;
}

static bool ProbeActionWakeOpensActionWait()
{
    var progress = new WakeAction("progress", ["プログレス"], "alter://action/1");
    var config = DictationConfig() with { Windows = new WindowsActions([progress]) };
    var store = StoreWithRamp(0, 20000);
    var waiting = new DictationSession(config);
    waiting.Apply(new RecognizedUtterance(1, RecognitionExtent.Probe, new SampleRange(0, 8000), "プログレス", [Run("プログレス", 0, 5000)], TailSilenceSamples: 2400), store.Copy);
    var opened = waiting.IsAwaitingBody && !waiting.IsActive && waiting.Action == progress;
    var silent = new DictationSession(config);
    silent.Apply(new RecognizedUtterance(2, RecognitionExtent.Probe, new SampleRange(0, 8000), "プログレス", [Run("プログレス", 0, 5000)], TailSilenceSamples: 0), store.Copy);
    return opened && !silent.IsActive && !silent.IsAwaitingBody;
}

static bool ProbeActionWakeKeepsPrefixGap()
{
    var store = StoreWithRamp(0, 30000);
    RecognizedUtterance Probe(long id, string text, long tail, params LexicalRun[] runs) =>
        new(id, RecognitionExtent.Probe, new SampleRange(0, 8000), text, runs.ToImmutableArray(), TailSilenceSamples: tail);
    var first = new VoiceSwitchConfig(["音声"], "ja_JP", "wake", Dictation: DictationConfig().Dictation, Windows: new WindowsActions([new WakeAction("long", ["音声入力"], "alter://a")]));
    var shortBare60 = new DictationSession(first);
    shortBare60.Apply(Probe(1, "音声", 960, Run("音声", 0, 3000)), store.Copy);
    var shortBare150 = new DictationSession(first);
    shortBare150.Apply(Probe(2, "音声", 2400, Run("音声", 0, 3000)), store.Copy);
    var midPrefix = new DictationSession(first);
    midPrefix.Apply(Probe(3, "音声入", 2400, Run("音声", 0, 2000), Run("入", 2000, 3000)), store.Copy);
    var longBare60 = new DictationSession(first);
    longBare60.Apply(Probe(4, "音声入力", 960, Run("音声入力", 0, 4000)), store.Copy);
    var second = new VoiceSwitchConfig(["音声入力"], "ja_JP", "wake", Dictation: DictationConfig().Dictation, Windows: new WindowsActions([new WakeAction("short", ["音声"], "alter://b")]));
    var short60 = new DictationSession(second);
    short60.Apply(Probe(5, "音声", 960, Run("音声", 0, 3000)), store.Copy);
    var short150 = new DictationSession(second);
    short150.Apply(Probe(6, "音声", 2400, Run("音声", 0, 3000)), store.Copy);
    var long60 = new DictationSession(second);
    long60.Apply(Probe(7, "音声入力", 960, Run("音声入力", 0, 4000)), store.Copy);
    return !shortBare60.IsAwaitingBody && !shortBare60.IsActive
        && shortBare150.IsAwaitingBody && shortBare150.Action is null
        && !midPrefix.IsAwaitingBody && !midPrefix.IsActive
        && longBare60.IsAwaitingBody && longBare60.Action?.Name == "long"
        && !short60.IsAwaitingBody && !short60.IsActive
        && short150.IsAwaitingBody && short150.Action?.Name == "short"
        && long60.IsAwaitingBody && long60.Action is null;
}

static bool ProbeActionWakeIgnoresFuzzyReading()
{
    var config = new VoiceSwitchConfig(["音声入力"], "ja_JP", "wake", Dictation: DictationConfig().Dictation, Windows: new WindowsActions([new WakeAction("hairu", ["音声に入る"], "alter://c")]));
    var store = StoreWithRamp(0, 20000);
    var start = 0L;
    var quarter = 1250L;
    var session = new DictationSession(config);
    session.Apply(new RecognizedUtterance(1, RecognitionExtent.Probe, new SampleRange(0, 8000), "温泉に入る",
        [Run("温泉", start, start + quarter, "おんせん"), Run("に", start + quarter, start + 2 * quarter, "に"), Run("入", start + 2 * quarter, start + 3 * quarter, "はい"), Run("る", start + 3 * quarter, 8000, "る")],
        TailSilenceSamples: 2400), store.Copy);
    return !session.IsActive && !session.IsAwaitingBody;
}

static bool ProbeActionWakeWithBodyOpensRecording()
{
    var progress = new WakeAction("progress", ["プログレス"], "alter://action/1");
    var config = DictationConfig() with { Windows = new WindowsActions([progress]) };
    var store = StoreWithRamp(0, 40000);
    var oneBreath = new DictationSession(config);
    oneBreath.Apply(new RecognizedUtterance(1, RecognitionExtent.Probe, new SampleRange(0, 12000), "プログレス今日は",
        [Run("プログレス", 0, 4000), Run("今日は", 5500, 12000)], TailSilenceSamples: 0), store.Copy);
    var oneBreathOk = oneBreath.IsActive && oneBreath.Action == progress && oneBreath.PendingBody?.Start == 5500;
    var waiting = new DictationSession(config);
    waiting.Apply(new RecognizedUtterance(2, RecognitionExtent.Probe, new SampleRange(0, 8000), "プログレス", [Run("プログレス", 0, 5000)], TailSilenceSamples: 2400), store.Copy);
    var waited = waiting.IsAwaitingBody && waiting.Action == progress;
    waiting.Apply(new RecognizedUtterance(3, RecognitionExtent.Probe, new SampleRange(0, 12000), "プログレス今日は",
        [Run("プログレス", 0, 4000), Run("今日は", 5500, 12000)], TailSilenceSamples: 0), store.Copy);
    return oneBreathOk && waited && waiting.IsActive && waiting.Action == progress && waiting.PendingBody?.Start == 5500;
}

static bool ProbePrefersDefaultWakeOverAction()
{
    var config = DictationConfig() with { Windows = new WindowsActions([new WakeAction("memo", ["音声入力メモ"], "alter://m")]) };
    var store = StoreWithRamp(0, 40000);
    // 音声入力 starts the longer action word, so only a pause after it lets the default win.
    var paused = new DictationSession(config);
    paused.Apply(new RecognizedUtterance(1, RecognitionExtent.Probe, new SampleRange(0, 20000), "音声入力メモ今日",
        [Run("音声入力", 0, 4000), Run("メモ", 6400, 8000), Run("今日", 8000, 20000)], TailSilenceSamples: 0), store.Copy);
    var joined = new DictationSession(config);
    joined.Apply(new RecognizedUtterance(2, RecognitionExtent.Probe, new SampleRange(0, 20000), "音声入力メモ今日",
        [Run("音声入力", 0, 4000), Run("メモ", 4000, 6000), Run("今日", 8000, 20000)], TailSilenceSamples: 0), store.Copy);
    return paused.IsActive && paused.Action is null && paused.PendingBody?.Start == 6400
        && joined.IsActive && joined.Action?.Name == "memo" && joined.PendingBody?.Start == 8000;
}

static bool ProbeNonWakeOpensNoSession()
{
    var config = DictationConfig() with { Windows = new WindowsActions([new WakeAction("progress", ["プログレス"], "alter://action/1")]) };
    var store = StoreWithRamp(0, 20000);
    var session = new DictationSession(config);
    session.Apply(new RecognizedUtterance(1, RecognitionExtent.Probe, new SampleRange(0, 8000), "こんにちは", [Run("こんにちは", 0, 5000)], TailSilenceSamples: 2400), store.Copy);
    return !session.IsActive && !session.IsAwaitingBody;
}

static bool ProbeActionWakeLogsActionAndShowsWaiting()
{
    var progress = new WakeAction("progress", ["プログレス"], "alter://action/1");
    var config = DictationRuntimeTestConfig() with { EarlyWakeMs = 10000, Windows = new WindowsActions([progress]) };
    var frames = new List<PcmFrame>();
    AddFrames(frames, 3, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 40, loud: false);
    var recognizer = new ScriptedDictationRecognizer(request =>
    {
        var start = request.Range.Start;
        return Task.FromResult(new RecognizedUtterance(request.Id, request.Extent, request.Range, "プログレス",
            [Run("プログレス", start, request.Range.End)], TailSilenceSamples: request.TailSilenceSamples));
    });
    var observer = new ActionHudObserver();
    var runtime = new WindowsDictationRuntime(config, new FixturePcmCapture(frames, [16]), recognizer, new RecordingDictationHandoff(), dryRun: true, observer);
    var code = RunWithCapturedConsole(runtime, TimeSpan.FromSeconds(5), out var output);
    return code == 0
        && output.Contains("dictation session: early-wake", StringComparison.Ordinal)
        && output.Contains("action=progress", StringComparison.Ordinal)
        && observer.Phases.Contains(DictationPhase.Waiting)
        && observer.WakeSounds.Contains(true)
        && observer.ActionIcons.Any(action => action?.Name == "progress");
}

static bool ProbeActionWakeSkippedWhileMicInUse()
{
    var progress = new WakeAction("progress", ["プログレス"], "alter://action/1");
    var config = DictationRuntimeTestConfig() with { EarlyWakeMs = 10000, SkipWhileMicInUseBy = ["Superwhisper.exe"], Windows = new WindowsActions([progress]) };
    var frames = new List<PcmFrame>();
    AddFrames(frames, 3, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 40, loud: false);
    var recognizer = new ScriptedDictationRecognizer(request =>
    {
        var start = request.Range.Start;
        return Task.FromResult(new RecognizedUtterance(request.Id, request.Extent, request.Range, "プログレス",
            [Run("プログレス", start, request.Range.End)], TailSilenceSamples: request.TailSilenceSamples));
    });
    var observer = new ActionHudObserver();
    var runtime = new WindowsDictationRuntime(config, new FixturePcmCapture(frames, [16]), recognizer, new RecordingDictationHandoff(), dryRun: true, observer,
        micInUseBy: names => names.Contains("Superwhisper.exe") ? "Superwhisper" : null);
    var code = RunWithCapturedConsole(runtime, TimeSpan.FromSeconds(5), out var output);
    return code == 0
        && output.Contains("is using the microphone", StringComparison.Ordinal)
        && !output.Contains("dictation session: early-wake", StringComparison.Ordinal)
        && !observer.Phases.Contains(DictationPhase.Waiting);
}

static bool CheckModeNamesEarlyActionWake()
{
    using var temp = RuntimeTemp();
    var frames = new List<PcmFrame>();
    AddFrames(frames, 3, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 12, loud: false);
    var wav = Path.Combine(temp.Dir, "action.wav");
    File.WriteAllBytes(wav, Pcm16Wav.Encode(frames.SelectMany(frame => frame.Samples).ToArray()));
    var recognizer = new ScriptedDictationRecognizer(request =>
        Task.FromResult(new RecognizedUtterance(request.Id, request.Extent, request.Range, "プログレス",
            [Run("プログレス", request.Range.Start, request.Range.End)], TailSilenceSamples: request.TailSilenceSamples)));
    var config = DictationRuntimeTestConfig() with { EarlyWakeMs = 10000, Windows = new WindowsActions([new WakeAction("progress", ["プログレス"], "alter://action/1")]) };
    using var output = new StringWriter();
    var code = CheckMode.RunAsync([wav], config, recognizer, output).GetAwaiter().GetResult();
    var text = output.ToString();
    return code == 0
        && text.Contains("early-wake@510ms+stt", StringComparison.Ordinal)
        && text.Contains("action=progress", StringComparison.Ordinal);
}

static bool DictationHandoffActionOpensUrl()
{
    using var temp = RuntimeTemp();
    var root = Path.Combine(temp.Dir, "handoff");
    var recordings = Path.Combine(temp.Dir, "recordings");
    var modes = Path.Combine(temp.Dir, "modes");
    var preferences = Path.Combine(temp.Dir, "preferences.json");
    Directory.CreateDirectory(modes);
    File.WriteAllText(Path.Combine(modes, "dedicated.json"), """{"key":"new-mode-1","name":"voice_switch","autoPaste":false}""");
    File.WriteAllText(Path.Combine(modes, "action.json"), """{"key":"action-mode","name":"input-voice-switch","autoPaste":false}""");
    File.WriteAllText(Path.Combine(modes, "default.json"), """{"key":"default","name":"Default"}""");
    var launches = new List<string>();
    var routes = 0;
    Func<ProcessStartInfo, Process?> start = psi =>
    {
        var argument = psi.ArgumentList[0];
        if (argument.StartsWith("superwhisper://mode?key=", StringComparison.Ordinal))
        {
            var key = Uri.UnescapeDataString(argument["superwhisper://mode?key=".Length..]);
            File.WriteAllText(preferences, $$"""{"activeMode":"{{key}}"}""");
            launches.Add("mode " + key);
        }
        else if (argument.StartsWith("superwhisper://file//", StringComparison.Ordinal))
        {
            WriteSuperwhisperMeta(recordings, DateTimeOffset.UtcNow.ToUnixTimeSeconds().ToString(), """{"llmResult":"今日 a&b"}""");
            launches.Add("file");
        }
        else
        {
            launches.Add($"{psi.FileName} {string.Join(' ', psi.ArgumentList)}");
        }

        return Process.GetCurrentProcess();
    };
    List<string> Submit(string? handoffMode, string? actionMode)
    {
        launches.Clear();
        File.WriteAllText(preferences, """{"activeMode":"default"}""");
        var handoff = new RegisteredSuperwhisperHandoff(root, recordings, start, delay: _ => Task.CompletedTask,
            onTranscribed: _ => { routes++; return Task.FromResult(RouteResult.NotRouted); },
            superwhisperMode: handoffMode,
            preferencesPath: preferences,
            modesDir: modes);
        var action = new WakeAction("progress", ["プログレス"], "alter://action/1?input=old&k=v", actionMode);
        var result = SubmitHandoff(handoff, new DictationAudio(Guid.NewGuid(), new SampleRange(0, 2), ImmutableArray.Create<short>(1, 2), Target: 0x42, Action: action));
        return result.Status == HandoffStatus.Transcribed ? [.. launches] : ["status " + result.Status];
    }

    foreach (var value in new[] { "true", "null", "0" })
    {
        File.WriteAllText(Path.Combine(modes, "other.json"), $$"""{"key":"other","autoPaste":{{value}}}""");
        if (!Submit("voice_switch", "other").SequenceEqual(["status FailedBeforeDispatch"]) || launches.Count != 0)
            return false;
    }

    const string opened = "rundll32.exe url.dll,FileProtocolHandler alter://action/1?k=v&input=%E4%BB%8A%E6%97%A5%20a%26b";
    return Submit("voice_switch", "input-voice-switch").SequenceEqual(["mode action-mode", "file", "mode default", opened])
        && Submit("voice_switch", null).SequenceEqual(["mode new-mode-1", "file", "mode default", opened])
        && routes == 0;
}

static bool ConfigLoadsPostAction()
{
    static string WithAction(string action) =>
        $$$"""{"wakeWords":["音声入力"],"command":"wake","windows":{"actions":[{{{action}}}]}}""";
    using var temp = RuntimeTemp();
    var path = Path.Combine(temp.Dir, "post.json");
    File.WriteAllText(path, WithAction("""{"name":"grokbot","wakeWords":["gb"],"url":"https://example.workers.dev/","tokenEnv":"VOICE_SWITCH_GROKBOT_TOKEN","fields":{"message":"voice: {text}"}}"""));
    var action = ConfigLoader.Load(path).Windows!.Actions!.Single();
    return action.TokenEnv == "VOICE_SWITCH_GROKBOT_TOKEN"
        && action.Fields is { Count: 1 } fields && fields["message"] == "voice: {text}"
        && Rejects(WithAction("""{"name":"m","wakeWords":["m"],"url":"https://example.com/","tokenEnv":"T","inputParam":"text"}"""), "windows.actions[0].inputParam")
        && Rejects(WithAction("""{"name":"m","wakeWords":["m"],"url":"https://example.com/","fields":{"message":"{text}"}}"""), "windows.actions[0].fields")
        && Rejects(WithAction("""{"name":"m","wakeWords":["m"],"url":"https://example.com/","tokenEnv":"T","fields":{"":"{text}"}}"""), "windows.actions[0].fields")
        && Rejects(WithAction("""{"name":"m","wakeWords":["m"],"url":"https://example.com/","tokenEnv":"T","fields":{"a\"b":"{text}"}}"""), "windows.actions[0].fields")
        && Rejects(WithAction("""{"name":"m","wakeWords":["m"],"url":"grokbot://app/v1/prompt","tokenEnv":"T"}"""), "windows.actions[0].tokenEnv")
        && Rejects(WithAction("""{"name":"m","wakeWords":["m"],"url":"http://example.com/","tokenEnv":"T"}"""), "windows.actions[0].tokenEnv")
        && Rejects(WithAction("""{"name":"m","wakeWords":["m"],"url":"https://example.com/","tokenEnv":" "}"""), "windows.actions[0].tokenEnv");
}

static bool PostActionRendersFields()
{
    var url = "https://example.workers.dev/";
    var defaults = PostAction.Fields(new WakeAction("grokbot", ["gb"], url, TokenEnv: "T"), "今日 {recordedAtMs}", 1761800000123);
    var custom = PostAction.Fields(new WakeAction("grokbot", ["gb"], url, TokenEnv: "T",
        Fields: new Dictionary<string, string> { ["message"] = "voice: {text}", ["source"] = "pc" }), "今日", 1);
    return defaults.SequenceEqual([("client", "ring"), ("recordedAt", "1761800000123"), ("transcription", "今日 {recordedAtMs}")])
        && custom.SequenceEqual([("message", "voice: 今日"), ("source", "pc")]);
}

static bool DictationHandoffPostActionPostsText()
{
    using var temp = RuntimeTemp();
    var recordings = Path.Combine(temp.Dir, "recordings");
    var modes = Path.Combine(temp.Dir, "modes");
    var preferences = Path.Combine(temp.Dir, "preferences.json");
    Directory.CreateDirectory(modes);
    File.WriteAllText(Path.Combine(modes, "dedicated.json"), """{"key":"new-mode-1","name":"voice_switch","autoPaste":false}""");
    File.WriteAllText(Path.Combine(modes, "default.json"), """{"key":"default","name":"Default"}""");
    File.WriteAllText(preferences, """{"activeMode":"default"}""");
    var opened = new List<string>();
    Func<ProcessStartInfo, Process?> start = psi =>
    {
        var argument = psi.ArgumentList[0];
        if (argument.StartsWith("superwhisper://mode?key=", StringComparison.Ordinal))
            File.WriteAllText(preferences, $$"""{"activeMode":"{{Uri.UnescapeDataString(argument["superwhisper://mode?key=".Length..])}}"}""");
        else if (argument.StartsWith("superwhisper://file//", StringComparison.Ordinal))
            WriteSuperwhisperMeta(recordings, DateTimeOffset.UtcNow.ToUnixTimeSeconds().ToString(), """{"llmResult":"一行目\n二行目"}""");
        else
            opened.Add(string.Join(' ', psi.ArgumentList));
        return Process.GetCurrentProcess();
    };
    var sent = new List<(WakeAction Action, string Text)>();
    var handoff = new RegisteredSuperwhisperHandoff(Path.Combine(temp.Dir, "handoff"), recordings, start, delay: _ => Task.CompletedTask,
        superwhisperMode: "voice_switch", preferencesPath: preferences, modesDir: modes,
        post: (action, text, _) => { sent.Add((action, text)); return Task.CompletedTask; });
    var action = new WakeAction("grokbot", ["gb"], "https://example.workers.dev/", TokenEnv: "VOICE_SWITCH_GROKBOT_TOKEN");
    var result = SubmitHandoff(handoff, new DictationAudio(Guid.NewGuid(), new SampleRange(0, 2), ImmutableArray.Create<short>(1, 2), Target: 0x42, Action: action));
    return result.Status == HandoffStatus.Transcribed
        && sent.SequenceEqual([(action, "一行目\n二行目")])
        && opened.Count == 0;
}

static bool WakeActionUrlDefaultInputParamStaysByteIdentical()
{
    const string uuid = "alter://action/26B00BAB-5655-4581-BCA0-F3880E746CC9";
    const string sentence = "今日 a&b=c+d#e?f";
    const string encoded = "%E4%BB%8A%E6%97%A5%20a%26b%3Dc%2Bd%23e%3Ff";
    var noQueryOmitted = new WakeAction("p", ["p"], uuid).InputUrl(sentence);
    var noQueryExplicit = new WakeAction("p", ["p"], uuid, InputParam: "input").InputUrl(sentence);
    var withQueryOmitted = new WakeAction("p", ["p"], uuid + "?input=Sample%20text&k=v").InputUrl(sentence);
    var withQueryExplicit = new WakeAction("p", ["p"], uuid + "?input=Sample%20text&k=v", InputParam: "input").InputUrl(sentence);
    return noQueryOmitted == uuid + "?input=" + encoded
        && noQueryExplicit == noQueryOmitted
        && withQueryOmitted == uuid + "?k=v&input=" + encoded
        && withQueryExplicit == withQueryOmitted;
}

static bool WakeActionInputParamTextPutsDictationInText()
{
    const string url = "grokbot://app/v1/prompt?id=YOUR_BOT_ID";
    var built = new WakeAction("grokbot", ["グロック", "grok bot"], url, InputParam: "text").InputUrl("hello world");
    return built == "grokbot://app/v1/prompt?id=YOUR_BOT_ID&text=hello%20world";
}

static bool GrokbotPromptKeepsLineBreaks()
{
    const string url = "grokbot://app/v1/prompt?id=YOUR_BOT_ID";
    var action = new WakeAction("grokbot", ["g"], url, InputParam: "text");
    return action.InputUrl("\nhello\r\nworld\rbye\t\tnow\n") == url + "&text=hello%0Aworld%0Abye%20now"
        && action.InputUrl("one\n\ntwo") == url + "&text=one%0A%0Atwo";
}

static bool GrokbotPromptCapsEncodedText()
{
    const string grokUrl = "grokbot://app/v1/prompt?id=YOUR_BOT_ID";
    const string otherUrl = "alter://action/26B00BAB-5655-4581-BCA0-F3880E746CC9";
    var longText = string.Concat(Enumerable.Repeat("今", 400));
    var grok = new WakeAction("grokbot", ["g"], grokUrl, InputParam: "text").InputUrl(longText);
    var grokIndex = grok.IndexOf("text=", StringComparison.Ordinal);
    if (grokIndex < 0)
    {
        return false;
    }

    var grokValue = grok[(grokIndex + "text=".Length)..].Split(['&', '#'])[0];
    if (grokValue.Length == 0 || grokValue.Length > 1000 || grokValue.Length % 9 != 0)
    {
        return false;
    }

    for (var i = 0; i < grokValue.Length; i++)
    {
        if (grokValue[i] == '%')
        {
            if (i + 2 >= grokValue.Length || !char.IsAsciiHexDigit(grokValue[i + 1]) || !char.IsAsciiHexDigit(grokValue[i + 2]))
            {
                return false;
            }

            i += 2;
        }
    }

    var other = new WakeAction("p", ["p"], otherUrl).InputUrl(longText);
    var otherIndex = other.IndexOf("input=", StringComparison.Ordinal);
    if (otherIndex < 0)
    {
        return false;
    }

    var otherValue = other[(otherIndex + "input=".Length)..].Split(['&', '#'])[0];
    return otherValue.Length > 1000;
}

static bool ConfigRejectsInvalidInputParam()
{
    static string WithParam(string paramJson) =>
        """{"wakeWords":["音声入力"],"command":"wake","windows":{"actions":[{"name":"grokbot","wakeWords":["g"],"url":"grokbot://app/v1/prompt?id=YOUR_BOT_ID",""" + paramJson + "}]}}";
    foreach (var bad in new[] { "", " ", "a b", "a=b", "a&b", "a%b", "a/b", "a?b", "あ" })
    {
        var json = WithParam("\"inputParam\":" + JsonSerializer.Serialize(bad));
        if (!Rejects(json, "inputParam"))
        {
            return false;
        }
    }

    var omittedPath = Path.Combine(Path.GetTempPath(), $"voice-switch-{Guid.NewGuid():N}.json");
    File.WriteAllText(omittedPath, """{"wakeWords":["音声入力"],"command":"wake","windows":{"actions":[{"name":"grokbot","wakeWords":["g"],"url":"grokbot://app/v1/prompt?id=YOUR_BOT_ID"}]}}""");
    try
    {
        var omitted = ConfigLoader.Load(omittedPath);
        if (omitted.Windows?.Actions?.Single().InputParam is not null)
        {
            return false;
        }
    }
    finally
    {
        File.Delete(omittedPath);
    }

    var explicitPath = Path.Combine(Path.GetTempPath(), $"voice-switch-{Guid.NewGuid():N}.json");
    File.WriteAllText(explicitPath, WithParam("\"inputParam\":\"input\""));
    try
    {
        var explicitInput = ConfigLoader.Load(explicitPath);
        if (explicitInput.Windows?.Actions?.Single().InputParam != "input")
        {
            return false;
        }
    }
    finally
    {
        File.Delete(explicitPath);
    }

    return true;
}

static bool AutomaticSessionNeverOpensActionUrl()
{
    var grokbot = new WakeAction("grokbot", ["グロック", "grok bot"], "grokbot://app/v1/prompt?id=YOUR_BOT_ID", InputParam: "text");
    var config = DictationConfig() with
    {
        Dictation = DictationConfig().Dictation! with { NoWakeWord = new NoWakeWordConfig(AutoIdle: true, FollowupMs: 8000) },
        Windows = new WindowsActions([grokbot]),
    };
    var session = new DictationSession(config);
    if (!session.StartAutomatic(new SampleRange(0, 100), new WakeOrigin(WakeRule.AutoB, 4), 100))
    {
        return false;
    }

    if (session.Action is not null)
    {
        return false;
    }

    using var temp = RuntimeTemp();
    var root = Path.Combine(temp.Dir, "handoff");
    var recordings = Path.Combine(temp.Dir, "recordings");
    var modes = Path.Combine(temp.Dir, "modes");
    var preferences = Path.Combine(temp.Dir, "preferences.json");
    Directory.CreateDirectory(modes);
    File.WriteAllText(Path.Combine(modes, "dedicated.json"), """{"key":"new-mode-1","name":"voice_switch","autoPaste":false}""");
    File.WriteAllText(Path.Combine(modes, "default.json"), """{"key":"default","name":"Default"}""");
    File.WriteAllText(preferences, """{"activeMode":"default"}""");
    var launches = new List<string>();
    Func<ProcessStartInfo, Process?> start = psi =>
    {
        var argument = psi.ArgumentList[0];
        if (argument.StartsWith("superwhisper://mode?key=", StringComparison.Ordinal))
        {
            var key = Uri.UnescapeDataString(argument["superwhisper://mode?key=".Length..]);
            File.WriteAllText(preferences, $$"""{"activeMode":"{{key}}"}""");
            launches.Add("mode " + key);
        }
        else if (argument.StartsWith("superwhisper://file//", StringComparison.Ordinal))
        {
            WriteSuperwhisperMeta(recordings, DateTimeOffset.UtcNow.ToUnixTimeSeconds().ToString(), """{"llmResult":"hello"}""");
            launches.Add("file in " + SuperwhisperModes.ActiveMode(File.ReadAllText(preferences)));
        }
        else
        {
            launches.Add($"{psi.FileName} {string.Join(' ', psi.ArgumentList)}");
        }

        return Process.GetCurrentProcess();
    };
    var handoff = new RegisteredSuperwhisperHandoff(root, recordings, start, delay: _ => Task.CompletedTask,
        onTranscribed: _ => Task.FromResult(RouteResult.NotRouted),
        superwhisperMode: "voice_switch",
        preferencesPath: preferences,
        modesDir: modes);
    var action = new WakeAction("grokbot", ["グロック"], "grokbot://app/v1/prompt?id=YOUR_BOT_ID", InputParam: "text");
    var result = SubmitHandoff(handoff, new DictationAudio(Guid.NewGuid(), new SampleRange(0, 2), ImmutableArray.Create<short>(1, 2), Target: 0x42, Action: action, Origin: new(WakeRule.AutoB, 4)));
    return result.Status == HandoffStatus.Transcribed
        && !launches.Any(launch => launch.Contains("rundll32", StringComparison.Ordinal));
}

static bool DictationHandoffSwitchesModeOnlyForAutomaticAudio()
{
    using var temp = RuntimeTemp();
    var root = Path.Combine(temp.Dir, "handoff");
    var recordings = Path.Combine(temp.Dir, "recordings");
    var modes = Path.Combine(temp.Dir, "modes");
    var preferences = Path.Combine(temp.Dir, "preferences.json");
    Directory.CreateDirectory(modes);
    File.WriteAllText(Path.Combine(modes, "dedicated.json"), """{"key":"new-mode-1","name":"voice_switch","autoPaste":false}""");
    File.WriteAllText(Path.Combine(modes, "default.json"), """{"key":"default","name":"Default"}""");
    var launches = new List<string>();
    Func<ProcessStartInfo, Process?> start = psi =>
    {
        var argument = psi.ArgumentList[0];
        if (argument.StartsWith("superwhisper://mode?key=", StringComparison.Ordinal))
        {
            var key = Uri.UnescapeDataString(argument["superwhisper://mode?key=".Length..]);
            File.WriteAllText(preferences, $$"""{"activeMode":"{{key}}"}""");
            launches.Add("mode " + key);
        }
        else if (argument.StartsWith("superwhisper://file//", StringComparison.Ordinal))
        {
            launches.Add("file in " + SuperwhisperModes.ActiveMode(File.ReadAllText(preferences)));
            WriteSuperwhisperMeta(recordings, DateTimeOffset.UtcNow.ToUnixTimeSeconds().ToString(), """{"llmResult":"hello"}""");
        }

        return Process.GetCurrentProcess();
    };
    (HandoffResult Result, string Output) Submit(WakeRule rule)
    {
        launches.Clear();
        File.WriteAllText(preferences, """{"activeMode":"default"}""");
        var handoff = new RegisteredSuperwhisperHandoff(root, recordings, start, delay: _ => Task.CompletedTask,
            onTranscribed: _ => Task.FromResult(RouteResult.NotRouted),
            superwhisperMode: "voice_switch",
            preferencesPath: preferences,
            modesDir: modes);
        HandoffResult? result = null;
        var (_, output) = CaptureConsole(() =>
        {
            result = SubmitHandoff(handoff, new DictationAudio(Guid.NewGuid(), new SampleRange(0, 2), ImmutableArray.Create<short>(1, 2), Target: 0x42, Origin: new(rule, 4)));
            return 0;
        });
        return (result!, output);
    }

    var automatic = Submit(WakeRule.AutoB);
    if (automatic.Result.Status != HandoffStatus.Transcribed
        || !launches.SequenceEqual(["mode new-mode-1", "file in new-mode-1", "mode default"])
        || automatic.Output.Contains("dictation delivered", StringComparison.Ordinal)
        || SuperwhisperModes.ActiveMode(File.ReadAllText(preferences)) != "default") return false;
    var wake = Submit(WakeRule.Strict);
    return wake.Result.Status == HandoffStatus.Transcribed
        && launches.SequenceEqual(["file in default"])
        && wake.Output.Contains("dictation delivered: superwhisper", StringComparison.Ordinal);
}

static bool DictationHandoffKeepsAutomaticAudioOutOfSuperwhisperWhenModeSwitchFails()
{
    using var temp = RuntimeTemp();
    var root = Path.Combine(temp.Dir, "handoff");
    var recordings = Path.Combine(temp.Dir, "recordings");
    var modes = Path.Combine(temp.Dir, "modes");
    var preferences = Path.Combine(temp.Dir, "preferences.json");
    Directory.CreateDirectory(modes);
    File.WriteAllText(Path.Combine(modes, "dedicated.json"), """{"key":"new-mode-1","name":"voice_switch","autoPaste":false}""");
    File.WriteAllText(Path.Combine(modes, "default.json"), """{"key":"default","name":"Default"}""");
    File.WriteAllText(preferences, """{"activeMode":"default"}""");
    var modeLaunches = 0;
    var fileLaunches = 0;
    Func<ProcessStartInfo, Process?> start = psi =>
    {
        // Preferences stay on default, as when Superwhisper ignores the switch.
        if (psi.ArgumentList[0].StartsWith("superwhisper://mode?key=", StringComparison.Ordinal)) modeLaunches++;
        else fileLaunches++;
        return Process.GetCurrentProcess();
    };
    var handoff = new RegisteredSuperwhisperHandoff(root, recordings, start, delay: _ => Task.CompletedTask,
        superwhisperMode: "voice_switch",
        preferencesPath: preferences,
        modesDir: modes);
    var result = SubmitHandoff(handoff, new DictationAudio(Guid.NewGuid(), new SampleRange(0, 2), ImmutableArray.Create<short>(1, 2), Target: 0x55, Origin: new(WakeRule.AutoB, 4)));
    return result.Status == HandoffStatus.FailedBeforeDispatch
        && modeLaunches == 1
        && fileLaunches == 0
        && SuperwhisperModes.ActiveMode(File.ReadAllText(preferences)) == "default";
}

static RegisteredSuperwhisperHandoff FakeSuperwhisper(string root, string recordings, Func<ProcessStartInfo, Process?> start, Action<nint>? restoreFocus = null) =>
    new(root, recordings, start, restoreFocus: restoreFocus, delay: _ => Task.CompletedTask);

static void WriteSuperwhisperMeta(string recordings, string run, string json)
{
    var dir = Path.Combine(recordings, run);
    Directory.CreateDirectory(dir);
    File.WriteAllText(Path.Combine(dir, "meta.json"), json);
}

static TestOutcome DictationHandoffAcceptsTrustedAncestorJunctionOnly()
{
    if (!OperatingSystem.IsWindows())
    {
        return TestOutcome.Skip("requires native Windows junctions");
    }

    using var temp = RuntimeTemp();
    var target = Path.Combine(temp.Dir, "target");
    var junction = Path.Combine(temp.Dir, "junction");
    var rootJunction = Path.Combine(temp.Dir, "root-junction");
    var childRoot = Path.Combine(temp.Dir, "child-root");
    var childJunction = "";
    Directory.CreateDirectory(target);
    try
    {
        if (!CreateJunction(junction, target))
        {
            return TestOutcome.Skip("mklink /J is unavailable in this environment");
        }

        var launches = 0;
        var body = ImmutableArray.Create<short>(321, 654);
        var recordings = Path.Combine(temp.Dir, "recordings");
        var handoff = FakeSuperwhisper(Path.Combine(junction, "handoff"), recordings, _ =>
        {
            launches++;
            return Process.GetCurrentProcess();
        });
        var audio = new DictationAudio(Guid.NewGuid(), new SampleRange(0, 2), body);
        var result = SubmitHandoff(handoff, audio);
        var wavPath = Path.Combine(target, "handoff", $"{audio.SessionId:N}.wav");
        var retained = File.Exists(wavPath)
            && Pcm16Wav.DecodeStrict(new FileInfo(wavPath), 60 * 16000).SequenceEqual(body);

        var outside = Path.Combine(temp.Dir, "outside");
        Directory.CreateDirectory(outside);
        var sentinel = Path.Combine(outside, "sentinel");
        File.WriteAllText(sentinel, "unchanged");
        var rejectedLaunches = 0;
        var rootResult = CreateJunction(rootJunction, outside)
            ? SubmitHandoff(FakeSuperwhisper(rootJunction, recordings, _ => { rejectedLaunches++; return Process.GetCurrentProcess(); }), new DictationAudio(Guid.NewGuid(), new SampleRange(0, 1), ImmutableArray.Create<short>(7)))
            : new HandoffResult(HandoffStatus.NoResult, Guid.Empty, null, "root junction not created");

        Directory.CreateDirectory(childRoot);
        var childAudio = new DictationAudio(Guid.NewGuid(), new SampleRange(0, 1), ImmutableArray.Create<short>(8));
        childJunction = Path.Combine(childRoot, $"{childAudio.SessionId:N}.wav");
        var childResult = CreateJunction(childJunction, outside)
            ? SubmitHandoff(FakeSuperwhisper(childRoot, recordings, _ => { rejectedLaunches++; return Process.GetCurrentProcess(); }), childAudio)
            : new HandoffResult(HandoffStatus.NoResult, Guid.Empty, null, "child junction not created");

        return result.Status == HandoffStatus.NoResult
            && launches == 1
            && retained
            && rootResult.Status == HandoffStatus.FailedBeforeDispatch
            && childResult.Status == HandoffStatus.FailedBeforeDispatch
            && rejectedLaunches == 0
            && File.ReadAllText(sentinel) == "unchanged"
            && Directory.GetFileSystemEntries(outside).Length == 1
            ? TestOutcome.Pass()
            : TestOutcome.Fail($"ancestor={result.Status} launches={launches} retained={retained} root={rootResult.Status}/{rootResult.Message} child={childResult.Status}/{childResult.Message}");
    }
    finally
    {
        DeleteJunctionIfOwned(junction, temp.Dir);
        DeleteJunctionIfOwned(rootJunction, temp.Dir);
        if (!string.IsNullOrEmpty(childJunction))
        {
            DeleteJunctionIfOwned(childJunction, temp.Dir);
        }
    }
}

// The shared root is <ProgramData>\voice-switch\dictation-handoffs\<SID>. A link at any level of that layout may point the
// sweep at another user's folder, so the start sweep leaves such a root alone, says so in one line, and still starts.
static TestOutcome StartSweepSkipsSharedRootBehindLinkedAncestor()
{
    using var temp = RuntimeTemp();
    var stale = DateTime.UtcNow.AddMinutes(-11);
    var recordings = Path.Combine(temp.Dir, "recordings");
    var active = Path.Combine(temp.Dir, "active");
    var elsewhere = Path.Combine(temp.Dir, "elsewhere");
    var link = Path.Combine(temp.Dir, "base", "voice-switch");
    Directory.CreateDirectory(Path.GetDirectoryName(link)!);
    Directory.CreateDirectory(elsewhere);
    try
    {
        if (OperatingSystem.IsWindows())
        {
            // Directory.CreateSymbolicLink needs a privilege on Windows; a junction does not.
            if (!CreateJunction(link, elsewhere)) return TestOutcome.Skip("mklink /J is unavailable in this environment");
        }
        else
        {
            Directory.CreateSymbolicLink(link, elsewhere);
        }

        string PrivateRoot(string shared)
        {
            // Created the way the root decision creates it, so on Windows it carries the private ACL.
            _ = RegisteredSuperwhisperHandoff.DecideRoot(Path.Combine(temp.Dir, "Jöhn Smith", "handoff"), _ => null, shared);
            return shared;
        }

        string StaleWav(string dir)
        {
            Directory.CreateDirectory(dir);
            var path = Path.Combine(dir, $"{Guid.NewGuid():N}.wav");
            File.WriteAllBytes(path, [1]);
            File.SetLastWriteTimeUtc(path, stale);
            return path;
        }

        string Start(string shared, string? root = null)
        {
            var previous = Console.Out;
            using var output = new StringWriter();
            Console.SetOut(output);
            try { _ = new RegisteredSuperwhisperHandoff(root ?? active, recordings, sharedRoot: shared); }
            finally { Console.SetOut(previous); }
            return output.ToString();
        }

        var plainShared = PrivateRoot(Path.Combine(temp.Dir, "plain", "voice-switch", "dictation-handoffs", "S-1-5-21-1"));
        var plainOld = StaleWav(plainShared);
        _ = Start(plainShared);
        if (File.Exists(plainOld)) return TestOutcome.Fail("an unlinked shared root kept its stale WAV");

        var linkedShared = PrivateRoot(Path.Combine(link, "dictation-handoffs", "S-1-5-21-1"));
        var behindLink = StaleWav(Path.Combine(elsewhere, "dictation-handoffs", "S-1-5-21-1"));
        var activeOld = StaleWav(active);
        var log = Start(linkedShared);
        var skipped = log.Split('\n').Count(line => line.Contains("dictation handoff: sweep skipped", StringComparison.Ordinal));
        if (!File.Exists(behindLink) || File.Exists(activeOld) || skipped != 1)
            return TestOutcome.Fail($"linked ancestor: behind link kept={File.Exists(behindLink)} active old kept={File.Exists(activeOld)} skip lines={skipped}\n{log}");

        // A profile Superwhisper cannot read uses the shared root as its active root; that sweep is checked the same way.
        log = Start(linkedShared, root: linkedShared);
        if (!File.Exists(behindLink) || !log.Contains("dictation handoff: sweep skipped", StringComparison.Ordinal))
            return TestOutcome.Fail($"shared root as the active root: behind link kept={File.Exists(behindLink)}\n{log}");

        // A shared root the path APIs reject is skipped like any other, and the start still finishes.
        try { log = Start("bad\0root"); }
        catch (ArgumentException ex) { return TestOutcome.Fail($"an unreadable shared root stopped the start: {ex.Message}"); }
        if (!log.Contains("dictation handoff: sweep skipped", StringComparison.Ordinal))
            return TestOutcome.Fail($"an unreadable shared root logged no skip\n{log}");

        if (!OperatingSystem.IsWindows()) return TestOutcome.Pass();
        // On Windows the leaf must also carry the private ACL the root decision gives it.
        var inherited = Path.Combine(temp.Dir, "inherited", "voice-switch", "dictation-handoffs", "S-1-5-21-1");
        var inheritedOld = StaleWav(inherited);
        log = Start(inherited);
        return File.Exists(inheritedOld) && log.Contains("dictation handoff: sweep skipped", StringComparison.Ordinal)
            ? TestOutcome.Pass()
            : TestOutcome.Fail($"a shared root without the private ACL: kept={File.Exists(inheritedOld)}\n{log}");
    }
    finally
    {
        if (OperatingSystem.IsWindows()) DeleteJunctionIfOwned(link, temp.Dir);
        else if (Path.Exists(link)) File.Delete(link);
    }
}

static bool CreateJunction(string junction, string target)
{
    using var process = Process.Start(new ProcessStartInfo("cmd.exe", $"/c mklink /J \"{junction}\" \"{target}\"")
    {
        RedirectStandardOutput = true,
        RedirectStandardError = true,
        UseShellExecute = false,
        CreateNoWindow = true
    }) ?? throw new InvalidOperationException("failed to start mklink");
    return process.WaitForExit(5000) && process.ExitCode == 0;
}

static void DeleteJunctionIfOwned(string junction, string ownerRoot)
{
    var fullOwner = Path.GetFullPath(ownerRoot).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar) + Path.DirectorySeparatorChar;
    var fullJunction = Path.GetFullPath(junction);
    if (!fullJunction.StartsWith(fullOwner, StringComparison.OrdinalIgnoreCase) || !Directory.Exists(junction))
    {
        return;
    }

    var attributes = File.GetAttributes(junction);
    if ((attributes & FileAttributes.ReparsePoint) != 0)
    {
        Directory.Delete(junction, recursive: false);
    }
}

static HandoffResult SubmitHandoff(IDictationHandoff handoff, DictationAudio audio) =>
    handoff.SubmitAsync(audio, CancellationToken.None).GetAwaiter().GetResult();

static TestOutcome HandoffOwnedLinksRejectSafely()
{
    if (OperatingSystem.IsWindows()) return TestOutcome.Skip("portable symlink test; native junction test covers Windows");
    using var temp = RuntimeTemp();
    var sentinel = Path.Combine(temp.Dir, "sentinel");
    const string contents = "outside must remain unchanged";
    File.WriteAllText(sentinel, contents);
    var launches = 0;
    var audio = new DictationAudio(Guid.NewGuid(), new SampleRange(0, 2), ImmutableArray.Create<short>(6, 8));
    var recordings = Path.Combine(temp.Dir, "recordings");
    File.SetLastWriteTimeUtc(sentinel, DateTime.UtcNow.AddHours(-1));
    foreach (var name in new[] { $"{audio.SessionId:N}.wav", "stale.wav" })
    {
        var root = Path.Combine(temp.Dir, Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(root);
        var link = Path.Combine(root, name);
        File.CreateSymbolicLink(link, sentinel);
        var result = SubmitHandoff(FakeSuperwhisper(root, recordings, _ => { launches++; return Process.GetCurrentProcess(); }), audio);
        if (result.Status != HandoffStatus.FailedBeforeDispatch || !File.Exists(sentinel) || File.ReadAllText(sentinel) != contents
            || launches != 0) return TestOutcome.Fail(name);
    }
    var outside = Path.Combine(temp.Dir, "outside");
    Directory.CreateDirectory(outside);
    var rootLink = Path.Combine(temp.Dir, "root-link");
    Directory.CreateSymbolicLink(rootLink, outside);
    var outsideOld = Path.Combine(outside, $"{Guid.NewGuid():N}.wav");
    File.WriteAllBytes(outsideOld, [1]);
    File.SetLastWriteTimeUtc(outsideOld, DateTime.UtcNow.AddHours(-1));
    var rejected = SubmitHandoff(FakeSuperwhisper(rootLink, recordings, _ => { launches++; return Process.GetCurrentProcess(); }), audio);
    var ancestorRoot = Path.Combine(rootLink, "owned");
    var accepted = SubmitHandoff(FakeSuperwhisper(ancestorRoot, recordings, _ => { launches++; return Process.GetCurrentProcess(); }), audio);
    return rejected.Status == HandoffStatus.FailedBeforeDispatch && accepted.Status == HandoffStatus.NoResult
        && launches == 1 && File.ReadAllText(sentinel) == contents && File.Exists(outsideOld)
        && Pcm16Wav.DecodeStrict(new FileInfo(accepted.Path!), 100).SequenceEqual(audio.Samples)
        ? TestOutcome.Pass() : TestOutcome.Fail("root / ancestor policy");
}

static bool RuntimeKeepsListeningAfterEveryHandoffStatus()
{
    using var temp = RuntimeTemp();
    var wav = TwoDictationWav(temp.Dir);
    foreach (var status in Enum.GetValues<HandoffStatus>())
    {
        var capture = new WavPcmCapture(wav, paced: false);
        var handoff = new FixedResultHandoff(status);
        var runtime = new WindowsDictationRuntime(DictationRuntimeTestConfig(endSilenceMs: 5000), capture, TwoDictationRecognizer(), handoff, dryRun: false);
        using var cancel = new CancellationTokenSource(TimeSpan.FromSeconds(5));
        if (runtime.RunAsync(cancel.Token).GetAwaiter().GetResult() != 0 || !capture.DisposedForTest || handoff.Count != 2) return false;
    }
    return true;
}

static bool RuntimeDropsOverlappingDictationAndAwaitsInflightAtEof(HandoffStatus status = HandoffStatus.DryRunSuppressed)
{
    using var temp = RuntimeTemp();
    var observer = new PhaseRecorder();
    var handoff = new GatedHandoff(status);
    var runtime = new WindowsDictationRuntime(DictationRuntimeTestConfig(endSilenceMs: 5000), new WavPcmCapture(TwoDictationWav(temp.Dir), paced: false), TwoDictationRecognizer(), handoff, dryRun: false, observer);
    var code = RunWithCapturedConsole(runtime, TimeSpan.FromSeconds(10), out var output, line =>
    {
        if (line.Contains("dictation dropped: previous one still in flight")) _ = handoff.ReleaseAfterAsync(TimeSpan.FromMilliseconds(300));
    });
    return code == 0
        && handoff.Count == 1
        && handoff.Released
        && observer.BusyNotices == 1
        && observer.Deliveries.SequenceEqual([DeliveryState.Processing, status == HandoffStatus.Transcribed ? DeliveryState.Done : DeliveryState.Dropped])
        && output.Split('\n').Count(line => line.Contains("dictation dropped: previous one still in flight")) == 1
        && output.Split('\n').Count(line => line.Contains($"dictation handoff: {status}")) == 1;
}

static string TwoDictationWav(string dir)
{
    var wav = Path.Combine(dir, "input.wav");
    var frames = ThreeUtteranceFrames().ToList();
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 12, loud: false);
    File.WriteAllBytes(wav, Pcm16Wav.Encode(frames.SelectMany(frame => frame.Samples).ToArray()));
    return wav;
}

static ScriptedDictationRecognizer TwoDictationRecognizer() =>
    new(request => Task.FromResult(request.Id % 2 == 1
        ? new RecognizedUtterance(request.Id, request.Extent, request.Range, "音声入力本文",
            ImmutableArray.Create(Run("音声入力", request.Range.Start, request.Range.Start + Segmenter.FrameLength),
                Run("本文", request.Range.Start + Segmenter.FrameLength, request.Range.End)))
        : new RecognizedUtterance(request.Id, request.Extent, request.Range, "入力ストップ",
            ImmutableArray.Create(Run("入力ストップ", request.Range.Start + Segmenter.FrameLength, request.Range.Start + Segmenter.FrameLength * 3)))));

static bool DictationDryRunKeepsAudioInMemory()
{
    using var temp = RuntimeTemp();
    var root = Path.Combine(temp.Dir, "handoff");
    var launches = 0;
    var handoff = new RegisteredSuperwhisperHandoff(root, Path.Combine(temp.Dir, "recordings"), _ =>
    {
        launches++;
        throw new InvalidOperationException("must not launch");
    }, dryRun: true);
    var result = handoff.SubmitAsync(new DictationAudio(Guid.NewGuid(), new SampleRange(0, 1), ImmutableArray.Create<short>(1)), CancellationToken.None).GetAwaiter().GetResult();
    return result.Status == HandoffStatus.DryRunSuppressed
        && result.Path is null
        && launches == 0
        && !Directory.Exists(root);
}

static VoiceSwitchConfig DictationConfig() =>
    new(["音声入力"], "ja_JP", "wake", StopWords: ["入力ストップ"], StopCommand: "stop", Dictation: new DictationConfig(StartTimeoutMs: 3000, EndSilenceMs: 1200, MaxSeconds: 60));

static VoiceSwitchConfig DictationRuntimeTestConfig(int startTimeoutMs = 3000, int endSilenceMs = 1200, double maxSeconds = 60) =>
    DictationConfig() with
    {
        HangoverMs = 300,
        PrerollMs = 90,
        MinSpeechMs = 300,
        VadMinRMS = 0.005f,
        Dictation = DictationConfig().Dictation! with { StartTimeoutMs = startTimeoutMs, EndSilenceMs = endSilenceMs, MaxSeconds = maxSeconds }
    };

static DictationSession StartedSession(VoiceSwitchConfig config, out SampleStore store)
{
    store = StoreWithRamp(0, 50000);
    var session = new DictationSession(config);
    session.Apply(Recognized(1, RecognitionExtent.PrefixHead, 0, 20000, "音声入力本文", false, Run("音声", 0, 4000), Run("入力", 4000, 10000), Run("本文", 10000, 20000)), store.Copy);
    return session;
}

static SampleStore StoreWithRamp(long start, int length)
{
    var store = new SampleStore();
    var samples = Enumerable.Range((int)start, length).Select(value => (short)value).ToArray();
    store.Append(start, samples);
    return store;
}

static LexicalRun Run(string text, long start, long end, string? reading = null) => new(text, new SampleRange(start, end), reading);

static RecognizedUtterance Recognized(long id, RecognitionExtent extent, long start, long end, string text, bool rejected, params LexicalRun[] runs) =>
    new(id, extent, new SampleRange(start, end), text, runs.ToImmutableArray(), rejected);

static RecognizedUtterance WithTail(RecognizedUtterance basis, bool tailStop, double? confidence, string? word, long? start, long? end) =>
    basis with
    {
        TailStop = tailStop,
        TailStopConfidence = confidence,
        TailStopWord = word,
        TailStopStart = start,
        TailStopEnd = end
    };

static IReadOnlyList<PcmFrame> TwoUtteranceFrames()
{
    var frames = new List<PcmFrame>();
    AddFrames(frames, 3, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 12, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 12, loud: false);
    return frames;
}

static IReadOnlyList<PcmFrame> ThreeUtteranceFrames()
{
    var frames = new List<PcmFrame>();
    AddFrames(frames, 3, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 12, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 12, loud: false);
    AddFrames(frames, 12, loud: true);
    AddFrames(frames, 12, loud: false);
    return frames;
}

static void AddFrames(List<PcmFrame> frames, int count, bool loud)
{
    AddFramesWithSample(frames, count, loud ? (short)8000 : (short)1);
}

static void AddFramesWithSample(List<PcmFrame> frames, int count, short sample)
{
    for (var i = 0; i < count; i++)
    {
        var start = frames.Count * Segmenter.FrameLength;
        var samples = Enumerable.Range(0, Segmenter.FrameLength)
            .Select(_ => sample)
            .ToImmutableArray();
        frames.Add(new PcmFrame(start, samples));
    }
}

static int RunWithTimeout(WindowsDictationRuntime runtime, TimeSpan timeout)
{
    using var cts = new CancellationTokenSource();
    var task = runtime.RunAsync(cts.Token);
    if (!task.Wait(timeout))
    {
        cts.Cancel();
        task.Wait(TimeSpan.FromSeconds(1));
        throw new TimeoutException("dictation runtime fixture did not finish");
    }

    return task.GetAwaiter().GetResult();
}

static IReadOnlyList<PcmFrame> CollectFrames(IPcmCapture capture)
{
    var frames = new List<PcmFrame>();
    var reader = capture.ReadFramesAsync(CancellationToken.None).GetAsyncEnumerator();
    try
    {
        while (reader.MoveNextAsync().AsTask().GetAwaiter().GetResult())
        {
            frames.Add(reader.Current);
        }
    }
    finally
    {
        reader.DisposeAsync().AsTask().GetAwaiter().GetResult();
    }

    return frames;
}

static int RunWithCapturedConsole(
    WindowsDictationRuntime runtime,
    TimeSpan timeout,
    out string output,
    Action<string>? observeLine = null)
{
    var previous = Console.Out;
    using var writer = new CapturingTextWriter(observeLine);
    Console.SetOut(writer);
    try
    {
        return RunWithTimeout(runtime, timeout);
    }
    finally
    {
        Console.SetOut(previous);
        output = writer.ToString();
    }
}

static bool DictationDiagnosticsArePrivate(string output) =>
    !output.Contains("samples=", StringComparison.OrdinalIgnoreCase)
    && !output.Contains("pcm=", StringComparison.OrdinalIgnoreCase);

static TestOutcome TrayLoginItemRoundTripsRunEntry()
{
    if (!OperatingSystem.IsWindows())
    {
        return TestOutcome.Skip("requires the Windows registry");
    }

    var item = new LoginItem($"voice-switch-test-{Guid.NewGuid():N}");
    var command = LoginItem.CommandFor(@"C:\Program Files\voice-switch\voice-switch.exe", @"C:\Users\me\config.json");
    try
    {
        var before = item.IsEnabled(command);
        item.Set(command, true);
        var on = item.IsEnabled(command);
        var otherCopy = item.IsEnabled(LoginItem.CommandFor(@"D:\old\voice-switch.exe", @"C:\Users\me\config.json"));
        item.Set(command, false);
        var off = item.IsEnabled(command);
        return !before && on && !otherCopy && !off
            && command == "\"C:\\Program Files\\voice-switch\\voice-switch.exe\" --config \"C:\\Users\\me\\config.json\""
            ? TestOutcome.Pass()
            : TestOutcome.Fail($"before={before} on={on} otherCopy={otherCopy} off={off} command={command}");
    }
    finally
    {
        item.Set(command, false);
    }
}

static TestOutcome PowerShellChildrenDieWithParent()
{
    if (!OperatingSystem.IsWindows())
    {
        return TestOutcome.Skip("requires native Windows job objects");
    }

    using var parent = Process.Start(ChildStartInfo("job-parent")) ?? throw new InvalidOperationException("child failed to start");
    var line = parent.StandardOutput.ReadLine();
    if (!int.TryParse(line, out var childPid))
    {
        parent.Kill();
        return TestOutcome.Fail($"job-parent printed {line ?? "nothing"}");
    }

    using var child = Process.GetProcessById(childPid);
    parent.Kill(entireProcessTree: false);
    parent.WaitForExit();
    if (child.WaitForExit(10000))
    {
        return TestOutcome.Pass();
    }

    child.Kill();
    return TestOutcome.Fail($"powershell.exe pid={childPid} outlived its killed parent");
}

static TestOutcome ProductionScriptParsesWordsOnWindowsPowerShell()
{
    if (!OperatingSystem.IsWindows())
    {
        return TestOutcome.Skip("requires native Windows powershell.exe");
    }

    try
    {
        return RunProductionWordParse(["音声入力", "入力ストップ"], ["音声入力", "入力ストップ"])
            && RunProductionWordParse(["音声入力"], ["音声入力"])
            && RunProductionWordParse([], [])
            ? TestOutcome.Pass()
            : TestOutcome.Fail("production script did not preserve configured word array values");
    }
    catch (Exception ex)
    {
        return TestOutcome.Fail(ex.Message);
    }
}

static bool RunProductionWordParse(string[] words, string[] expected)
{
    var script = ProductionScriptPrefix() + """

Send-Json @{ type='words'; count=$words.Count; values=@($words | ForEach-Object { [string]$_ }) }
exit 0
""";
    var line = RunPowerShell(script, ConfigLoader.ToJsonArray(words));
    using var doc = System.Text.Json.JsonDocument.Parse(line);
    var root = doc.RootElement;
    var actual = root.GetProperty("values").EnumerateArray().Select(value => value.GetString() ?? "").ToArray();
    return root.GetProperty("type").GetString() == "words"
        && root.GetProperty("count").GetInt32() == expected.Length
        && actual.SequenceEqual(expected);
}

static string ProductionScriptPrefix()
{
    var script = ProductionScript();
    const string marker = "$infos =";
    var index = script.IndexOf(marker, StringComparison.Ordinal);
    if (index < 0)
    {
        throw new InvalidOperationException("production script prefix marker not found");
    }

    return script[..index];
}

static string ProductionScript()
{
    var field = typeof(SpeechPowerShell).GetField("Script", BindingFlags.NonPublic | BindingFlags.Static)
        ?? throw new MissingFieldException(nameof(SpeechPowerShell), "Script");
    return (string)(field.GetValue(null) ?? throw new InvalidOperationException("SpeechPowerShell.Script is null"));
}

static string RunPowerShell(string script, string wordsJson)
{
    var encoded = Convert.ToBase64String(System.Text.Encoding.Unicode.GetBytes(script));
    using var process = Process.Start(new ProcessStartInfo("powershell.exe", $"-NoProfile -NonInteractive -OutputFormat Text -EncodedCommand {encoded}")
    {
        RedirectStandardOutput = true,
        RedirectStandardError = true,
        StandardOutputEncoding = System.Text.Encoding.UTF8,
        StandardErrorEncoding = System.Text.Encoding.UTF8,
        UseShellExecute = false,
        CreateNoWindow = true,
        Environment =
        {
            ["VOICE_SWITCH_LOCALE"] = "ja-JP",
            ["VOICE_SWITCH_WAKE_WORDS"] = wordsJson,
        },
    }) ?? throw new InvalidOperationException("failed to start powershell.exe");

    // Drain both pipes while waiting so a chatty stderr cannot block the child's exit.
    var stdout = process.StandardOutput.ReadToEndAsync();
    var stderr = process.StandardError.ReadToEndAsync();
    // Hang guard only: on windows-latest three launches took about 4 s together and one launch alone passed 5 s.
    if (!process.WaitForExit(60000))
    {
        process.Kill(entireProcessTree: true);
        throw new TimeoutException("powershell.exe did not exit within 60 seconds");
    }

    var output = stdout.GetAwaiter().GetResult().Trim();
    var error = stderr.GetAwaiter().GetResult().Trim();
    if (process.ExitCode != 0)
    {
        throw new InvalidOperationException($"powershell.exe exited {process.ExitCode}: {error}");
    }

    return output.Split(["\r\n", "\n"], StringSplitOptions.RemoveEmptyEntries).Last();
}

static bool ResidentFailsOnCleanEarlyExit()
{
    using var temp = RuntimeTemp();
    var runtime = CreateRuntime(temp, 2, _ => StartChild("exit-clean"));
    return runtime.Run() == 1;
}

static bool ResidentPropagatesChildStderr()
{
    using var temp = RuntimeTemp();
    var runtime = CreateRuntime(temp, 2, _ => StartChild("stderr-error"));
    return runtime.Run() == 1;
}

static bool SpeechDiagnosticReadsLastLineBeforeExit()
{
    // Finding 16: the last line a child prints right before exiting can be lost
    // in DrainToConsole when the exit is observed before the pump thread moves
    // the line from the pipe into the queue. Letting the immediate-exit child
    // finish before the pumps start is the adversarial (descheduled-pump)
    // interleaving of that same race, through the same SpeechProcess reading path.
    for (var i = 0; i < 20; i++)
    {
        using var process = Process.Start(ChildStartInfo("ready-immediate-exit")) ?? throw new InvalidOperationException("child failed to start");
        process.WaitForExit();
        using var speech = new SpeechProcess(process);
        List<string> lines;
        var originalOut = Console.Out;
        try
        {
            Console.SetOut(TextWriter.Null);
            lines = speech.DrainToConsole();
        }
        finally
        {
            Console.SetOut(originalOut);
        }

        if (!lines.Any(line => line.Contains("recognizer ready:", StringComparison.Ordinal)))
        {
            return false;
        }
    }

    return true;
}

static bool ResidentBoundedStopDisposesChild()
{
    using var temp = RuntimeTemp();
    int? childId = null;
    var runtime = CreateRuntime(temp, 1, _ =>
    {
        var speech = StartChild("ready-wait");
        childId = speech.Process.Id;
        return speech;
    });
    var code = runtime.Run();
    return code == 0 && childId is not null && ProcessIsGone(childId.Value, TimeSpan.FromSeconds(2));
}

static bool ResidentRepeatedStartStop()
{
    using var temp = RuntimeTemp();
    for (var i = 0; i < 2; i++)
    {
        var runtime = CreateRuntime(temp, 1, _ => StartChild("ready-wait"));
        if (runtime.Run() != 0)
        {
            return false;
        }
    }

    return true;
}

static TestOutcome ResidentReloadRestartRules()
{
    using var temp = RuntimeTemp();
    var starts = 0;
    using var firstReady = new ManualResetEventSlim(false);
    using var invalidObserved = new ManualResetEventSlim(false);
    using var secondStarted = new ManualResetEventSlim(false);
    Exception? updaterError = null;
    Task? updater = null;
    var runtime = CreateRuntime(temp, 2, config =>
    {
        var start = Interlocked.Increment(ref starts);
        if (start == 1)
        {
            updater = Task.Run(() =>
            {
                try
                {
                    if (!firstReady.Wait(TimeSpan.FromSeconds(2)))
                    {
                        throw new TimeoutException("first recognizer did not report ready");
                    }

                    WriteConfigWithNewTimestamp(temp.ConfigPath, """{"wakeWords":["。"],"locale":"ja_JP","command":"wake"}""");
                    if (!invalidObserved.Wait(TimeSpan.FromSeconds(2)))
                    {
                        throw new TimeoutException("invalid config reload was not observed");
                    }

                    WriteConfigWithNewTimestamp(temp.ConfigPath, """{"wakeWords":["別"],"locale":"ja_JP","command":"wake"}""");
                    if (!secondStarted.Wait(TimeSpan.FromSeconds(2)))
                    {
                        throw new TimeoutException("valid config reload did not restart recognizer");
                    }
                }
                catch (Exception ex)
                {
                    updaterError = ex;
                }
            });
        }
        else if (start == 2)
        {
            secondStarted.Set();
        }

        return StartChild("ready-wait", line =>
        {
            if (start == 1 && line.Contains("recognizer ready:", StringComparison.Ordinal))
            {
                firstReady.Set();
            }
        });
    });

    var (code, output) = CaptureConsole(
        () => runtime.Run(),
        line =>
        {
            if (line.Contains("config reload failed", StringComparison.Ordinal))
            {
                invalidObserved.Set();
            }
        });
    if (updater is not null && !updater.Wait(TimeSpan.FromSeconds(5)))
    {
        return TestOutcome.Fail("config updater task did not finish");
    }

    return code == 0 && starts == 2 && updaterError is null
        ? TestOutcome.Pass()
        : TestOutcome.Fail($"code={code} starts={starts} updater={updaterError?.Message ?? "ok"} output={output}");
}

static bool ResidentDryRunSuppressesCommands()
{
    using var temp = RuntimeTemp();
    var commands = new List<string>();
    var decisions = new List<RuntimeDecision>();
    var runtime = CreateRuntime(
        temp,
        1,
        _ => StartChild("ready-recognize-wake-stop"),
        commands.Add,
        decisions.Add,
        dryRun: true);

    return runtime.Run() == 0
        && commands.Count == 0
        && decisions.Select(decision => decision.Reason).SequenceEqual(["wake", "stop"]);
}

static bool ResidentNormalDispatchesCommands()
{
    using var temp = RuntimeTemp();
    var commands = new List<string>();
    var decisions = new List<RuntimeDecision>();
    var runtime = CreateRuntime(
        temp,
        1,
        _ => StartChild("ready-recognize-wake-stop"),
        commands.Add,
        decisions.Add);

    return runtime.Run() == 0
        && commands.SequenceEqual(["wake", "stop"])
        && decisions.Select(decision => decision.Reason).SequenceEqual(["wake", "stop"]);
}

static TestOutcome ResidentCommandModeSuppressesIdleStopButDispatchesWake()
{
    using var missingStopTemp = RuntimeTemp();
    WriteCommandConfig(missingStopTemp.ConfigPath, stopCommand: null);
    var missingStopCommands = new List<string>();
    var missingStopDecisions = new List<RuntimeDecision>();
    var missingStopRuntime = CreateRuntime(
        missingStopTemp,
        1,
        _ => StartChild("ready-recognize-stop"),
        missingStopCommands.Add,
        missingStopDecisions.Add);
    var missingStopCode = missingStopRuntime.Run();

    using var legacyToggleTemp = RuntimeTemp();
    WriteCommandConfig(legacyToggleTemp.ConfigPath, PlatformDefaults.SuperwhisperToggle);
    var legacyToggleCommands = new List<string>();
    var legacyToggleDecisions = new List<RuntimeDecision>();
    var legacyToggleRuntime = CreateRuntime(
        legacyToggleTemp,
        1,
        _ => StartChild("ready-recognize-stop"),
        legacyToggleCommands.Add,
        legacyToggleDecisions.Add);
    var legacyToggleCode = legacyToggleRuntime.Run();

    using var wakeTemp = RuntimeTemp();
    WriteCommandConfig(wakeTemp.ConfigPath, stopCommand: null);
    var wakeCommands = new List<string>();
    var wakeDecisions = new List<RuntimeDecision>();
    var wakeRuntime = CreateRuntime(
        wakeTemp,
        1,
        _ => StartChild("ready-recognize-wake"),
        wakeCommands.Add,
        wakeDecisions.Add);
    var wakeCode = wakeRuntime.Run();

    var missingConfig = missingStopTemp.Load();
    var legacyConfig = legacyToggleTemp.Load();
    var pureWake = TextMatching.Decide("音声入力", missingConfig);
    var pureMissingStop = TextMatching.Decide("入力ストップ", missingConfig);
    var pureLegacyStop = TextMatching.Decide("入力ストップ", legacyConfig);
    var ok = missingStopCode == 0
        && legacyToggleCode == 0
        && wakeCode == 0
        && pureWake is { Kind: "run-command", Reason: "wake" }
        && pureMissingStop.Kind == "ignore"
        && pureLegacyStop.Kind == "ignore"
        && missingStopCommands.Count == 0
        && legacyToggleCommands.Count == 0
        && wakeCommands.SequenceEqual(["wake"]);
    return ok
        ? TestOutcome.Pass()
        : TestOutcome.Fail($"pureWake={pureWake.Kind}/{pureWake.Reason} missingPure={pureMissingStop.Kind}/{pureMissingStop.Reason} legacyPure={pureLegacyStop.Kind}/{pureLegacyStop.Reason} missingCode={missingStopCode} legacyCode={legacyToggleCode} missingCommands=[{string.Join(',', missingStopCommands)}] legacyCommands=[{string.Join(',', legacyToggleCommands)}] missingDecisions=[{string.Join(',', missingStopDecisions.Select(decision => decision.Reason))}] legacyDecisions=[{string.Join(',', legacyToggleDecisions.Select(decision => decision.Reason))}] wakeCode={wakeCode} wakeCommands=[{string.Join(',', wakeCommands)}]");
}

static bool ResidentCancellationStopsChild()
{
    using var temp = RuntimeTemp();
    using var cancel = new CancellationTokenSource();
    int? childId = null;
    var runtime = CreateRuntime(temp, null, _ =>
    {
        var speech = StartChild("ready-wait");
        childId = speech.Process.Id;
        return speech;
    }, cancellation: cancel.Token);

    var task = Task.Run(runtime.Run);
    SpinWait.SpinUntil(() => childId is not null, TimeSpan.FromSeconds(2));
    cancel.Cancel();
    task.Wait(TimeSpan.FromSeconds(5));
    return task.IsCompleted
        && task.Result == 130
        && childId is not null
        && ProcessIsGone(childId.Value, TimeSpan.FromSeconds(2));
}

static bool DictationRecognizerRetainsOwnershipUntilConfirmedExit()
{
    var exited = false;
    var disposed = false;
    var killCount = 0;
    var hasExitedReads = 0;
    var ended = 0;
    var owner = Task.Run(async () =>
    {
        try
        {
            await SpeechPowerShellDictationRecognizer.RetainUntilProcessExitedAsync(
                () =>
                {
                    if (Interlocked.Increment(ref hasExitedReads) <= 2)
                    {
                        throw new InvalidOperationException("transient observation failure");
                    }

                    return Volatile.Read(ref exited);
                },
                () =>
                {
                    Interlocked.Increment(ref killCount);
                    throw new InvalidOperationException("fixture kill failure");
                },
                TimeSpan.FromMilliseconds(10));
            Interlocked.Increment(ref ended);
        }
        finally
        {
            Volatile.Write(ref disposed, true);
        }
    });

    var retained = SpinWait.SpinUntil(() => Volatile.Read(ref killCount) >= 2, TimeSpan.FromSeconds(1))
        && !owner.IsCompleted
        && !Volatile.Read(ref disposed)
        && Volatile.Read(ref ended) == 0;
    Volatile.Write(ref exited, true);
    return retained
        && owner.Wait(TimeSpan.FromSeconds(1))
        && Volatile.Read(ref disposed)
        && Volatile.Read(ref ended) == 1;
}

static bool TrayOptionsRejectSyntheticWithoutRecordOnly()
{
    try
    {
        _ = TrayOptions.Parse(["--config", "config.json", "--input-wav", "fixture.wav"]);
        return false;
    }
    catch (ArgumentException ex)
    {
        return ex.Message.Contains("--record-only", StringComparison.Ordinal);
    }
}

static bool SingleExeRoutesTrayLaunches() =>
    CliOptions.IsTrayLaunch([])
    && CliOptions.IsTrayLaunch(["--config", "c.json"])
    && CliOptions.IsTrayLaunch(["--config", "c.json", "--paused"])
    && CliOptions.IsTrayLaunch(["--tray-command", "quit"])
    && CliOptions.IsTrayLaunch(["--config", "c.json", "--input-wav", "in.wav", "--record-only", "out"])
    && !CliOptions.IsTrayLaunch(["--self-test"])
    && !CliOptions.IsTrayLaunch(["--config", "c.json", "--dry-run", "--listen-seconds", "5"])
    && !CliOptions.IsTrayLaunch(["--config", "c.json", "--input-wav", "in.wav"])
    && !CliOptions.IsTrayLaunch(["--recognizers"]);

static bool TrayOptionsRejectNumericCommand()
{
    try
    {
        _ = TrayOptions.Parse(["--config", "config.json", "--tray-command", "0"]);
        return false;
    }
    catch (ArgumentException ex)
    {
        return ex.Message.Contains("--tray-command", StringComparison.Ordinal);
    }
}

static bool ProductionTrayFactoryRejectsUnsafeSyntheticSource()
{
    using var temp = RuntimeTemp();
    WriteTrayDictationConfig(temp.ConfigPath, "音声入力");
    var config = ConfigLoader.Load(temp.ConfigPath);
    var factory = new ProductionRuntimeFactory(temp.ConfigPath);
    return Throws<ArgumentException>(() => factory.StartAsync(config, new TrayInputSource("in.wav", null), CancellationToken.None).GetAwaiter().GetResult(), "--record-only")
        && Throws<ArgumentException>(() => factory.StartAsync(config, new TrayInputSource(null, Path.Combine(temp.Dir, "out")), CancellationToken.None).GetAwaiter().GetResult(), "--input-wav")
        && Throws<ArgumentException>(() => factory.StartAsync(config with { Dictation = null }, new TrayInputSource("in.wav", Path.Combine(temp.Dir, "out")), CancellationToken.None).GetAwaiter().GetResult(), "requires a config with dictation");
}

static bool TraySupervisorStartsPausedAndStartIsIdempotent()
{
    using var temp = RuntimeTemp();
    WriteTrayDictationConfig(temp.ConfigPath, "音声入力");
    var factory = new FakeTrayRuntimeFactory();
    var supervisor = new TrayRuntimeSupervisor(temp.ConfigPath, new TrayInputSource("in.wav", Path.Combine(temp.Dir, "out")), factory);
    var initialPaused = supervisor.Snapshot.State == TrayState.Paused;
    supervisor.StartAsync(CancellationToken.None, StartOrigin.User).GetAwaiter().GetResult();
    supervisor.StartAsync(CancellationToken.None, StartOrigin.User).GetAwaiter().GetResult();
    var running = supervisor.Snapshot.State == TrayState.Listening && factory.Started.Count == 1;
    supervisor.PauseAsync(CancellationToken.None).GetAwaiter().GetResult();
    return initialPaused
        && running
        && supervisor.Snapshot.State == TrayState.Paused
        && factory.Started.Single().StopCount == 1;
}

static bool TraySupervisorInvalidReloadKeepsRunningGeneration()
{
    using var temp = RuntimeTemp();
    WriteTrayDictationConfig(temp.ConfigPath, "音声入力");
    var factory = new FakeTrayRuntimeFactory();
    var supervisor = new TrayRuntimeSupervisor(temp.ConfigPath, new TrayInputSource("in.wav", Path.Combine(temp.Dir, "out")), factory);
    supervisor.StartAsync(CancellationToken.None, StartOrigin.User).GetAwaiter().GetResult();
    var generation = supervisor.Snapshot.Generation;
    File.WriteAllText(temp.ConfigPath, """{"wakeWords":["。"],"command":"wake","dictation":{}}""");
    supervisor.ReloadAsync(CancellationToken.None).GetAwaiter().GetResult();
    return supervisor.Snapshot.State == TrayState.Listening
        && supervisor.Snapshot.Generation == generation
        && supervisor.Snapshot.LastError is not null
        && factory.Started.Count == 1
        && factory.Started.Single().StopCount == 0;
}

// verify-mic-port-windows B1: a failed launch, then a menu mic pick (Reload), must not leave the tray off.
static bool TraySupervisorReloadFromErrorKeepsRetry()
{
    using var temp = RuntimeTemp();
    WriteTrayDictationConfig(temp.ConfigPath, "音声入力");
    var factory = new FakeTrayRuntimeFactory { ThrowOnStart = true };
    var supervisor = new TrayRuntimeSupervisor(temp.ConfigPath, new TrayInputSource(null, null), factory);
    supervisor.StartAsync(CancellationToken.None, StartOrigin.Launch).GetAwaiter().GetResult();
    var failed = supervisor.Snapshot.State == TrayState.Error;
    factory.ThrowOnStart = false;
    supervisor.ReloadAsync(CancellationToken.None).GetAwaiter().GetResult();
    var retries = TrayRuntimeSupervisor.ShouldRetryStart(supervisor.Snapshot.State, true, "mic", 1);
    supervisor.StartAsync(CancellationToken.None, StartOrigin.DeviceRetry).GetAwaiter().GetResult();
    return failed && retries
        && supervisor.Snapshot.State == TrayState.Listening
        && factory.Started.Count == 1;
}

static bool TraySupervisorReloadSwitchesToCommandMode()
{
    using var temp = RuntimeTemp();
    WriteTrayDictationConfig(temp.ConfigPath, "音声入力");
    var factory = new FakeTrayRuntimeFactory();
    var supervisor = new TrayRuntimeSupervisor(temp.ConfigPath, new TrayInputSource(null, null), factory);
    supervisor.StartAsync(CancellationToken.None, StartOrigin.User).GetAwaiter().GetResult();
    var generation = supervisor.Snapshot.Generation;
    File.WriteAllText(temp.ConfigPath, """{"wakeWords":["音声入力"],"command":"wake"}""");
    supervisor.ReloadAsync(CancellationToken.None).GetAwaiter().GetResult();
    return supervisor.Snapshot.State == TrayState.Listening
        && supervisor.Snapshot.Generation == generation + 1
        && supervisor.Snapshot.LastError is null
        && factory.Started.Count == 2
        && factory.Started[0].StopCount == 1;
}

static bool TraySupervisorValidReloadStopsOldBeforeNew()
{
    using var temp = RuntimeTemp();
    WriteTrayDictationConfig(temp.ConfigPath, "音声入力");
    var factory = new FakeTrayRuntimeFactory();
    var supervisor = new TrayRuntimeSupervisor(temp.ConfigPath, new TrayInputSource("in.wav", Path.Combine(temp.Dir, "out")), factory);
    supervisor.StartAsync(CancellationToken.None, StartOrigin.User).GetAwaiter().GetResult();
    var first = factory.Started.Single();
    WriteTrayDictationConfig(temp.ConfigPath, "別の起動語");
    supervisor.ReloadAsync(CancellationToken.None).GetAwaiter().GetResult();
    return supervisor.Snapshot.State == TrayState.Listening
        && factory.Started.Count == 2
        && first.StopCount == 1
        && factory.Started[1].StopCount == 0
        && factory.Started[0].StopOrder < factory.Started[1].StartOrder;
}

static bool TraySupervisorRetainsRunAfterStopFailure()
{
    using var temp = RuntimeTemp();
    WriteTrayDictationConfig(temp.ConfigPath, "音声入力");
    var factory = new FakeTrayRuntimeFactory { ThrowOnStop = true };
    var supervisor = new TrayRuntimeSupervisor(temp.ConfigPath, new TrayInputSource("in.wav", Path.Combine(temp.Dir, "out")), factory);
    supervisor.StartAsync(CancellationToken.None, StartOrigin.User).GetAwaiter().GetResult();
    supervisor.PauseAsync(CancellationToken.None).GetAwaiter().GetResult();
    supervisor.StartAsync(CancellationToken.None, StartOrigin.User).GetAwaiter().GetResult();
    return supervisor.Snapshot.State == TrayState.Error
        && supervisor.Snapshot.OwnedChildProcessId == 1234
        && factory.Started.Count == 1
        && factory.Started.Single().StopCount == 1;
}

static bool TrayRetriesStartWhileErrorWithMic()
{
    // 2026-10-05: the Yeti came back 10 s after vanishing, the one start on its return failed, and the tray stayed
    // deaf for 31 and 13 minutes because nothing retried until the device flickered again.
    var retriesWithin10s = Enumerable.Range(1, 5).Select(i => i * 4)
        .Any(ticks => TrayRuntimeSupervisor.ShouldRetryStart(TrayState.Error, changed: false, "マイク (Yeti Nano)", ticks));
    return TrayRuntimeSupervisor.ShouldRetryStart(TrayState.Error, changed: true, "マイク (Yeti Nano)", 4)
        && retriesWithin10s
        && !Enumerable.Range(1, 50).Any(i => TrayRuntimeSupervisor.ShouldRetryStart(TrayState.Error, changed: false, null, i * 4))
        && !Enumerable.Range(1, 50).Any(i => TrayRuntimeSupervisor.ShouldRetryStart(TrayState.Paused, changed: false, "マイク (Yeti Nano)", i * 4));
}

static bool TraySupervisorRetriesQuitAfterStopFailure()
{
    using var temp = RuntimeTemp();
    WriteTrayDictationConfig(temp.ConfigPath, "音声入力");
    var factory = new FakeTrayRuntimeFactory { ThrowOnStop = true };
    var supervisor = new TrayRuntimeSupervisor(temp.ConfigPath, new TrayInputSource("in.wav", Path.Combine(temp.Dir, "out")), factory);
    supervisor.StartAsync(CancellationToken.None, StartOrigin.User).GetAwaiter().GetResult();
    Throws<TimeoutException>(() => supervisor.QuitAsync(CancellationToken.None).GetAwaiter().GetResult(), "runtime did not confirm termination");
    var run = factory.Started.Single();
    var retained = supervisor.Snapshot.State == TrayState.Error
        && supervisor.Snapshot.OwnedChildProcessId == 1234
        && run.StopCount == 1;
    run.ThrowOnStop = false;
    supervisor.QuitAsync(CancellationToken.None).GetAwaiter().GetResult();
    return retained
        && supervisor.Snapshot.State == TrayState.Quitting
        && supervisor.Snapshot.OwnedChildProcessId is null
        && run.StopCount == 2
        && run.DisposeCount == 1;
}

static bool TraySupervisorDisposesFaultedCompletionAndRestarts()
{
    using var temp = RuntimeTemp();
    WriteTrayDictationConfig(temp.ConfigPath, "音声入力");
    var factory = new FakeTrayRuntimeFactory { FaultCompletionOnStart = true };
    var supervisor = new TrayRuntimeSupervisor(temp.ConfigPath, new TrayInputSource("in.wav", Path.Combine(temp.Dir, "out")), factory);
    supervisor.StartAsync(CancellationToken.None, StartOrigin.User).GetAwaiter().GetResult();
    var observed = SpinWait.SpinUntil(
        () => supervisor.Snapshot.State == TrayState.Error && supervisor.Snapshot.OwnedChildProcessId is null,
        TimeSpan.FromSeconds(2));
    factory.FaultCompletionOnStart = false;
    supervisor.StartAsync(CancellationToken.None, StartOrigin.User).GetAwaiter().GetResult();
    return observed
        && factory.Started.Count == 2
        && factory.Started[0].DisposeCount == 1
        && supervisor.Snapshot.State == TrayState.Listening
        && supervisor.Snapshot.OwnedChildProcessId == 1234;
}

static bool TraySupervisorRefreshesChildIdentityWithoutStateChange()
{
    using var temp = RuntimeTemp();
    WriteTrayDictationConfig(temp.ConfigPath, "音声入力");
    var factory = new FakeTrayRuntimeFactory { InitialOwnedChild = null };
    var supervisor = new TrayRuntimeSupervisor(temp.ConfigPath, new TrayInputSource("in.wav", Path.Combine(temp.Dir, "out")), factory);
    supervisor.StartAsync(CancellationToken.None, StartOrigin.User).GetAwaiter().GetResult();
    var generation = supervisor.Snapshot.Generation;
    var run = factory.Started.Single();
    var readsBeforeIdentityChanges = run.OwnedChildReadCount;
    var firstStart = DateTimeOffset.UtcNow.AddSeconds(-10);
    var first = new RecognitionProcessIdentity(4321, firstStart);
    var second = new RecognitionProcessIdentity(4321, firstStart.AddMilliseconds(1));

    run.OwnedChild = first;
    var firstSnapshot = supervisor.Snapshot;
    run.OwnedChild = null;
    var clearedSnapshot = supervisor.Snapshot;
    run.OwnedChild = second;
    var secondSnapshot = supervisor.Snapshot;

    return firstSnapshot.State == TrayState.Listening
        && firstSnapshot.Generation == generation
        && firstSnapshot.OwnedChildProcessId == first.ProcessId
        && firstSnapshot.OwnedChildProcessStartTimeUtc == first.StartTimeUtc
        && clearedSnapshot.OwnedChildProcessId is null
        && clearedSnapshot.OwnedChildProcessStartTimeUtc is null
        && secondSnapshot.Generation == generation
        && secondSnapshot.OwnedChildProcessId == second.ProcessId
        && secondSnapshot.OwnedChildProcessStartTimeUtc == second.StartTimeUtc
        && run.OwnedChildReadCount - readsBeforeIdentityChanges == 3;
}

static bool TraySupervisorRejectsStaleRunDuringSnapshotRace()
{
    using var temp = RuntimeTemp();
    WriteTrayDictationConfig(temp.ConfigPath, "音声入力");
    var first = new RecognitionProcessIdentity(1001, DateTimeOffset.UtcNow.AddSeconds(-20));
    var second = new RecognitionProcessIdentity(2002, DateTimeOffset.UtcNow.AddSeconds(-10));
    var factory = new FakeTrayRuntimeFactory { InitialOwnedChild = first };
    var supervisor = new TrayRuntimeSupervisor(temp.ConfigPath, new TrayInputSource("in.wav", Path.Combine(temp.Dir, "out")), factory);
    supervisor.StartAsync(CancellationToken.None, StartOrigin.User).GetAwaiter().GetResult();
    var oldRun = factory.Started.Single();
    using var blockOldIdentityRead = new ManualResetEventSlim(false);
    oldRun.BlockOwnedChildRead = blockOldIdentityRead;
    oldRun.OwnedChildReadStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
    var readTask = Task.Run(() => supervisor.Snapshot);
    if (!oldRun.OwnedChildReadStarted.Task.Wait(TimeSpan.FromSeconds(1)))
    {
        return false;
    }

    factory.InitialOwnedChild = second;
    WriteTrayDictationConfig(temp.ConfigPath, "別の起動語");
    supervisor.ReloadAsync(CancellationToken.None).GetAwaiter().GetResult();
    blockOldIdentityRead.Set();
    if (!readTask.Wait(TimeSpan.FromSeconds(1)))
    {
        return false;
    }

    var observed = readTask.Result;
    var current = supervisor.Snapshot;
    return factory.Started.Count == 2
        && observed.Generation == current.Generation
        && observed.OwnedChildProcessId == second.ProcessId
        && observed.OwnedChildProcessStartTimeUtc == second.StartTimeUtc;
}

static bool TrayCommandIdentityDoesNotAcquireLease()
{
    using var temp = RuntimeTemp();
    WriteTrayDictationConfig(temp.ConfigPath, "音声入力");
    var originalXdgDataHome = Environment.GetEnvironmentVariable("XDG_DATA_HOME");
    var originalLocalAppData = Environment.GetEnvironmentVariable("LOCALAPPDATA");
    Environment.SetEnvironmentVariable("XDG_DATA_HOME", temp.Dir);
    Environment.SetEnvironmentVariable("LOCALAPPDATA", temp.Dir);
    try
    {
        using var commandIdentity = TraySingleInstance.Identify(temp.ConfigPath);
        var lockExistedBeforeHost = File.Exists(commandIdentity.LockPath);
        using var host = TraySingleInstance.Acquire(temp.ConfigPath);
        using var duplicateHost = TraySingleInstance.Acquire(temp.ConfigPath);
        return !commandIdentity.IsOwner
            && !lockExistedBeforeHost
            && host.IsOwner
            && !duplicateHost.IsOwner
            && commandIdentity.Key == host.Key
            && commandIdentity.PipeName == host.PipeName
            && commandIdentity.LockPath == host.LockPath
            && duplicateHost.PipeName == host.PipeName;
    }
    finally
    {
        Environment.SetEnvironmentVariable("XDG_DATA_HOME", originalXdgDataHome);
        Environment.SetEnvironmentVariable("LOCALAPPDATA", originalLocalAppData);
    }
}

static TestOutcome TrayIpcNoServerErrorIsActionable()
{
    if (!OperatingSystem.IsWindows())
    {
        return TestOutcome.Skip("requires native Windows named pipe client errors");
    }

    try
    {
        TrayIpcServer.SendAsync(
            "voice-switch-test-missing-" + Guid.NewGuid().ToString("N"),
            TrayCommand.ShowStatus,
            TimeSpan.FromMilliseconds(100)).GetAwaiter().GetResult();
        return TestOutcome.Fail("missing tray host command unexpectedly succeeded");
    }
    catch (TimeoutException ex)
    {
        return ex.Message.Contains("Start voice-switch.exe first", StringComparison.Ordinal)
            && ex.Message.Contains(nameof(TrayCommand.ShowStatus), StringComparison.Ordinal)
            ? TestOutcome.Pass()
            : TestOutcome.Fail(ex.Message);
    }
}

static TestOutcome TrayIpcRejectsBadClientThenServesStatus()
{
    if (!OperatingSystem.IsWindows())
    {
        return TestOutcome.Skip("requires native Windows named pipe permissions");
    }

    using var temp = RuntimeTemp();
    WriteTrayDictationConfig(temp.ConfigPath, "音声入力");
    var supervisor = new TrayRuntimeSupervisor(temp.ConfigPath, new TrayInputSource("in.wav", Path.Combine(temp.Dir, "out")), new FakeTrayRuntimeFactory());
    var pipe = "voice-switch-test-" + Guid.NewGuid().ToString("N");
    var server = new TrayIpcServer(pipe, supervisor);
    try
    {
        using (var client = new NamedPipeClientStream(".", pipe, PipeDirection.InOut, PipeOptions.Asynchronous))
        {
            client.Connect(2000);
            Thread.Sleep(2600);
        }

        var bad = SendRawIpc(pipe, "0");
        var good = TrayIpcServer.SendAsync(pipe, TrayCommand.ShowStatus, TimeSpan.FromSeconds(5)).GetAwaiter().GetResult();
        using var badDocument = JsonDocument.Parse(bad);
        using var goodDocument = JsonDocument.Parse(good);
        return badDocument.RootElement.GetProperty("ok").GetBoolean() == false
            && goodDocument.RootElement.GetProperty("Snapshot").GetProperty("State").GetString() == nameof(TrayState.Paused)
            ? TestOutcome.Pass()
            : TestOutcome.Fail("bad client was not rejected before valid status");
    }
    finally
    {
        server.DisposeAsync().AsTask().GetAwaiter().GetResult();
    }
}

static TestOutcome TrayIpcTimesOutUnreadResponseThenServesStatus()
{
    if (!OperatingSystem.IsWindows())
    {
        return TestOutcome.Skip("requires native Windows named pipe permissions");
    }

    using var temp = RuntimeTemp();
    WriteTrayDictationConfig(temp.ConfigPath, "音声入力");
    var supervisor = new TrayRuntimeSupervisor(temp.ConfigPath, new TrayInputSource("in.wav", Path.Combine(temp.Dir, "out")), new FakeTrayRuntimeFactory());
    var pipe = "voice-switch-test-" + Guid.NewGuid().ToString("N");
    var diagnosticsCalls = 0;
    var server = new TrayIpcServer(pipe, supervisor, diagnostics: () =>
    {
        var snapshot = supervisor.Snapshot;
        return Interlocked.Increment(ref diagnosticsCalls) == 1
            ? new TrayDiagnostics(snapshot, [new TrayMenuDiagnostic("oversized", new string('x', 8 * 1024 * 1024), true)], true, "checked", Environment.ProcessId)
            : new TrayDiagnostics(snapshot, [], true, "checked", Environment.ProcessId);
    });

    NamedPipeClientStream? unreadClient = null;
    TestOutcome outcome;
    try
    {
        unreadClient = new NamedPipeClientStream(".", pipe, PipeDirection.InOut, PipeOptions.Asynchronous);
        unreadClient.Connect(2000);
        unreadClient.Write(Encoding.UTF8.GetBytes(nameof(TrayCommand.ShowStatus) + "\n"));
        Thread.Sleep(2600);

        var good = TrayIpcServer.SendAsync(pipe, TrayCommand.ShowStatus, TimeSpan.FromSeconds(5)).GetAwaiter().GetResult();
        using var goodDocument = JsonDocument.Parse(good);
        outcome = Volatile.Read(ref diagnosticsCalls) >= 2
            && goodDocument.RootElement.GetProperty("Snapshot").GetProperty("State").GetString() == nameof(TrayState.Paused)
            ? TestOutcome.Pass()
            : TestOutcome.Fail("unread client blocked subsequent status response");
    }
    catch (Exception ex)
    {
        outcome = TestOutcome.Fail(ex.Message);
    }

    var dispose = server.DisposeAsync().AsTask();
    var disposed = dispose.Wait(TimeSpan.FromSeconds(5));
    unreadClient?.Dispose();
    return disposed
        ? outcome
        : TestOutcome.Fail("server dispose did not finish after unread client timeout");
}

static bool ProcessIsGone(int processId, TimeSpan timeout)
{
    return SpinWait.SpinUntil(() =>
    {
        try
        {
            using var process = Process.GetProcessById(processId);
            return process.HasExited;
        }
        catch (ArgumentException)
        {
            return true;
        }
        catch (InvalidOperationException)
        {
            return true;
        }
    }, timeout);
}

static bool Rejects(string json, string message)
{
    var path = Path.Combine(Path.GetTempPath(), $"voice-switch-{Guid.NewGuid():N}.json");
    File.WriteAllText(path, json);
    try
    {
        ConfigLoader.Load(path);
        return false;
    }
    catch (InvalidDataException ex)
    {
        return ex.Message.Contains(message);
    }
    finally
    {
        File.Delete(path);
    }
}

static bool Throws<T>(Action action, string message) where T : Exception
{
    try
    {
        action();
        return false;
    }
    catch (T ex)
    {
        return ex.Message.Contains(message, StringComparison.Ordinal);
    }
}

static string SendRawIpc(string pipeName, string line)
{
    using var client = new NamedPipeClientStream(".", pipeName, PipeDirection.InOut, PipeOptions.Asynchronous);
    client.Connect(2000);
    using var writer = new StreamWriter(client, new UTF8Encoding(false), leaveOpen: true) { AutoFlush = true };
    using var reader = new StreamReader(client, Encoding.UTF8, leaveOpen: true);
    writer.WriteLine(line);
    return reader.ReadLine() ?? "";
}

static TestRuntime RuntimeTemp()
{
    var dir = Path.Combine(Path.GetTempPath(), $"voice-switch-runtime-{Guid.NewGuid():N}");
    Directory.CreateDirectory(dir);
    var configPath = Path.Combine(dir, "config.json");
    File.WriteAllText(configPath, System.Text.Json.JsonSerializer.Serialize(new
    {
        wakeWords = new[] { "音声入力" },
        locale = "ja_JP",
        command = "wake",
        stopWords = new[] { "入力ストップ" },
        stopCommand = "stop"
    }));
    return new TestRuntime(dir, configPath);
}

static void WriteTrayDictationConfig(string path, string wakeWord)
{
    File.WriteAllText(path, System.Text.Json.JsonSerializer.Serialize(new
    {
        wakeWords = new[] { wakeWord },
        locale = "ja_JP",
        command = "wake",
        stopWords = new[] { "入力ストップ" },
        stopCommand = "stop",
        dictation = new { startTimeoutMs = 3000, endSilenceMs = 1200, maxSeconds = 60 }
    }));
}

static (int Code, string Output) CaptureConsole(Func<int> action, Action<string>? observeLine = null)
{
    var originalOut = Console.Out;
    var originalError = Console.Error;
    using var writer = new CapturingTextWriter(observeLine);
    try
    {
        Console.SetOut(writer);
        Console.SetError(writer);
        var code = action();
        return (code, writer.ToString());
    }
    finally
    {
        Console.SetOut(originalOut);
        Console.SetError(originalError);
    }
}

static ResidentRuntime CreateRuntime(
    TestRuntime temp,
    int? listenSeconds,
    Func<VoiceSwitchConfig, ISpeechProcess> startRecognizer,
    Action<string>? runCommand = null,
    Action<RuntimeDecision>? observeDecision = null,
    bool dryRun = false,
    CancellationToken cancellation = default) =>
    new(temp.ConfigPath, temp.Load(), listenSeconds, startRecognizer, runCommand ?? (_ => { }), observeDecision ?? (_ => { }), dryRun, cancellation);

static void WriteConfigWithNewTimestamp(string path, string json)
{
    var previous = File.GetLastWriteTimeUtc(path);
    File.WriteAllText(path, json);
    for (var i = 1; File.GetLastWriteTimeUtc(path) <= previous && i <= 20; i++)
    {
        File.SetLastWriteTimeUtc(path, previous.AddMilliseconds(i));
    }
}

static void WriteCommandConfig(string path, string? stopCommand)
{
    var properties = new Dictionary<string, object?>
    {
        ["wakeWords"] = new[] { "音声入力" },
        ["locale"] = "ja_JP",
        ["command"] = "wake",
        ["stopWords"] = new[] { "入力ストップ" }
    };
    if (stopCommand is not null)
    {
        properties["stopCommand"] = stopCommand;
    }

    File.WriteAllText(path, System.Text.Json.JsonSerializer.Serialize(properties));
}

static TestSpeechProcess StartChild(string mode, Action<string>? observeLine = null)
{
    var process = Process.Start(ChildStartInfo(mode)) ?? throw new InvalidOperationException("child failed to start");
    return new TestSpeechProcess(process, observeLine);
}

static ProcessStartInfo ChildStartInfo(string mode)
{
    var dll = Assembly.GetEntryAssembly()?.Location ?? throw new InvalidOperationException("test assembly path not found");
    var host = Environment.ProcessPath ?? "dotnet";
    var isDotnetHost = Path.GetFileNameWithoutExtension(host).Equals("dotnet", StringComparison.OrdinalIgnoreCase);
    var arguments = isDotnetHost ? $"\"{dll}\" --child {mode}" : $"--child {mode}";
    return new ProcessStartInfo(host, arguments)
    {
        RedirectStandardOutput = true,
        RedirectStandardError = true,
        StandardOutputEncoding = System.Text.Encoding.UTF8,
        StandardErrorEncoding = System.Text.Encoding.UTF8,
        UseShellExecute = false,
        CreateNoWindow = true,
    };
}

static int Child(string mode)
{
    Console.OutputEncoding = System.Text.Encoding.UTF8;
    return mode switch
    {
        "exit-clean" => 0,
        "stderr-error" => ChildStderrError(),
        "ready-wait" => ChildReadyWait(),
        "ready-immediate-exit" => ChildReadyImmediateExit(),
        "ready-recognize-wake-stop" => ChildReadyRecognizeWakeStop(),
        "ready-recognize-stop" => ChildReadyRecognize("入力ストップ", 0.88),
        "ready-recognize-wake" => ChildReadyRecognize("音声入力", 0.99),
        "job-parent" => ChildJobParent(),
        _ => 2,
    };
}

static int ChildJobParent()
{
    var powershell = ChildProcessJob.Start(new ProcessStartInfo("powershell.exe", "-NoProfile -NonInteractive -Command Start-Sleep 60")
    {
        UseShellExecute = false,
        CreateNoWindow = true
    });
    Console.WriteLine(powershell.Id);
    Console.Out.Flush();
    Thread.Sleep(Timeout.Infinite);
    return 0;
}

static int ChildStderrError()
{
    Console.Error.WriteLine("fixture real error");
    return 3;
}

static int ChildReadyWait()
{
    Console.WriteLine("{\"type\":\"diagnostic\",\"message\":\"recognizer ready: ja-JP fixture\"}");
    while (true)
    {
        Thread.Sleep(100);
    }
}

static int ChildReadyImmediateExit()
{
    Console.WriteLine("{\"type\":\"diagnostic\",\"message\":\"recognizer ready: ja-JP fixture\"}");
    Console.Out.Flush();
    return 0;
}

static int ChildReadyRecognizeWakeStop()
{
    Console.OutputEncoding = System.Text.Encoding.UTF8;
    Console.WriteLine("{\"type\":\"diagnostic\",\"message\":\"recognizer ready: ja-JP fixture\"}");
    Console.WriteLine("{\"type\":\"recognized\",\"text\":\"音声入力\",\"confidence\":0.99}");
    Console.WriteLine("{\"type\":\"recognized\",\"text\":\"入力ストップ\",\"confidence\":0.88}");
    Console.Out.Flush();
    Thread.Sleep(1500);
    return 0;
}

static int ChildReadyRecognize(string text, double confidence)
{
    Console.OutputEncoding = System.Text.Encoding.UTF8;
    Console.WriteLine("{\"type\":\"diagnostic\",\"message\":\"recognizer ready: ja-JP fixture\"}");
    Console.WriteLine(System.Text.Json.JsonSerializer.Serialize(new { type = "recognized", text, confidence }));
    Console.Out.Flush();
    Thread.Sleep(1500);
    return 0;
}

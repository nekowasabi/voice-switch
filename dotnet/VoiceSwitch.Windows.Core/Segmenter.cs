namespace VoiceSwitch.Windows.Core;

public sealed class Segmenter
{
    public const double Rate = 16000.0;
    public const int FrameLength = 480;

    private VoiceSwitchConfig config;
    private float floor = 0.001f;
    private readonly Queue<float[]> ring = new();
    private readonly List<float[]> utterance = new();
    private readonly List<float[]> tail = new();
    private int ringSamples;
    private int utteranceSamples;
    private int silentSamples;
    private int silent;
    private int lastProbeSamples;
    private bool skipping;
    private float lastRms;
    private double levelSum;
    private int levelCount;

    public Segmenter(VoiceSwitchConfig config)
    {
        this.config = config;
    }

    // Mac seg.cfg = config.cfg: a reloaded config takes effect from the next frame.
    public VoiceSwitchConfig Config { set => config = value; }
    public bool LastWasSpeech { get; private set; }
    public bool AdaptFloor { get; set; } = true;
    public bool HasOpenUtterance => utterance.Count > 0;
    public bool IsSkipping => skipping;
    public float Floor => floor;
    public float? WhisperRms => config.WhisperMode == true ? Math.Max(0.0002f, 1.5f * floor) : null;
    public float LastRms => lastRms;
    private float Relative => floor * (config.VadRatio ?? 3f);
    private float Minimum => config.VadMinRMS ?? 0.005f;
    private bool QuietRoom => config.WhisperMode == true && Relative < Minimum / 2;

    public float Threshold
    {
        get
        {
            if (!QuietRoom) return Math.Max(Relative, Minimum);
            // Why: A lower release threshold keeps weak consonants together without making noise open an utterance.
            var onset = Math.Max(Relative, 0.0002f);
            return Math.Min(Minimum, HasOpenUtterance ? Math.Max(1.5f * floor, onset / 2) : onset);
        }
    }

    // The floor only adapts while quiet, so steady sound above the threshold reads as speech forever. Once the
    // recognizer heard no wake word in the over-cap head, that sound is the room, and its mean level becomes the floor.
    public void RebaseFloor()
    {
        if (skipping && levelCount > 0)
        {
            floor = Math.Max(floor, (float)(levelSum / levelCount));
        }
    }

    public void Reset()
    {
        ring.Clear();
        utterance.Clear();
        tail.Clear();
        ringSamples = 0;
        utteranceSamples = 0;
        silentSamples = 0;
        silent = 0;
        lastProbeSamples = 0;
        skipping = false;
        LastWasSpeech = false;
    }

    // Mac probe(). Exact equality fires each gap once per pause, not on every silent frame after it.
    public SegmenterProbe? Probe()
    {
        // An action wake word gets the silence-gap probes without EarlyWakeMs; speech-interval probes stay opt-in.
        if ((config.EarlyWakeMs is null && (config.Windows?.Actions ?? []).Length == 0)
            || utterance.Count == 0
            || skipping
            || utteranceSamples < MsToSamples(config.MinSpeechMs ?? 300))
        {
            return null;
        }

        var gap = silentSamples == 2 * FrameLength || silentSamples == DictationBoundaries.PrefixGapSamples;
        if (!gap && (config.EarlyWakeMs is not int every || utteranceSamples - lastProbeSamples < MsToSamples(every)))
        {
            return null;
        }

        lastProbeSamples = utteranceSamples;
        return new SegmenterProbe(Flatten(utterance), silentSamples);
    }

    public SegmenterEvent? Push(float[] frame)
    {
        var preroll = Frames(config.PrerollMs ?? 300);
        var hangover = Frames(config.HangoverMs ?? 300);
        var hangoverSamples = Frames(config.HangoverMs ?? 300) * FrameLength;
        var minSamples = MsToSamples(config.MinSpeechMs ?? 300);
        var maxSamples = (int)((config.MaxSeconds ?? 2.5) * Rate);
        var speech = IsSpeech(frame);
        LastWasSpeech = speech;

        if (utterance.Count == 0)
        {
            ring.Enqueue(frame);
            ringSamples += frame.Length;
            while (ring.Count > preroll)
            {
                ringSamples -= ring.Dequeue().Length;
            }

            if (speech)
            {
                utterance.AddRange(ring);
                utteranceSamples = ringSamples;
                lastProbeSamples = ringSamples - frame.Length;
                silent = 0;
                silentSamples = 0;
                levelSum = lastRms;
                levelCount = 1;
            }

            return null;
        }

        silent = speech ? 0 : silent + 1;
        silentSamples = speech ? 0 : silentSamples + frame.Length;
        levelSum += lastRms;
        levelCount++;
        SegmenterEvent? head = null;
        // Why: If the cap and silence coincide, a tail without a preceding head would discard the wake word.
        var closing = silentSamples >= hangoverSamples;
        if (utteranceSamples <= maxSamples + hangoverSamples || (!skipping && closing))
        {
            utterance.Add(frame);
            utteranceSamples += frame.Length;
        }
        else if (!skipping)
        {
            skipping = true;
            head = SegmenterEvent.Head(Flatten(utterance.Append(frame)));
            // Mac tailFrames: seeded from the head so a stop word straddling the cap is whole in the tail.
            tail.AddRange(utterance.Skip(1).Append(frame));
        }
        else
        {
            tail.Add(frame);
            if (tail.Count > utterance.Count) tail.RemoveAt(0);
        }

        if (!closing)
        {
            return head;
        }

        // An utterance past the cap was heard only up to the head; its last stretch is where a stop word ends it (Mac .tail).
        var done = !skipping && utteranceSamples - hangoverSamples >= minSamples ? SegmenterEvent.Utterance(Flatten(utterance))
            : skipping && tail.Count > 0 ? SegmenterEvent.Tail(Flatten(tail))
            : null;
        utterance.Clear();
        tail.Clear();
        ring.Clear();
        ringSamples = 0;
        utteranceSamples = 0;
        silentSamples = 0;
        lastProbeSamples = 0;
        skipping = false;
        return done;
    }

    public SegmenterEvent? Flush()
    {
        if (utterance.Count == 0)
        {
            return null;
        }

        var minSamples = MsToSamples(config.MinSpeechMs ?? 300);
        var done = !skipping && utteranceSamples >= minSamples
            ? SegmenterEvent.Utterance(Flatten(utterance))
            : null;
        utterance.Clear();
        tail.Clear();
        ring.Clear();
        ringSamples = 0;
        utteranceSamples = 0;
        silentSamples = 0;
        silent = 0;
        lastProbeSamples = 0;
        skipping = false;
        LastWasSpeech = false;
        return done;
    }

    public static int Frames(int ms) =>
        Math.Max(1, ms * (int)Rate / 1000 / FrameLength);

    private static int MsToSamples(int ms) =>
        Math.Max(1, (int)Math.Round(ms * Rate / 1000.0, MidpointRounding.AwayFromZero));

    private bool IsSpeech(float[] frame)
    {
        var rms = MathF.Sqrt(frame.Aggregate(0f, (sum, sample) => sum + sample * sample) / frame.Length);
        lastRms = rms;
        var speech = rms > Threshold;
        // Why: mirrors Segmenter.swift liveRoomRMS; a muted or starting device must not pull the floor to zero.
        if (!speech && AdaptFloor && rms >= 0.00003f)
        {
            var weight = QuietRoom && rms < floor ? 0.2f : 0.05f;
            floor = floor * (1 - weight) + rms * weight;
        }

        return speech;
    }

    private static float[] Flatten(IEnumerable<float[]> frames) =>
        frames.SelectMany(frame => frame).ToArray();
}

public sealed record SegmenterEvent(string Kind, float[] Samples)
{
    public static SegmenterEvent Utterance(float[] samples) => new("utterance", samples);
    public static SegmenterEvent Head(float[] samples) => new("head", samples);
    public static SegmenterEvent Tail(float[] samples) => new("tail", samples);
}

public sealed record SegmenterProbe(float[] Samples, long TailSilenceSamples);

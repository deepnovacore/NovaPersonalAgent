/** Plays one 24 kHz s16le mono clip at a time across the app's windows; starting another one stops the first. */
export const PCM_SAMPLE_RATE = 24000;

export type PcmPlayback = {
    /** Resolves when the clip ends or is stopped; `true` only when it played to the end. */
    done: Promise<boolean>;
    stop(): void;
    /** Seconds played so far, 0..duration. */
    position(): number;
    duration: number;
    /** False when it was stopped before any sound came out. */
    started(): boolean;
};

let context: AudioContext | undefined;
let current: PcmPlayback | undefined;
/** The output device is released once nothing has played for a moment; replays within it start at once. */
const IDLE_MS = 1500;
let idle: ReturnType<typeof setTimeout> | undefined;

/** The chat and settings windows share an origin: the later start stops the earlier one, with one winner when both start at once. */
let windows: BroadcastChannel | null | undefined;
const windowId = Math.random();
let startedAt = 0;
function announce(): void {
    if (windows === undefined) {
        windows = typeof BroadcastChannel === "function" ? new BroadcastChannel("nova:pcm-player") : null;
        if (windows) windows.onmessage = ({ data }) => { if (data?.at > startedAt || data?.at === startedAt && data.id > windowId) stopPcm(); };
    }
    startedAt = Date.now();
    windows?.postMessage({ at: startedAt, id: windowId });
}

export function pcmSamples(pcm: Uint8Array): Float32Array<ArrayBuffer> {
    const count = Math.floor(pcm.byteLength / 2), view = new DataView(pcm.buffer, pcm.byteOffset, count * 2);
    const samples = new Float32Array(count);
    for (let index = 0; index < count; index++) samples[index] = view.getInt16(index * 2, true) / 32768;
    return samples;
}

/** Peak per bar, 0..1, normalized to the loudest bar; an all-silent clip stays flat. */
export function pcmPeaks(pcm: Uint8Array, bars: number): number[] {
    const samples = pcmSamples(pcm), peaks = Array.from({ length: bars }, (_, bar) => {
        let peak = 0;
        const end = Math.floor((bar + 1) * samples.length / bars);
        for (let index = Math.floor(bar * samples.length / bars); index < end; index++) peak = Math.max(peak, Math.abs(samples[index]!));
        return peak;
    });
    const loudest = Math.max(...peaks, 0);
    return loudest > 0 ? peaks.map(peak => peak / loudest) : peaks;
}

export function stopPcm(): void {
    current?.stop();
}

/** Call from a user gesture so the context may start. `signal` ends the clip, also while the context is still resuming. */
export async function playPcm(pcm: Uint8Array, signal?: AbortSignal): Promise<PcmPlayback> {
    stopPcm();
    announce();
    const samples = pcmSamples(pcm);
    if (!samples.length) throw Error("empty_audio");
    clearTimeout(idle);
    if (!context || context.state === "closed") context = new AudioContext();
    const audio = context;
    const buffer = audio.createBuffer(1, samples.length, PCM_SAMPLE_RATE);
    buffer.copyToChannel(samples, 0);
    const source = audio.createBufferSource();
    source.buffer = buffer;
    source.connect(audio.destination);
    let settle!: (ended: boolean) => void, finished = false, startTime: number | undefined;
    const done = new Promise<boolean>(resolve => { settle = resolve; });
    const finish = (ended: boolean) => {
        if (finished) return;
        finished = true;
        source.onended = null;
        try { source.stop(); } catch { /* never started */ }
        source.disconnect();
        if (current === playback) {
            current = undefined;
            clearTimeout(idle);
            idle = setTimeout(() => { if (!current) void audio.suspend().catch(() => { /* keeps running; the next clip resumes it anyway */ }); }, IDLE_MS);
        }
        settle(ended);
    };
    const playback: PcmPlayback = {
        done, duration: buffer.duration, started: () => startTime !== undefined, stop: () => finish(false),
        position: () => startTime === undefined ? 0 : Math.min(buffer.duration, Math.max(0, audio.currentTime - startTime)),
    };
    // Claimed before awaiting so a newer clip can cancel this one while the context resumes.
    current = playback;
    source.onended = () => finish(true);
    if (signal?.aborted) finish(false);
    else signal?.addEventListener("abort", () => finish(false), { once: true });
    try {
        // Unconditional: the state still reads as running while a suspend is on its way.
        await audio.resume();
        if (!finished) { source.start(); startTime = audio.currentTime; }
    } catch (error) { finish(false); throw error; }
    return playback;
}

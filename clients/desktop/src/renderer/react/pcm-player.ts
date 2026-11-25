/** Plays one 24 kHz s16le mono clip at a time in this window; starting another one stops the first. */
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

/** Call from a user gesture so the context may start. */
export async function playPcm(pcm: Uint8Array): Promise<PcmPlayback> {
    stopPcm();
    const samples = pcmSamples(pcm);
    if (!samples.length) throw Error("empty_audio");
    const audio = context ??= new AudioContext();
    const buffer = audio.createBuffer(1, samples.length, PCM_SAMPLE_RATE);
    buffer.copyToChannel(samples, 0);
    const source = audio.createBufferSource();
    source.buffer = buffer;
    source.connect(audio.destination);
    let settle!: (ended: boolean) => void, finished = false, startedAt: number | undefined;
    const done = new Promise<boolean>(resolve => { settle = resolve; });
    const finish = (ended: boolean) => {
        if (finished) return;
        finished = true;
        source.onended = null;
        try { source.stop(); } catch { /* never started */ }
        source.disconnect();
        if (current === playback) current = undefined;
        settle(ended);
    };
    const playback: PcmPlayback = {
        done, duration: buffer.duration, started: () => startedAt !== undefined, stop: () => finish(false),
        position: () => startedAt === undefined ? 0 : Math.min(buffer.duration, Math.max(0, audio.currentTime - startedAt)),
    };
    // Claimed before awaiting so a newer clip can cancel this one while the context resumes.
    current = playback;
    source.onended = () => finish(true);
    try {
        if (audio.state !== "running") await audio.resume();
        if (!finished) { source.start(); startedAt = audio.currentTime; }
    } catch (error) { finish(false); throw error; }
    return playback;
}

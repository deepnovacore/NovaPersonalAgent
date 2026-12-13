import { useCallback, useEffect, useRef, useState } from 'react';
import { t, message as localized } from '../../locale.mjs';
import { playPcm, stopPcm } from '../pcm-player';

export type PreviewState = 'idle' | 'loading' | 'playing';
// One short sentence per UI language; the same text goes to whichever voice is being tried.
export const PREVIEW_SENTENCE = '你好，我是{0}。这是当前音色的试听。';
// Closed error codes from main; the service's own text never reaches the page.
export const PREVIEW_MESSAGES: Record<string, string> = {
    speech_not_configured: '语音合成还没配置完整，请补全服务地址与密钥。',
    speech_auth: '密钥被服务拒绝，请检查是否填错或已失效。',
    speech_voice: '这个音色当前不可用，请换一个，或检查模型与音色 ID。',
    speech_timeout: '合成超时，请稍后重试。',
    speech_network: '无法连接语音服务，请检查地址与网络。',
    speech_failed: '试听失败，请检查语音合成配置后重试。',
};

/** Tries the voice of the unsaved form: synthesize in main, play here. A second click while busy stops it. */
export function useVoicePreview(api: any, buildDraft: () => any, assistantName: string) {
    const [state, setState] = useState<PreviewState>('idle'), [message, setMessage] = useState<any>('');
    const run = useRef(0);
    const stop = useCallback(() => { run.current++; stopPcm(); void Promise.resolve(api?.cancelPreviewVoice?.()).catch(() => { }); setState('idle'); }, [api]);
    // Leaving the page ends any sound and the request behind it.
    useEffect(() => () => { run.current++; stopPcm(); void Promise.resolve(api?.cancelPreviewVoice?.()).catch(() => { }); }, [api]);
    const start = async () => {
        const id = ++run.current;
        setMessage('');
        setState('loading');
        let reply: any;
        try { reply = await api.previewVoice(buildDraft(), t(PREVIEW_SENTENCE, assistantName)); } catch { reply = { ok: false, code: 'speech_failed' }; }
        if (id !== run.current) return;
        if (reply?.ok !== true) {
            setState('idle');
            if (reply?.code !== 'cancelled') setMessage(localized(PREVIEW_MESSAGES[reply?.code] ?? PREVIEW_MESSAGES.speech_failed!));
            return;
        }
        try {
            const playback = await playPcm(reply.pcm instanceof Uint8Array ? reply.pcm : new Uint8Array(reply.pcm));
            if (id !== run.current) { playback.stop(); return; }
            setState('playing');
            await playback.done;
        } catch { if (id === run.current) setMessage(localized('无法播放音频。')); }
        if (id === run.current) setState('idle');
    };
    // A result describes the form it was made from; once that changes it no longer applies.
    const clear = useCallback(() => setMessage(''), []);
    return { state, message, clear, toggle: () => { if (state === 'idle') void start(); else stop(); } };
}

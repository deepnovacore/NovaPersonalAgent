import React, { useCallback, useEffect, useState } from 'react';
import { t, currentLanguage } from '../../locale.mjs';

/** 设置 › 通用 › 启动与后台: one switch; registering the background host, handing settings over and resuming work is the app's job. */
const LIMITATIONS: Record<string, { text: string; link: string; category: string }> = {
    chatgpt: { text: '对话模型用的是 ChatGPT 账号，关掉后后台只能整理记忆，不能对话和执行任务', link: '换成 API 密钥', category: 'secrets' },
    local: { text: '对话模型用的是本地模型，关掉后后台只能整理记忆，不能对话和执行任务', link: '换成云端模型', category: 'models' },
};

function runWindow(run: { from: string; to: string } | null): string {
    if (!run) return '';
    const from = new Date(run.from), to = new Date(run.to);
    if (!Number.isFinite(from.getTime()) || !Number.isFinite(to.getTime())) return '';
    const locale = currentLanguage() === 'en' ? 'en' : 'zh-CN';
    const time = (d: Date) => d.toLocaleTimeString(locale, { hour: '2-digit', minute: '2-digit', hour12: false });
    const today = new Date().toDateString() === from.toDateString();
    const day = today ? t('今天') : from.toLocaleDateString(locale, { month: 'numeric', day: 'numeric' });
    return `${day} ${time(from)}–${time(to)}`;
}

export function BackgroundHandoffPanel({ api, onNavigate }: { api: any; onNavigate: (category: string) => void }) {
    const [status, setStatus] = useState<any>(null), [busy, setBusy] = useState(false), [failure, setFailure] = useState('');
    const refresh = useCallback(() => { void Promise.resolve(api?.backgroundStatus?.()).then(setStatus).catch(() => { }); }, [api]);
    useEffect(() => { refresh(); }, [refresh]);
    useEffect(() => { window.addEventListener('focus', refresh); return () => window.removeEventListener('focus', refresh); }, [refresh]);
    // Registration finishes with the next launch when the runtime has not started yet; look again until it settles.
    useEffect(() => { if (status?.state !== 'preparing' && status?.state !== 'waiting') return; const timer = setInterval(refresh, status.state === 'waiting' ? 5000 : 1000); return () => clearInterval(timer); }, [status?.state, refresh]);
    if (!api?.backgroundStatus || !status?.supported) return null;
    const preparing = busy || status.state === 'preparing', on = busy ? !status.enabled : status.enabled;
    const toggle = (value: boolean) => {
        setBusy(true); setFailure('');
        void Promise.resolve(api.setBackground(value)).then((next: any) => { setStatus(next); if (next?.failure) setFailure(next.failure); })
            .catch(() => setFailure('register_failed')).finally(() => setBusy(false));
    };
    const settled = status.enabled && !preparing && status.state === 'ready';
    const limitation = settled ? LIMITATIONS[status.limitation] : undefined, last = runWindow(status.lastRun);
    return <div className="background-handoff" data-state={preparing ? 'preparing' : status.state}>
        <div className="background-handoff-copy">
            <b id="background-handoff-label">{t('关掉 NearSide 后在后台继续')}</b>
            <span>{t('定时任务、记忆整理和没做完的活照常进行，再打开时自动接回。')}</span>
            {preparing && on && <p className="background-handoff-status" role="status"><span className="background-handoff-spinner" aria-hidden="true" />{t('正在准备后台…')}</p>}
            {!busy && status.enabled && status.state === 'waiting' && <p className="background-handoff-status" role="status">{t('NearSide 启动好后开始准备后台')}</p>}
            {(failure || (!busy && status.enabled && status.state === 'failed')) && <p className="background-handoff-status" data-tone="warning" role="alert">{t('后台服务没能启动，再试一次')}</p>}
            {limitation && <p className="background-handoff-status" data-tone="warning"><i aria-hidden="true" />{t(limitation.text)} · <button type="button" className="link-button" onClick={() => onNavigate(limitation.category)}>{t(limitation.link)}</button></p>}
            {settled && !limitation && <p className="background-handoff-status" data-tone="ok" role="status"><i aria-hidden="true" />{t('已就绪 · 关掉后由后台接着做')}</p>}
            {settled && <details className="background-handoff-details">
                <summary>{t('详情')}</summary>
                <dl>
                    <dt>{t('数据')}</dt><dd>{t('和这里同一份，不复制')} · <code>{status.dataRoot}</code></dd>
                    <dt>{t('模型与密钥')}</dt><dd>{t('沿用这里的设置；后台读不到钥匙串，所以存了一份只有你能读的副本')} · <code>{status.serviceHome}</code></dd>
                    {last && <><dt>{t('上次后台')}</dt><dd>{last}</dd></>}
                </dl>
            </details>}
        </div>
        <input type="checkbox" role="switch" aria-labelledby="background-handoff-label" checked={on} disabled={busy} onChange={e => toggle(e.target.checked)} />
    </div>;
}

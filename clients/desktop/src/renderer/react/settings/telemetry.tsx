import React, { useCallback, useEffect, useState } from 'react';
import { ShieldCheck } from 'lucide-react';
import { Action, Card, Field } from './controls';
import { t } from '../../locale.mjs';

/** 隐私与数据: the daily active signal and usage statistics, owned by main (board ④). */
export function TelemetryCard({ api }: any) {
    const [state, setState] = useState<any>(null), [busy, setBusy] = useState(false), [preview, setPreview] = useState<any>(null), [sent, setSent] = useState(false);
    const refresh = useCallback(() => { void Promise.resolve(api?.state?.()).then(setState).catch(() => { }); }, [api]);
    const load = useCallback(() => Promise.resolve(api?.preview?.()).then(setPreview), [api]);
    useEffect(() => { refresh(); return api?.onChanged?.(() => { refresh(); setPreview((open: any) => { if (open) void load().catch(() => { }); return open; }); }); }, [api, refresh, load]);
    if (!api?.state) return null;
    const live = state?.configured === true;
    const set = (key: string, value: boolean) => { setBusy(true); void Promise.resolve(api.set(key, value)).then(setState).catch(() => { }).finally(() => setBusy(false)); };
    const body = preview && (sent ? preview.lastSent : preview.pending);
    return <Card title="发送给 NearSide" icon={ShieldCheck} description={live ? '活跃信号每天发一次，只含随机编号、版本和平台。使用统计只含次数、分类和耗时分档，从不包含对话、记忆、文件或任何你写的文字。' : '这个版本没有配置统计地址，不会发送任何内容。'}>
        <Field label="每日活跃信号" type="checkbox" value={live && state.dailyActive} disabled={busy || !live} onChange={(value: boolean) => set('dailyActive', value)} />
        <Field label="使用统计与错误报告" type="checkbox" value={live && state.usage} disabled={busy || !live} onChange={(value: boolean) => set('usage', value)} />
        <div className="telemetry-actions">
            <Action id="telemetry-content" aria-expanded={preview !== null} action={() => preview ? setPreview(null) : load()}>{t('查看发送内容')}</Action>
            <Action id="telemetry-docs" variant="ghost" action={() => api.openDocs()}>{t('字段说明')} · GitHub ↗</Action>
        </div>
        {preview && <div className="telemetry-content">
            <div role="tablist" aria-label={t('发送内容')}>
                {[false, true].map(last => <button key={String(last)} type="button" role="tab" aria-selected={sent === last} onClick={() => setSent(last)}>{t(last ? '上次已发' : '今天待发')}</button>)}
            </div>
            <pre id="telemetry-body" tabIndex={0}>{body ?? t(sent ? '还没有发送过。' : '目前不发送任何内容。')}</pre>
            <p className="personal-hint">{t('每天发送一次，网络不通就留到第二天，最多保留 3 天。')}</p>
        </div>}
        <p className="personal-hint">{t('NearSide 开源，发送哪些字段、怎么脱敏都可以在代码里查到。自己编译的版本不会发送任何统计。')}</p>
    </Card>;
}

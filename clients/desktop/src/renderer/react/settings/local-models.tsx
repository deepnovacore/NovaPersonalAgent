import React, { useEffect, useRef, useState } from 'react';
import { t } from '../../locale.mjs';

const GIB = 1024 ** 3;
const gb = (bytes: number) => bytes >= GIB ? `${(bytes / GIB).toFixed(1)} GB` : `${Math.max(1, Math.round(bytes / 1024 ** 2))} MB`;
const FIT: Record<string, string> = { recommended: '推荐', supported: '可用', unsupported: '内存不足' };
const ERRORS: Record<string, string> = {
    insufficient_space: '磁盘空间不足', checksum_mismatch: '文件校验失败，请重新下载', download_failed: '下载失败，可继续重试',
    archive_invalid: '模型压缩包无效', device_unsupported: '这台设备的内存不足以运行该模型', model_missing: '所选模型尚未下载',
    engine_missing: '本地推理引擎缺失，请重新安装应用', engine_exited: '本地模型意外退出，请重启后台', engine_timeout: '本地模型加载超时',
    engine_failed: '本地模型启动失败', busy: '模型正在删除，请稍后再试',
    self_hosted_conflict: '自建模型服务（self-hosted）已被其他环节使用，不能同时接本地模型。请把这些环节也切到本地，或改用其他服务',
};
// Delivery order: task execution first; mobile-use and the voice pipeline join as their engines land.
const STAGES = [
    { id: 'task', label: '任务执行与对话', note: '规划任务、调用工具并回复' },
    { id: 'support', label: '信息整理与后台', note: '任务接入、验收、记忆提取与上下文压缩' },
];

function requirement(model: any) {
    const ram = model.requirements;
    return ram.recommendedRamGB > ram.minRamGB ? t('需要 {0} GB 内存，建议 {1} GB 及以上', ram.minRamGB, ram.recommendedRamGB) : t('需要 {0} GB 内存', ram.minRamGB);
}

function ModelCard({ model, selected, onSelect, onCommand, busy }: any) {
    const status = model.status ?? { state: 'absent', receivedBytes: 0, totalBytes: model.downloadBytes };
    const percent = status.totalBytes ? Math.floor(status.receivedBytes / status.totalBytes * 100) : 0;
    const installed = status.state === 'installed';
    const unsupported = model.fit === 'unsupported';
    return <div className="local-model-card" data-local-model={model.id} data-state={status.state}>
        <label className="local-model-choice">
            <input type="radio" name="local-llm" value={model.id} checked={selected} disabled={!installed || busy} onChange={() => onSelect(model.id)} aria-label={t('使用 {0}', model.name)}/>
            <span className="local-model-copy">
                <strong>{model.name}</strong>
                <small>{[model.tier, gb(model.downloadBytes), requirement(model), model.capabilities?.vision ? t('支持图片') : null].filter(Boolean).join(' · ')}</small>
                <small>{t('许可证：{0}', model.license?.name ?? '-')}{model.capabilities?.taskExecution === 'experimental' ? ' · ' + t('任务执行：实验性') : ''}</small>
            </span>
        </label>
        <div className="local-model-actions">
            <span className="badge" data-fit={model.fit}>{t(FIT[model.fit] ?? model.fit)}</span>
            {status.state === 'downloading' && <><progress max={100} value={percent} aria-label={t('{0} 下载进度', model.name)}/><span className="local-model-percent">{percent}%</span><button type="button" onClick={() => onCommand('cancel', model.id)}>{t('暂停')}</button></>}
            {(status.state === 'absent' || status.state === 'paused' || status.state === 'error') && <button type="button" disabled={unsupported || busy} onClick={() => onCommand('download', model.id)}>{t(status.state === 'absent' ? '下载' : '继续下载')}{status.state === 'paused' ? ` (${percent}%)` : ''}</button>}
            {(installed || status.state === 'paused' || status.state === 'error') && <button type="button" disabled={busy} onClick={() => onCommand('remove', model.id)}>{t('删除')}</button>}
        </div>
        {status.state === 'error' && <p className="warning local-model-error" role="status">{t(ERRORS[status.error] ?? '下载失败，可继续重试')}</p>}
    </div>;
}

export function LocalModelsPanel({ view, stage, api, hidden }: any) {
    const [local, setLocal] = useState<any>(null), [note, setNote] = useState(''), [busy, setBusy] = useState(false);
    const refreshing = useRef<Promise<void> | null>(null), refreshAgain = useRef(false);
    // An event that arrives during a read may postdate it, so one more read follows.
    const refresh = (): Promise<void> => {
        if (refreshing.current) { refreshAgain.current = true; return refreshing.current; }
        refreshing.current = Promise.resolve(api?.localModels?.('view')).then((next: any) => { if (next) setLocal(next); }).catch(() => setNote(t('本地模型状态暂时无法读取'))).finally(() => {
            refreshing.current = null;
            if (refreshAgain.current) { refreshAgain.current = false; void refresh(); }
        });
        return refreshing.current;
    };
    useEffect(() => {
        if (hidden) return;
        void refresh();
        return api?.onLocalModelEvent?.((event: any) => {
            if (event?.type === 'progress') setLocal((current: any) => current && ({ ...current, models: current.models.map((model: any) => model.id === event.id ? { ...model, status: { ...model.status, state: 'downloading', receivedBytes: event.receivedBytes, totalBytes: event.totalBytes } } : model) }));
            else void refresh();
        });
    }, [api, hidden]);
    async function command(name: string, id: string) {
        setBusy(true); setNote('');
        try {
            const next = await api.localModels(name, id);
            if (next) setLocal(next);
            if (next?.error) setNote(t(ERRORS[next.error] ?? next.message ?? '操作失败'));
        } catch { setNote(t('操作失败，请重试')); } finally { setBusy(false); }
    }
    const service = view.modelService ?? 'cloud';
    const selection = view.localModels ?? { llm: '', stages: {} };
    const llms = (local?.models ?? []).filter((model: any) => model.stage === 'llm');
    const selectedLlm = llms.find((model: any) => model.id === selection.llm);
    const selectedInstalled = selectedLlm?.status?.state === 'installed';
    const choose = (id: string) => stage({ localModels: { llm: id } });
    // A first switch to local preselects the installed model the catalog recommends for this machine.
    const switchService = (value: string) => {
        const installed = llms.filter((model: any) => model.status?.state === 'installed');
        const fallback = installed.find((model: any) => model.id === local?.defaults?.llm) ?? installed[0];
        stage({ modelService: value, ...(value === 'local' && !selection.llm && fallback ? { localModels: { llm: fallback.id } } : {}) });
    };
    return <div id="local-models" hidden={hidden}>
        <fieldset className="segmented segmented-pipeline" id="model-service">
            <legend>{t('模型服务')}</legend>
            {[['cloud', '云端 API', '使用已配置密钥的云端模型'], ['local', '本地模型', '在这台电脑上运行下载的开源模型']].map(([value, name, hint]) => <label className="choice" key={value}>
                <input type="radio" name="modelService" value={value} checked={service === value} onChange={() => switchService(value)}/>
                <span className="option"><span className="option-name">{t(name)}</span><span className="option-note">{t(hint)}</span></span>
            </label>)}
        </fieldset>
        {local && <p className="hint">{t('本机内存 {0} GB', local.device.ramGB)}{local.device.arch !== 'arm64' ? ' · ' + t('本地模型仅支持 Apple 芯片的 Mac') : ''} · {t('已下载 {0}', gb(local.usage.installedBytes))}{local.usage.freeBytes !== null ? ' · ' + t('剩余磁盘 {0}', gb(local.usage.freeBytes)) : ''}</p>}
        {local && !local.device.engineAvailable && <p className="warning" role="alert">{t('本地推理引擎缺失，请重新安装应用')}</p>}
        {service === 'local' && !selectedInstalled && <p className="warning" role="status">{t('请先下载并选择一个语言模型，否则本地模式无法回复。')}</p>}
        {service === 'local' && local?.engine?.error && <p className="warning" role="status">{t(ERRORS[local.engine.error] ?? '本地模型启动失败')}</p>}
        <h3>{t('语言模型')}</h3>
        <p className="hint">{t('模型从 ModelScope 下载，失败时改用 Hugging Face；下载前会校验文件完整性。')}</p>
        {!local ? <p className="hint">{t('正在读取本地模型…')}</p> : llms.map((model: any) => <ModelCard key={model.id} model={model} selected={selection.llm === model.id} onSelect={choose} onCommand={command} busy={busy}/>)}
        {service === 'local' && selectedLlm?.capabilities?.taskExecution === 'experimental' && selection.stages?.task !== 'cloud' && <p className="hint" role="note">{t('小模型调用工具的能力有限。复杂任务可以在下方高级配置里把「任务执行」改为云端模型。')}</p>}
        <details className="advanced-keys" id="local-models-advanced">
            <summary>{t('高级配置')}</summary>
            <p className="hint">{t('选择每个环节使用本地模型，还是继续使用「模型路由」中配置的云端服务。')}</p>
            {STAGES.map(item => <div key={item.id} className="model-route-row" data-local-stage={item.id}>
                <div className="model-route-copy"><strong>{t(item.label)}</strong><small>{t(item.note)}</small></div>
                <div className="model-route-controls">
                    <select aria-label={t('{0}使用的模型', t(item.label))} value={selection.stages?.[item.id] ?? 'local'} disabled={service !== 'local'} onChange={e => stage({ localModels: { stages: { [item.id]: e.target.value } } })}>
                        <option value="local">{t('本地模型')}</option>
                        <option value="cloud">{t('云端（模型路由配置）')}</option>
                    </select>
                </div>
            </div>)}
            <p className="hint">{t('手机操作和语音管线的本地模型将在后续版本开放；目前它们继续使用云端配置。')}</p>
        </details>
        {note && <p role="status" className="warning">{note}</p>}
        <p className="hint">{t('保存后点击重启生效。')}</p>
    </div>;
}

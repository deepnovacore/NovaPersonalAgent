import React, { useEffect, useRef, useState } from 'react';
import { Download, Pause, RefreshCw, Trash2 } from 'lucide-react';
import { t, message, shown } from '../../locale.mjs';
import { usePendingDelete } from '../ui/pending-delete';

const GIB = 1024 ** 3;
const gb = (bytes: number) => bytes >= GIB ? `${(bytes / GIB).toFixed(1)} GB` : `${Math.max(1, Math.round(bytes / 1024 ** 2))} MB`;
const FIT: Record<string, string> = { recommended: '推荐', supported: '可用', unsupported: '内存不足' };
const ERRORS: Record<string, string> = {
    insufficient_space: '磁盘空间不足', checksum_mismatch: '文件校验失败，请重新下载', download_failed: '下载失败，可继续重试',
    archive_invalid: '模型压缩包无效', device_unsupported: '这台设备的内存不足以运行该模型', model_missing: '所选模型尚未下载',
    engine_missing: '本地推理引擎缺失，请重新安装应用', engine_exited: '本地模型意外退出，请重启后台', engine_timeout: '本地模型加载超时',
    engine_failed: '本地模型启动失败', busy: '模型正在删除，请稍后再试',
    engine_restarting: '本地模型意外退出，正在重新启动', platform_unsupported: '本地模型仅支持 Apple 芯片的 Mac',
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

function ModelCard({ model, selected, inUse, onSelect, onCommand, onRemove, removing, busy, supported }: any) {
    // While its delete waits out the undo window the model reads as not downloaded; nothing is removed yet.
    const status = removing ? { state: 'absent', receivedBytes: 0, totalBytes: model.downloadBytes } : model.status ?? { state: 'absent', receivedBytes: 0, totalBytes: model.downloadBytes };
    const percent = status.totalBytes ? Math.floor(status.receivedBytes / status.totalBytes * 100) : 0;
    const installed = status.state === 'installed';
    // An earlier version the catalog has since re-pinned keeps working until its update lands.
    const runnable = installed || Boolean(status.outdated);
    const unsupported = !supported || model.fit === 'unsupported';
    return <div className="local-model-card" data-local-model={model.id} data-state={status.state}>
        <label className="local-model-choice">
            <input type="radio" name="local-llm" value={model.id} checked={selected && !removing} disabled={!runnable || busy} onChange={() => onSelect(model.id)} aria-label={t('使用 {0}', model.name)}/>
            <span className="local-model-copy">
                <strong>{model.name}</strong>
                <small>{[model.tier, gb(model.downloadBytes), requirement(model), model.capabilities?.vision ? t('支持图片') : null].filter(Boolean).join(' · ')}</small>
                <small>{t('许可证：{0}', model.license?.name ?? '-')}{model.capabilities?.taskExecution === 'experimental' ? ' · ' + t('任务执行：实验性') : model.capabilities?.taskExecution === 'unsupported' ? ' · ' + t('不适合任务执行') : ''}</small>
            </span>
        </label>
        <div className="local-model-actions">
            <span className="badge" data-fit={model.fit}>{t(supported ? FIT[model.fit] ?? model.fit : '不支持此设备')}</span>
            {status.outdated && <span className="badge" data-outdated>{t('可更新')}</span>}
            {status.state === 'downloading' && <><progress max={100} value={percent} aria-label={t('{0} 下载进度', model.name)}/><span className="local-model-percent">{percent}%</span><button type="button" onClick={() => onCommand('cancel', model.id)}><Pause size={14} aria-hidden="true"/>{t('暂停')}</button></>}
            {(status.state === 'absent' || status.state === 'paused' || status.state === 'error') && <button type="button" disabled={unsupported || busy || removing} onClick={() => onCommand('download', model.id)}><Download size={14} aria-hidden="true"/>{t(status.state === 'absent' ? (status.outdated ? '更新' : '下载') : '继续下载')}{status.state === 'paused' ? ` (${percent}%)` : ''}</button>}
            {(runnable || status.state === 'paused' || status.state === 'error') && <button type="button" disabled={busy} onClick={() => onRemove(model, t(inUse ? '正在使用这个模型，删除后本地对话会停用；再次使用需要重新下载。' : '删除后再次使用需要重新下载。'))}><Trash2 size={14} aria-hidden="true"/>{t('删除')}</button>}
        </div>
        {status.state === 'error' && <p className="warning local-model-error" role="status">{t(ERRORS[status.error] ?? '下载失败，可继续重试')}</p>}
    </div>;
}

export function LocalModelsPanel({ view, stage, api, hidden }: any) {
    const [local, setLocal] = useState<any>(null), [note, setNote] = useState(''), [busy, setBusy] = useState(false);
    const pending = usePendingDelete();
    // The files go only after the undo window, so a mistaken delete never costs a re-download.
    const remove = (model: any, detail: string) => pending.remove({ key: 'model:' + model.id, title: model.name, detail, reveal: true, commit: () => command('remove', model.id) });
    const refreshing = useRef<Promise<void> | null>(null), refreshAgain = useRef(false);
    // An event that arrives during a read may postdate it, so one more read follows.
    const refresh = (): Promise<void> => {
        if (refreshing.current) { refreshAgain.current = true; return refreshing.current; }
        refreshing.current = Promise.resolve(api?.localModels?.('view')).then((next: any) => { if (next) setLocal(next); }).catch(() => setNote(message('本地模型状态暂时无法读取'))).finally(() => {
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
            if (next?.error) setNote(message(ERRORS[next.error] ?? next.message ?? '操作失败'));
        } catch { setNote(message('操作失败，请重试')); } finally { setBusy(false); }
    }
    const service = view.modelService ?? 'cloud';
    const selection = view.localModels ?? { llm: '', stages: {} };
    const llms = (local?.models ?? []).filter((model: any) => model.stage === 'llm');
    const selectedLlm = llms.find((model: any) => model.id === selection.llm);
    const runnable = (model: any) => model?.status?.state === 'installed' || Boolean(model?.status?.outdated);
    const selectedInstalled = runnable(selectedLlm);
    const choose = (id: string) => stage({ localModels: { llm: id } });
    // A first switch to local preselects the installed model the catalog recommends for this machine.
    const switchService = (value: string) => {
        const installed = llms.filter(runnable);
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
        {local && <p className="hint">{t('本机内存 {0} GB', local.device.ramGB)}{!local.device.supported ? ' · ' + t('本地模型仅支持 Apple 芯片的 Mac') : ''} · {t('已下载 {0}', gb(local.usage.installedBytes))}{local.usage.freeBytes !== null ? ' · ' + t('剩余磁盘 {0}', gb(local.usage.freeBytes)) : ''}</p>}
        {local?.device.supported && !local.device.engineAvailable && <p className="warning" role="alert">{t('本地推理引擎缺失，请重新安装应用')}</p>}
        {service === 'local' && !selectedInstalled && <p className="warning" role="status">{t('请先下载并选择一个语言模型，否则本地模式无法回复。')}</p>}
        {/* Recovery is progress, not a failure; only a stopped engine reads as a warning. */}
        {service === 'local' && local?.engine?.error === 'engine_restarting' && <p className="hint local-model-notice" role="status"><RefreshCw size={14} aria-hidden="true"/><span>{t(ERRORS.engine_restarting)}</span></p>}
        {service === 'local' && local?.engine?.error && local.engine.error !== 'engine_restarting' && <p className="warning" role="status">{t(ERRORS[local.engine.error] ?? '本地模型启动失败')}</p>}
        <h3>{t('语言模型')}</h3>
        <p className="hint">{t('模型从 ModelScope 下载，失败时改用 Hugging Face；使用前会校验文件完整性。')}</p>
        {!local ? <p className="hint">{t('正在读取本地模型…')}</p> : llms.map((model: any) => <ModelCard key={model.id} model={model} selected={selection.llm === model.id} inUse={service === 'local' && selection.llm === model.id && runnable(model)} onSelect={choose} onCommand={command} onRemove={remove} removing={pending.isHidden('model:' + model.id)} busy={busy} supported={local.device.supported}/>)}
        {local?.usage?.orphans?.some((orphan: any) => !pending.isHidden('model:' + orphan.id)) && <>
            <h3>{t('已下线的模型')}</h3>
            <p className="hint">{t('这些模型已从目录中移除，不再使用，可以删除以释放磁盘空间。')}</p>
            {local.usage.orphans.filter((orphan: any) => !pending.isHidden('model:' + orphan.id)).map((orphan: any) => <div className="local-model-card" key={orphan.id} data-local-model={orphan.id} data-state="retired">
                <span className="local-model-copy"><strong>{orphan.id}</strong><small>{gb(orphan.bytes)}</small></span>
                <div className="local-model-actions"><button type="button" disabled={busy} onClick={() => remove({ id: orphan.id, name: orphan.id }, t('删除后无法恢复。'))}><Trash2 size={14} aria-hidden="true"/>{t('删除')}</button></div>
            </div>)}
        </>}
        {service === 'local' && selectedLlm?.capabilities?.taskExecution === 'experimental' && selection.stages?.task !== 'cloud' && <p className="hint" role="note">{t('这个模型调用工具不太稳定，偶尔会说做了实际没做的事，请以对话里显示的工具记录为准。复杂任务建议在下方高级配置里把「任务执行与对话」改为云端模型。')}</p>}
        {service === 'local' && selectedLlm?.capabilities?.taskExecution === 'unsupported' && selection.stages?.task !== 'cloud' && <p className="warning" role="status">{t('这个模型在评测中经常选错工具，甚至声称做了实际没做的事，只适合简单对话。请换更大的模型，或在下方高级配置里把「任务执行与对话」改为云端模型。')}</p>}
        {service === 'local' && selection.stages?.task !== 'cloud' && <p className="hint" role="note" data-local-scope>{t('本地模型模式下，对话可以联网搜索、记住和查询称呼与偏好、派发和停止编程任务；Build 可以读写文件和执行命令。定时任务、飞书和邮件等沟通记录的检索、电脑操作暂不支持，需要时请在下方高级配置里把「任务执行与对话」改为云端模型。')}</p>}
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
        {note && <p role="status" className="warning">{shown(note)}</p>}
        <p className="hint">{t('修改在后台重启后生效。')}</p>
        {pending.notice}
    </div>;
}

import React, { useState } from 'react';
import { t } from '../../locale.mjs';
import { formatUsageCount, formatUsageMoney, usageCostValues, usageFeatureLabels } from '../../frontend-usage.mjs';

const DIMENSIONS: [string, string][] = [['features', '按功能'], ['models', '按模型'], ['runs', '按任务']];
const COUNTERS: [string, string][] = [['requests', '调用次数'], ['missingReports', '缺少用量'], ['unpricedReports', '无法估价'], ['failedRequests', '失败调用'], ['cancelledRequests', '取消调用']];
const METERS: [string, string][] = [
    ['inputTokens', '输入词元'], ['outputTokens', '输出词元'], ['inputTextTokens', '输入文本'], ['inputAudioTokens', '输入音频'],
    ['outputTextTokens', '输出文本'], ['outputAudioTokens', '输出音频'], ['cachedTokens', '缓存命中'], ['reasoningTokens', '推理词元'],
    ['characters', '计费字符'], ['durationMs', '平均耗时'], ['audioDurationMs', '音频时长'],
];
const COUNTER_KEYS = new Set(COUNTERS.map(([key]) => key));
const OUTCOMES: Record<string, string> = { success: '成功', error: '失败', cancelled: '已取消' };

function featureLabel(feature: any) {
    return Object.hasOwn(usageFeatureLabels, feature) ? usageFeatureLabels[feature] : t('未分类');
}
function moneyText(view: any) {
    return usageCostValues(view).map((cost: any) => formatUsageMoney(cost.value, cost.currency)).join(' + ');
}
function UsageMoneyLines({ view }: any) {
    const costs = usageCostValues(view);
    if (!costs.length)
        return null;
    return <span className="usage-money-lines">{costs.map((cost: any) => <span className="usage-money-line" data-currency={cost.currency} key={cost.currency}>{formatUsageMoney(cost.value, cost.currency)}</span>)}</span>;
}
function meterText(key: string, value: number, requests: number) {
    if (key === 'audioDurationMs')
        return t('{0} 秒', (value / 1000).toFixed(1));
    if (key === 'durationMs')
        return t('{0} 秒', (value / Math.max(1, requests) / 1000).toFixed(2));
    return formatUsageCount(value);
}
function metric(key: string, label: string, text: string) {
    return <div className="usage-metric" key={key}><span>{t(label)}</span><strong>{text}</strong></div>;
}
function counterMetrics(view: any) {
    return <div className="usage-stats">{COUNTERS.map(([key, label]) => metric(key, label, formatUsageCount(view[key] ?? 0)))}</div>;
}
function meterMetrics(view: any) {
    const entries = METERS.filter(([key]) => view[key] !== undefined);
    if (!entries.length)
        return null;
    return <div className="usage-grid">{entries.map(([key, label]) => metric(key, label, meterText(key, Number(view[key]), Number(view.requests ?? 0))))}</div>;
}
function costMetrics(view: any) {
    const costs = usageCostValues(view);
    if (!costs.length)
        return <p className="usage-empty">{t('未估价')}</p>;
    return <div className="usage-stats usage-costs">{costs.map((cost: any) => <div className="usage-metric" key={cost.currency}><span>{t(cost.currency === 'USD' ? '美元' : '人民币')}</span><strong>{formatUsageMoney(cost.value, cost.currency)}</strong></div>)}</div>;
}
function PurposeDetail({ view }: any) {
    const partial = view.truncated || view.missingReports || view.unpricedReports;
    return <div className="usage-purpose-body">
        {partial && <span className="usage-incomplete">{t('部分用量')}</span>}
        {costMetrics(view)}
        {counterMetrics(view)}
        {meterMetrics(view)}
    </div>;
}
function UsageRowCard({ row, dimension }: any) {
    const title = dimension === 'models' ? `${row.service ?? ''} · ${row.provider ?? ''}` : featureLabel(row.feature);
    const cost = row.pricedReports ? moneyText(row) : '';
    const entries = [...COUNTERS.filter(([key]) => row[key] !== undefined), ...METERS.filter(([key]) => row[key] !== undefined)];
    return <article className="usage-card">
        <div className="usage-card-header"><div className="usage-service"><strong>{title}</strong></div><div className="usage-amount">{cost ? <UsageMoneyLines view={row}/> : <strong>{t(entries.length ? '暂不可估算' : '暂无数据')}</strong>}</div></div>
        <p className="usage-model">{row.model ?? row.runId ?? row.taskId ?? t('按功能汇总所有模型')}</p>
        {dimension === 'runs' && (row.runId || row.taskId) && <p className="usage-model">{t('任务 {0}', row.taskId ?? row.runId)}</p>}
        {entries.length ? <div className="usage-grid">{entries.map(([key, label]) => metric(key, label, COUNTER_KEYS.has(key) ? formatUsageCount(row[key] ?? 0) : meterText(key, Number(row[key]), Number(row.requests ?? 0))))}</div>
            : <p className="usage-empty">{t('服务未返回用量')}</p>}
    </article>;
}
function RecentCalls({ calls }: any) {
    return <details className="usage-recent"><summary>{t('最近 {0} 次调用', formatUsageCount(calls.length))}</summary>
        {[...calls].reverse().map((call: any, i: number) => <article className="usage-call" key={i}>
            <strong>{`${featureLabel(call.feature)} · ${call.operation ?? call.service ?? ''} · ${t(OUTCOMES[call.outcome] ?? '未知')}`}</strong>
            <p>{call.model}{call.timestamp ? ` · ${new Date(call.timestamp).toLocaleString()}` : ''}</p>
            <p>{t('输入词元')} {call.inputTokens === undefined ? '—' : formatUsageCount(call.inputTokens)} · {t('输出词元')} {call.outputTokens === undefined ? '—' : formatUsageCount(call.outputTokens)} · {call.durationMs === undefined ? '—' : formatUsageCount(call.durationMs)} ms</p>
        </article>)}
    </details>;
}
function tabKeys(keys: string[], current: string, prefix: string, select: (key: string) => void) {
    return (event: React.KeyboardEvent) => {
        if (!['ArrowLeft', 'ArrowRight', 'Home', 'End'].includes(event.key))
            return;
        event.preventDefault();
        const index = Math.max(0, keys.indexOf(current)), next = event.key === 'Home' ? 0 : event.key === 'End' ? keys.length - 1 : event.key === 'ArrowLeft' ? (index + keys.length - 1) % keys.length : (index + 1) % keys.length;
        select(keys[next]);
        document.getElementById(prefix + keys[next])?.focus();
    };
}
// docs/specs/usage-cross-device.md §5: every device's monthly summary from the Space's settings log, merged per currency.
const VENDORS: Record<string, string> = {
    deepseek: 'DeepSeek', qwen: '通义千问', volcengine: '火山引擎', moonshot: 'Kimi', zhipu: '智谱', minimax: 'MiniMax', agnes: 'Agnes', stepfun: '阶跃星辰',
    gemini: 'Gemini', openai: 'OpenAI', anthropic: 'Anthropic', openrouter: 'OpenRouter', siliconflow: 'SiliconFlow', xai: 'xAI', mistral: 'Mistral',
    groq: 'Groq', together: 'Together', elevenlabs: 'ElevenLabs', hunyuan: '腾讯混元', qianfan: '百度千帆',
};
const DEVICE_FEATURES: [string, string][] = [['chat', '对话'], ['call', '语音通话'], ['speech', '听写与朗读'], ['memory', '画像与记忆'], ['background', '定时与后台'], ['other', '其他']];
const STALE_MS = 24 * 3600_000;
export function vendorLabel(id: string) {
    if (id === 'custom')
        return t('自定义服务');
    if (id.startsWith('custom:'))
        return id.slice(7) || t('自定义服务');
    // Own keys only: a peer's vendor id such as `constructor` is just an id, not an inherited property.
    return Object.hasOwn(VENDORS, id) ? t(VENDORS[id]) : id;
}
/** Money of a summary, yuan and dollars apart; yuan shows even at nothing when there are no dollars. */
export function deviceMoney(v: any) {
    const parts: string[] = [];
    if (v.cny > 0 || !(v.usd > 0))
        parts.push(formatUsageMoney(v.cny ?? 0, 'CNY'));
    if (v.usd > 0)
        parts.push(formatUsageMoney(v.usd, 'USD'));
    return parts.join(' + ');
}
const sum = (rows: any[]) => rows.reduce((a, r) => ({ cny: a.cny + (r.cny ?? 0), usd: a.usd + (r.usd ?? 0), calls: a.calls + (r.calls ?? 0), unpriced: a.unpriced + (r.unpriced ?? 0) }), { cny: 0, usd: 0, calls: 0, unpriced: 0 });
const byCost = (a: any, b: any) => b.cny - a.cny || b.usd - a.usd || b.calls - a.calls;
/** "x 分钟前同步", and whether it is over a day old (that time's spending is not in yet). */
export function syncAge(updatedAt: string, now: number) {
    const at = Date.parse(updatedAt), ms = Number.isFinite(at) ? Math.max(0, now - at) : Infinity;
    const minutes = Math.floor(ms / 60000), hours = Math.floor(minutes / 60), days = Math.floor(hours / 24);
    const text = !Number.isFinite(ms) ? t('同步时间未知') : minutes < 1 ? t('刚刚同步') : minutes < 60 ? t('{0} 分钟前同步', minutes) : hours < 24 ? t('{0} 小时前同步', hours) : t('{0} 天前同步', days);
    return { text, stale: !(ms <= STALE_MS) };
}
function SyncAge({ device, now }: any) {
    if (device.self || !device.usage)
        return null;
    const age = syncAge(device.usage.updatedAt, now);
    return <span className="usage-sync" data-stale={age.stale ? 'true' : undefined} title={age.stale ? t('这台设备之后的花费还没算进来') : undefined}>{age.text}</span>;
}
/** Vendors or features of [month] across [devices]: each row with every device's share. */
function mergeRows(devices: any[], month: string, pick: (m: any) => any[], fold: (id: string) => string, withModels = false) {
    const rows = new Map<string, {id: string, total: any, parts: any[]}>();
    for (const device of devices) {
        const m = device.usage?.months?.find((x: any) => x.month === month);
        const own = new Map<string, any[]>();
        for (const row of m ? pick(m) ?? [] : []) {
            const id = fold(row.id);
            own.set(id, [...(own.get(id) ?? []), row]);
        }
        for (const [id, list] of own) {
            const entry = rows.get(id) ?? { id, total: sum([]), parts: [] };
            const part = sum(list);
            entry.total = sum([entry.total, part]);
            // Only vendor lines carry models (§2); anything else in a model list is not shown.
            const models = withModels ? list.flatMap((r: any) => Array.isArray(r.models) ? r.models : []).filter((m: any) => m && typeof m === 'object' && typeof m.id === 'string') : [];
            entry.parts.push({ device, ...part, models });
            rows.set(id, entry);
        }
    }
    return [...rows.values()].sort((a, b) => byCost(a.total, b.total));
}
const featureId = (id: string) => DEVICE_FEATURES.some(([key]) => key === id) ? id : 'other';
const featureName = (id: string) => t(DEVICE_FEATURES.find(([key]) => key === id)?.[1] ?? '其他');
function deviceName(device: any) {
    return device.self ? t('本机') : device.name;
}
function MonthRows({ title, rows, label, single }: any) {
    if (!rows.length)
        return null;
    return <div className="usage-device-group">
        <h3>{t(title)}</h3>
        {rows.map((row: any) => <article className="usage-device-row" key={row.id}>
            <div className="usage-card-header">
                <div className="usage-service"><strong>{label(row.id)}</strong>
                    {!single && <span className="usage-device-parts">{row.parts.map((p: any) => `${deviceName(p.device)} ${deviceMoney(p)}`).join(' · ')}</span>}
                </div>
                <div className="usage-amount"><strong>{deviceMoney(row.total)}</strong><span>{t('{0} 次', formatUsageCount(row.total.calls))}</span></div>
            </div>
            {single && row.parts[0]?.models?.length > 0 && <details className="usage-device-models"><summary>{t('{0} 个型号', row.parts[0].models.length)}</summary>
                {[...row.parts[0].models].sort(byCost).map((m: any, i: number) => <p className="usage-model" key={i}>{m.id} · {deviceMoney(m)} · {t('{0} 次', formatUsageCount(m.calls))}</p>)}
            </details>}
        </article>)}
    </div>;
}
/** The merged view (all devices) or one other device's read-only summary. */
function DeviceMonthView({ devices, all, scope, now }: any) {
    const shown = scope === 'all' ? devices.filter((d: any) => d.usage) : devices.filter((d: any) => d.device === scope);
    const months = [...new Set<string>(shown.flatMap((d: any) => (d.usage?.months ?? []).map((m: any) => m.month)))].sort().reverse();
    const [index, setIndex] = useState(0);
    const at = Math.min(index, Math.max(0, months.length - 1)), month = months[at];
    if (!month)
        return <p className="usage-empty">{t('这台设备还没有用量记录')}</p>;
    const [year, mon] = month.split('-');
    const withMonth = shown.filter((d: any) => d.usage?.months?.some((m: any) => m.month === month));
    const total = sum(withMonth.map((d: any) => d.usage.months.find((m: any) => m.month === month)));
    const single = scope !== 'all';
    const vendors = mergeRows(shown, month, m => m.vendors, id => id, true), features = mergeRows(shown, month, m => m.features, featureId);
    const dates = new Set(withMonth.map((d: any) => d.usage.priceDate));
    return <div className="usage-device-view" data-scope={single ? 'device' : 'all'}>
        <div className="usage-month-nav">
            <button type="button" aria-label={t('上个月')} disabled={at >= months.length - 1} onClick={() => setIndex(at + 1)}>‹</button>
            <strong>{t('{0} 年 {1} 月', year, Number(mon))}</strong>
            <button type="button" aria-label={t('下个月')} disabled={at <= 0} onClick={() => setIndex(at - 1)}>›</button>
            {!single && <span>{t('{0} 台设备', withMonth.length)}</span>}
        </div>
        <div className="usage-device-total" role="status">
            <strong>{deviceMoney(total)}</strong>
            <span>{t('{0} 次调用', formatUsageCount(total.calls))}{total.unpriced ? ` · ${t('无法估价 {0} 次', formatUsageCount(total.unpriced))}` : ''}</span>
        </div>
        {single ? <p className="usage-note">{shown[0]?.usage && <SyncAge device={shown[0]} now={now}/>} {t('只读：逐次调用与明细留在那台设备上。')}</p>
            : <ul className="usage-device-list">{all.map((d: any) => {
                const m = d.usage?.months?.find((x: any) => x.month === month);
                return <li key={d.device} data-device={d.device}>
                    <span className="usage-device-name">{deviceName(d)}</span>
                    <span>{!d.usage ? (d.self ? t('本月无用量') : t('未开启用量记录')) : m ? deviceMoney(m) : t('本月无用量')}</span>
                    <SyncAge device={d} now={now}/>
                </li>;
            })}</ul>}
        <MonthRows title="按厂商" rows={vendors} label={vendorLabel} single={single}/>
        <MonthRows title="按功能" rows={features} label={featureName} single={single}/>
        {dates.size > 1 && <p className="usage-note">{t('各设备价格表日期不同，金额口径可能略有差异。')}</p>}
        {!single && <p className="usage-note">{t('各设备只记自己发出的调用，合在一起不会重复。按运行、按任务的明细只看本机。')}</p>}
    </div>;
}
export function UsagePanel({ usage, now }: any) {
    const devices = Array.isArray(usage?.devices) ? usage.devices.filter((d: any) => d && typeof d.device === 'string') : [];
    // Only this device has data: no switch, the page is as before.
    const others = devices.filter((d: any) => !d.self);
    const [deviceScope, setDeviceScope] = useState('all');
    if (!others.some((d: any) => d.usage))
        return <LocalUsagePanel usage={usage}/>;
    const self = devices.find((d: any) => d.self);
    const keys = ['all', 'self', ...others.filter((d: any) => d.usage).map((d: any) => d.device)];
    const active = keys.includes(deviceScope) ? deviceScope : 'all';
    const label = (key: string) => key === 'all' ? t('全部设备') : key === 'self' ? t('本机') : others.find((d: any) => d.device === key)?.name ?? key;
    const all = [...(self ? [self] : []), ...others];
    const header = <div className="usage-device-switch" role="tablist" aria-label={t('设备')}>{keys.map(key => <button key={key} type="button" role="tab" id={'usage-device-' + key} aria-selected={active === key} tabIndex={active === key ? 0 : -1} onClick={() => setDeviceScope(key)} onKeyDown={tabKeys(keys, active, 'usage-device-', setDeviceScope)}>{label(key)}</button>)}</div>;
    if (active === 'self')
        return <LocalUsagePanel usage={usage} header={header}/>;
    return <section className="setting-section" id="frontend-usage-section">
        <h2>{t('用量与费用')}</h2>
        {header}
        <DeviceMonthView key={active} devices={all} all={all} scope={active} now={now ?? Date.now()}/>
    </section>;
}
function LocalUsagePanel({ usage, header }: any) {
    const [scope, setScope] = useState('session'), [dimension, setDimension] = useState('features'), [purpose, setPurpose] = useState('all');
    const value = (scope === 'history' ? usage?.history : usage) ?? {}, requests = Number(value.requests ?? 0);
    const features = Array.isArray(value.features) ? value.features.filter((row: any) => row && typeof row.feature === 'string') : [];
    const sortedFeatures = [...features].sort((a: any, b: any) => (Number(b.requests) || 0) - (Number(a.requests) || 0));
    const purposes: any = { all: value };
    for (const row of sortedFeatures)
        purposes[row.feature] = row;
    const purposeKeys = ['all', ...sortedFeatures.map((row: any) => row.feature)];
    const activePurpose = purposeKeys.includes(purpose) ? purpose : 'all', selected = purposes[activePurpose] ?? value;
    const dimensionIds = DIMENSIONS.map(([id]) => id);
    const rows = dimension === 'runs' ? (Array.isArray(value.runs) ? value.runs : []) : (Array.isArray(value.rows) ? value.rows : []);
    const recent = Array.isArray(value.recent) ? value.recent : [];
    const visibleRecent = dimension === 'features' && activePurpose !== 'all' ? recent.filter((call: any) => call?.feature === activePurpose) : recent;
    const partial = !!(value.truncated || value.missingReports || value.unpricedReports);
    let status = t('模型调用后显示用量');
    if (usage?.persistenceError)
        status = t('历史用量读取或保存失败，当前用量仍保留。');
    else if (value.unavailable)
        status = t('读取失败');
    else if (requests > 0) {
        const total = value.pricedReports ? `${moneyText(value) || t('暂无费用数据')}${partial ? t('（部分费用）') : ''}` : t('暂不可估算');
        status = `${total} · ${t('调用 {0} 次 · 缺少用量 {1} 次 · 无法估价 {2} 次', formatUsageCount(requests), formatUsageCount(value.missingReports ?? 0), formatUsageCount(value.unpricedReports ?? 0))}`;
    }
    return <section className="setting-section" id="frontend-usage-section">
        <h2>{t('用量与费用')}</h2>
        {header}
        <div className="usage-overview">{['history', 'session'].map(s => {
            const view = (s === 'history' ? usage?.history : usage) ?? {};
            const available = view.requests && !view.unavailable, costs = available ? usageCostValues(view) : [];
            return <button key={s} className="usage-scope" type="button" aria-pressed={scope === s} data-empty={available && !costs.length ? 'true' : undefined} onClick={() => setScope(s)}>
                <span>{t(s === 'history' ? '历史累计' : '本次运行')}</span>
                <strong className="usage-scope-money">{(available && costs.length) ? <UsageMoneyLines view={view}/> : available ? t('暂无费用数据') : '—'}</strong>
                <span>{view.unavailable ? t('读取失败') : t('{0} 次调用', formatUsageCount(view.requests ?? 0))}</span>
            </button>;
        })}</div>
        <p role="status">{status}</p>
        <p className="usage-note">{t('包含对话与后台任务，费用为估算值。')}</p>
        <p className="usage-note">{t('部分外部工具的用量可能未计入。')}</p>
        {value.truncated && <p className="usage-note">{t('统计已达容量上限，部分用量未计入')}</p>}
        {requests > 0 && <>
            <div className="usage-dimension-tabs" role="tablist" aria-label={t('统计维度')}>{DIMENSIONS.map(([id, label]) => <button key={id} type="button" role="tab" id={'usage-dimension-' + id} aria-selected={dimension === id} aria-controls="usage-dimension-panel" tabIndex={dimension === id ? 0 : -1} onClick={() => setDimension(id)} onKeyDown={tabKeys(dimensionIds, dimension, 'usage-dimension-', setDimension)}>{t(label)}</button>)}</div>
            <div role="tabpanel" id="usage-dimension-panel" aria-labelledby={'usage-dimension-' + dimension} className="usage-panel-body">
                {dimension === 'features' ? <>
                    <div className="usage-feature-tabs" role="tablist" aria-label={t('按功能')}>{purposeKeys.map(key => {
                        const row = purposes[key] ?? {};
                        const label = key === 'all' ? t('全部') : featureLabel(key);
                        const costs = row.pricedReports ? usageCostValues(row) : [];
                        return <button key={key} type="button" role="tab" id={'usage-purpose-' + key} aria-selected={activePurpose === key} aria-controls="usage-purpose-panel" tabIndex={activePurpose === key ? 0 : -1} className="usage-feature-tab" onClick={() => setPurpose(key)} onKeyDown={tabKeys(purposeKeys, activePurpose, 'usage-purpose-', setPurpose)}>
                            <span className="usage-feature-tab-label">{label}</span>
                            <span className="usage-feature-tab-cost">{costs.length ? <UsageMoneyLines view={row}/> : t('未估价')}</span>
                            <span className="usage-feature-tab-count">{t('{0} 次调用', formatUsageCount(row.requests ?? 0))}</span>
                            {(row.missingReports || row.unpricedReports) ? <span className="usage-feature-tab-partial" role="img" aria-label={t('部分用量')} title={t('部分用量')}/> : null}
                        </button>;
                    })}</div>
                    <div role="tabpanel" id="usage-purpose-panel" aria-labelledby={'usage-purpose-' + activePurpose} className="usage-purpose-detail">
                        <h3>{activePurpose === 'all' ? t('全部') : featureLabel(activePurpose)}</h3>
                        <PurposeDetail view={selected}/>
                    </div>
                </> : <div className="usage-cards">{rows.length ? rows.map((row: any, i: number) => <UsageRowCard key={i} row={row} dimension={dimension}/>) : <p className="usage-empty">{t('暂无该维度的用量记录')}</p>}</div>}
                {visibleRecent.length > 0 && <RecentCalls calls={visibleRecent}/>}
            </div>
        </>}
    </section>;
}

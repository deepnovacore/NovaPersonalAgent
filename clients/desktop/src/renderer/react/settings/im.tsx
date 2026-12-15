import React, { useEffect, useRef, useState } from 'react';
import { Action, Card, Field, useCommand } from './controls';
import { t } from '../../locale.mjs';
import { usePendingDelete } from '../ui/pending-delete';
import { Segmented } from '../ui/kit';

// The runtime delivery enum is fixed (runtime/src/notifications/contracts.ts). Every
// status gets a human label so the panel never renders a raw key such as `cancelled`.
const DELIVERY_STATUS_LABELS: Record<string, string> = {
    pending: '待发送',
    sending: '发送中',
    accepted: '平台已接收',
    retry_wait: '等待重试',
    blocked: '渠道不可用',
    unknown: '发送结果不确定',
    cancelled: '已取消',
    expired: '已过期',
    superseded: '已被新消息取代',
};
const FEISHU_STATE_LABELS: Record<string, string> = {
    ready: '已连接',
    connected: '已连接',
    paused: '同步已暂停',
    disconnected: '已断开，历史记录保留',
    authorizing: '等待飞书授权',
    error: '连接需要处理',
};
const UNSUPPORTED_REASON_LABELS: Record<string, string> = {
    unsupported_type: '不支持的消息格式',
    missing_body: '正文为空',
    malformed_body: '正文格式错误',
    invalid_identity: '消息身份无效',
    invalid_time: '消息时间无效',
    body_too_large: '正文超过大小限制',
};
const CONNECTED_STATES = ['ready', 'connected', 'paused'];
const RETRY_STATUSES = ['unknown', 'blocked'];

function deliveryStatusLabel(status: string) {
    const label = DELIVERY_STATUS_LABELS[status];
    return label ? t(label) : status;
}

/** Non-zero delivery counts as compact chips: `平台已接收 25 · 已取消 15`. */
function DeliveryCounts({ counts }: { counts?: Record<string, number> }) {
    const entries = Object.entries(counts ?? {}).filter(([status, count]) => DELIVERY_STATUS_LABELS[status] !== undefined && Number(count) > 0);
    if (!entries.length)
        return null;
    return <ul className="im-delivery-counts" aria-label={t('投递状态统计')}>
        {entries.map(([status, count]) => <li key={status} className="im-delivery-chip" data-status={status}>
            <span className="im-delivery-chip-label">{t(DELIVERY_STATUS_LABELS[status])}</span>{' '}
            <span className="im-delivery-chip-count">{String(count)}</span>
        </li>)}
    </ul>;
}

/** Only deliveries whose outcome is unknown or whose channel is blocked need a decision. */
function DeliveryRetries({ deliveries, busy, retry }: { deliveries: any[]; busy: boolean; retry: (delivery: any) => void }) {
    if (!deliveries.length)
        return null;
    return <ul className="im-delivery-list" aria-label={t('需要处理的投递')}>
        {deliveries.map((delivery: any) => <li key={delivery.id} className="im-delivery-row">
            <p className="im-delivery-title">{delivery.title} · {deliveryStatusLabel(delivery.status)}</p>
            {delivery.status === 'unknown' && <p className="im-delivery-note">{t('对方可能已经收到，请先在接收渠道核实。再次发送可能产生重复消息。')}</p>}
            <Action disabled={busy} action={() => retry(delivery)}>{t(delivery.status === 'unknown' ? '确认可能重复，仍重新发送' : '重试发送')}</Action>
        </li>)}
    </ul>;
}

const HISTORY_OPTIONS: { value: '14' | '30' | '0'; label: string }[] = [
    { value: '14', label: '最近 14 天' },
    { value: '30', label: '最近 30 天' },
    { value: '0', label: '全部历史' },
];

/** `¥4–7`; one decimal under ¥10. */
export function yuanRange(low: number | null | undefined, high: number | null | undefined): string | null {
    if (low == null || high == null) return null;
    // A few fen read as ¥0.1, never ¥0: the estimate errs high.
    const format = (value: number) => value > 0 && value < 0.1 ? '0.1' : value < 10 ? String(Math.round(value * 10) / 10) : String(Math.round(value));
    return format(low) === format(high) ? `¥${format(low)}` : `¥${format(low)}–${format(high)}`;
}

/**
 * Board feishu-scope-1213: the Space's Feishu switch. Off by default; on reads the chosen window without the model, then
 * shows what organizing it would cost before 「开始整理」. Reading further back once organizing is allowed is confirmed
 * with the cost of the extra days.
 */
export function FeishuSyncSection({ state, busy, configure }: { state: any; busy: boolean; configure: (change: Record<string, unknown>) => Promise<unknown> }) {
    const sync = state?.sync ?? { enabled: false, history_days: 14, organize: false };
    const [later, setLater] = useState(false);
    const [widen, setWiden] = useState<0 | 30 | null>(null);
    const estimate = sync.enabled && !sync.organize ? state?.estimate : undefined;
    const days = sync.history_days === 0 ? null : sync.history_days;
    function chooseHistory(value: string) {
        const next = Number(value) as 0 | 14 | 30;
        // Reading further back once organizing is allowed organizes the older messages too: say what that costs first.
        const wider = next === 0 ? sync.history_days !== 0 : sync.history_days !== 0 && next > sync.history_days;
        if (sync.organize && wider) { setWiden(next as 0 | 30); return; }
        void configure({ history_days: next }).catch(() => { });
    }
    const extraDays = widen === 30 && sync.history_days === 14 ? 16 : null;
    const extraCost = extraDays === null ? null : yuanRange(state?.daily_cost?.low == null ? null : state.daily_cost.low * extraDays, state?.daily_cost?.high == null ? null : state.daily_cost.high * extraDays);
    const monthCost = yuanRange(state?.daily_cost?.low == null ? null : state.daily_cost.low * 30, state?.daily_cost?.high == null ? null : state.daily_cost.high * 30);
    return <section className="im-sync" aria-labelledby="im-sync-label">
        <div className="im-sync-toggle">
            <div className="im-sync-copy">
                <b id="im-sync-label">{t('飞书同步')}</b>
                <span>{t('读取飞书会话，用于时间线、画像与建议')}</span>
            </div>
            <input type="checkbox" role="switch" aria-labelledby="im-sync-label" checked={sync.enabled === true} disabled={busy} onChange={e => void configure({ enabled: e.target.checked }).catch(() => { })} />
        </div>
        {!sync.enabled ? <p className="personal-hint">{t('开启后先读取最近 14 天消息，整理前会显示预计花费。')}</p> : <>
            <div className="im-sync-history">
                <span className="im-sync-label">{t('回补范围')}</span>
                <Segmented role="group" label={t('回补范围')} value={String(widen ?? sync.history_days) as '14' | '30' | '0'} onChange={chooseHistory} options={HISTORY_OPTIONS.map(option => ({ ...option, label: t(option.label) }))} />
            </div>
            {widen !== null && <div className="im-sync-estimate" role="group" aria-label={t('读取更早的消息')}>
                <p>{t('更早的消息读取后会直接整理。')}</p>
                <p className="im-sync-amount">{extraCost ? t('预计约 {0}', extraCost) : monthCost ? t('更早的消息量无法预估；按最近 14 天推算，每月约 {0}', monthCost) : t('费用按所选模型计入用量')}</p>
                <div className="im-sync-buttons">
                    <Action disabled={busy} action={async () => { await configure({ history_days: widen }); setWiden(null); }}>{t('读取并整理')}</Action>
                    <Action disabled={busy} action={() => setWiden(null)}>{t('取消')}</Action>
                </div>
            </div>}
            {state?.reading && <p role="status">{days === null ? t('正在读取全部历史消息…') : t('正在读取最近 {0} 天消息…', days)}{!sync.organize && <span className="personal-hint"> {t('只保存在本机，不调用模型。')}</span>}</p>}
            {estimate && (later ? <p className="personal-hint im-sync-later">{t('已读取 {0} 条消息，尚未整理。', estimate.messages.toLocaleString())} <Action disabled={busy || state?.reading === true} action={() => configure({ organize: true })}>{t('开始整理')}</Action></p>
                : <div className="im-sync-estimate" role="group" aria-label={t('整理飞书消息')}>
                    <p>{t('已读取 {0} 条消息，来自 {1} 个会话', estimate.messages.toLocaleString(), estimate.chats)}</p>
                    <p className="im-sync-amount">{yuanRange(estimate.low, estimate.high) ? t('整理预计约 {0}', yuanRange(estimate.low, estimate.high)!) : t('约 {0} 条消息待整理，按所选模型计费', estimate.messages.toLocaleString())}</p>
                    {yuanRange(estimate.daily_low, estimate.daily_high) && <p className="personal-hint">{t('之后每天约 {0} · 按 {1} 计价', yuanRange(estimate.daily_low, estimate.daily_high)!, estimate.model)}</p>}
                    <div className="im-sync-buttons">
                        <Action disabled={busy || state?.reading === true} action={() => configure({ organize: true })}>{t('开始整理')}</Action>
                        <Action disabled={busy} action={() => setLater(true)}>{t('暂不整理')}</Action>
                    </div>
                </div>)}
        </>}
    </section>;
}

export function ImPanel({ api }: any) {
    const { state, busy, error, command } = useCommand(api, 'feishuCommand', 'feishu.status');
    const [notifications, setNotifications] = useState<any>(null);
    const [chats, setChats] = useState<any>(null);
    const [selected, setSelected] = useState<string[]>([]);
    const [consent, setConsent] = useState(false);
    const [bind, setBind] = useState(false);
    const [appId, setAppId] = useState('');
    const [verification, setVerification] = useState('');
    const [outbound, setOutbound] = useState('');
    const pending = usePendingDelete();
    const appSecret = useRef<HTMLInputElement>(null);
    const opened = useRef('');
    const account = state?.account_id ?? state?.account_name;

    useEffect(() => {
        setChats(null);
        setConsent(false);
        setSelected([]);
        setVerification('');
    }, [account]);

    useEffect(() => {
        let alive = true;
        void api.feishuCommand('notifications.status', {}).then((snapshot: any) => {
            if (alive)
                setNotifications(snapshot?.primary_binding_id ? snapshot : null);
        }).catch(() => { });
        return () => { alive = false; };
    }, [state, api]);

    useEffect(() => {
        if (state?.app_setup?.state !== 'waiting')
            return;
        const timer = setTimeout(() => void command().catch(() => { }), 1500);
        return () => clearTimeout(timer);
    }, [state, command]);

    async function call(method: string, params: any = {}) {
        const result = await command(method.startsWith('notifications.') ? method : 'feishu.' + method, params);
        if (method === 'app.start' && result?.app_setup?.verification_url && opened.current !== result.app_setup.verification_url) {
            opened.current = result.app_setup.verification_url;
            await api.openFeishuVerification(opened.current);
        }
        return result;
    }

    // The history goes after the undo window; Feishu's own messages are never touched.
    function deleteHistory() {
        pending.remove({ key: 'feishu-history', title: t('飞书本地历史'), detail: t('飞书中的原消息不会被删除。'), reveal: true, commit: async () => {
            for (let attempt = 0; ; attempt++) {
                try { await call('delete'); break; }
                catch (error: any) { if (error?.message !== t('请等待当前操作完成') || attempt >= 50) throw error; await new Promise(resolve => setTimeout(resolve, 100)); }
            }
            setChats(null);
        } });
    }

    async function loadChats() {
        const result = await call('chats');
        setChats(result);
        setSelected((result.chats ?? []).filter((chat: any) => chat.selected).map((chat: any) => chat.id));
        setConsent(false);
    }

    async function authorizeNotificationDelivery() {
        const result = await call('notification.login');
        setOutbound(result?.verification_url ?? '');
        if (result?.verification_url)
            await api.openFeishuVerification(result.verification_url);
    }

    async function completeNotificationDelivery() {
        await call('complete');
        setOutbound('');
    }

    async function switchToFeishu() {
        await call('notification.configure', { enabled: true });
        await call('notifications.configure', { binding_id: 'feishu' });
    }

    function retryDelivery(delivery: any) {
        return call('notifications.retry', { id: delivery.id, ...(delivery.status === 'unknown' ? { confirm_unknown: true } : {}) });
    }

    const connected = CONNECTED_STATES.includes(state?.state);
    const completed = connected && state?.scope_configured === true;
    const rows = chats?.chats ?? state?.chats ?? [];
    const discoveryComplete = (chats?.chat_discovery_complete ?? state?.chat_discovery_complete) !== false;
    // NearSide always presents; a primary binding other than `nova` mirrors every notification to Feishu as well.
    const mirrored = !!notifications && notifications.primary_binding_id !== 'nova';
    const retries = (notifications?.deliveries ?? []).filter((delivery: any) => RETRY_STATUSES.includes(delivery.status)).slice(-10);
    const unsupportedIssues: [string, number][] = Object.entries(state?.unsupported_messages ?? {}).filter(([, count]) => Number(count) > 0) as [string, number][];

    function setupContent() { return <>
        {state.app_setup?.state === 'waiting' ? <>
            <p role="status">{t('正在等待你完成飞书页面上的操作。此窗口可以保持打开。')}</p>
            {state.app_setup.verification_url && <Action disabled={busy} action={() => api.openFeishuVerification(state.app_setup.verification_url)}>{t('继续在飞书中配置')}</Action>}
            <Action disabled={busy} action={() => call('app.status')}>{t('我已完成，继续')}</Action>
            <Action disabled={busy} action={() => call('app.cancel')}>{t('取消配置')}</Action>
        </> : <>
            {state.app_setup?.error && <p role="alert">{state.app_setup.error}</p>}
            <Action disabled={busy} action={() => call('app.start')}>{t('创建飞书应用')}</Action>
            <Action disabled={busy} action={() => setBind(!bind)}>{t('绑定已有应用')}</Action>
            {bind && <>
                <p className="personal-hint">{t('在飞书开放平台的应用详情中，找到「凭证与基础信息」。')}</p>
                <Action disabled={busy} action={() => api.openFeishuVerification('https://open.feishu.cn/app')}>{t('打开飞书开放平台')}</Action>
                <Field label="App ID" value={appId} onChange={setAppId}/>
                <label>App Secret<input type="password" aria-label="App Secret" ref={appSecret} autoComplete="off"/></label>
                <Action disabled={busy} action={async () => {
                    const secret = appSecret.current?.value ?? '';
                    if (appSecret.current)
                        appSecret.current.value = '';
                    await call('app.bind', { app_id: appId.trim(), app_secret: secret });
                    setBind(false);
                }}>{t('绑定并继续')}</Action>
            </>}
        </>}
    </>; }

    function authContent() { return state.login_from_phone ? <>
        <p className="personal-hint">{t(state.state === 'unauthorized' || state.auth_issue ? '这台电脑使用手机上的飞书登录。请在手机 NearSide 的「设置 → 飞书」中重新登录，登录后会自动同步过来。' : '这台电脑使用手机上的飞书登录，无需在电脑上登录。')}</p>
    </> : <>
        <p className="personal-hint">{t(state.auth_issue === 'expired' ? '飞书账号授权已过期，同步和机器人提醒已暂停。请重新扫码授权，无需重新绑定应用；已选会话和本地历史保留。' : state.auth_issue === 'missing_scopes' ? '飞书账号缺少所需读取权限。请重新授权，无需重新绑定应用。' : '应用已连接。接下来授权你的账号，授权后再选择要同步的会话。')}</p>
        <Action disabled={busy} action={async () => {
            const result = await call('login');
            setVerification(result?.verification_url ?? '');
            if (result?.verification_url)
                await api.openFeishuVerification(result.verification_url);
        }}>{t(['expired', 'missing_scopes'].includes(state.auth_issue) ? '重新授权飞书' : '登录飞书')}</Action>
        {verification && <>
            <Action disabled={busy} action={() => api.openFeishuVerification(verification)}>{t('打开飞书授权页面')}</Action>
            <Action disabled={busy} action={async () => { await call('complete'); setVerification(''); await loadChats(); }}>{t('我已完成授权')}</Action>
        </>}
    </>; }

    function connectedContent() { return <>
        <p className="personal-hint">{t('消息最多保留 30 天；较早历史从导入时计时。')}</p>
        {completed && !chats && <p role="status">{t('已保存同步范围。你可以随时调整会话或暂停同步。')}</p>}
        <Action disabled={busy} action={loadChats}>{t(!discoveryComplete ? '继续加载会话' : completed ? '调整会话' : '选择会话')}</Action>
        {!discoveryComplete && <p className="personal-hint">{t('会话列表尚未完整加载，请继续加载后选择。')}</p>}
        {rows.length > 0 && discoveryComplete && (!completed || chats) && <>
            <fieldset className="im-chat-selection">
                <legend>{t('选择要同步的会话')}</legend>
                <Action disabled={busy} action={() => setSelected(rows.map((chat: any) => chat.id))}>{t('全选')}</Action>
                <Action action={() => setSelected([])}>{t('取消全选')}</Action>
                <p className="personal-hint">{t('最近活跃优先')}</p>
                <div className="im-chat-list" role="group" aria-label={t('可同步的飞书会话')} tabIndex={0}>
                    {rows.map((chat: any) => <Field key={chat.id} label={chat.name || '未命名会话'} type="checkbox" value={selected.includes(chat.id)} disabled={busy} onChange={(checked: boolean) => setSelected(ids => checked ? [...ids, chat.id] : ids.filter(id => id !== chat.id))}/>)}
                </div>
            </fieldset>
            <Field label="允许读取所选会话并保存在本机" type="checkbox" value={consent} disabled={busy} onChange={setConsent}/>
            <Action disabled={busy || !consent} action={async () => { await call('configure', { chat_ids: selected, consent: true }); setChats(null); }}>{t('完成配置')}</Action>
        </>}
        {chats && discoveryComplete && !rows.length && <p className="personal-hint">{t('没有可选会话。请确认账号权限后重新加载。')}</p>}
        {completed && state.history_complete !== undefined && <p className="personal-hint">{t(state.history_complete ? '历史读取已完成。' : '历史消息仍在同步，稍后继续。')}</p>}
        {unsupportedIssues.length > 0 && <p className="personal-hint">{t('未提取正文：{0} 条。{1}', unsupportedIssues.reduce((sum, [, count]) => sum + count, 0), unsupportedIssues.map(([reason, count]) => `${t(UNSUPPORTED_REASON_LABELS[reason] ?? reason)} ${String(count)}`).join(' · '))}</p>}
        {state.last_sync && <p className="personal-hint">{t('上次同步：{0}', state.last_sync)}</p>}
        <div className="im-sync-actions">
            {[['sync', '立即同步'], ['disconnect', '断开（保留历史）']].map(([method, label]) => <Action key={method} disabled={busy} action={async () => { await call(method); if (method === 'disconnect') setChats(null); }}>{t(label)}</Action>)}
        </div>
        <details className="im-bot-setup">
            <summary>{t('设置 NearSide 的飞书机器人')}</summary>
            <p className="personal-hint">{t('在应用后台添加机器人能力，按页面提示配置权限、发布应用并确认你在可用范围内，再到飞书打开机器人私聊。完成后开启下方提醒。')}</p>
            <Action disabled={busy} action={() => api.openFeishuVerification(state.app_id ? 'https://open.feishu.cn/app/' + encodeURIComponent(state.app_id) : 'https://open.feishu.cn/app')}>{t('打开应用后台')}</Action>
        </details>
        {!notifications?.configured && <Field label="在飞书私聊中接收 NearSide 提醒" type="checkbox" value={state.bot_enabled === true} disabled={busy} onChange={(enabled: boolean) => void call('bot.configure', { enabled }).catch(() => { })}/>}
    </>; }

    return <div aria-busy={busy}>
        <p role="alert" hidden={!error}>{error}</p>
        <Card title="飞书" description="同步飞书会话，并在飞书中接收 NearSide 的主动消息。">
            {notifications && <section className="im-proactive" aria-labelledby="im-proactive-title">
                <div className="im-proactive-heading">
                    <h4 id="im-proactive-title">{t('主动消息')}</h4>
                    <p className="im-proactive-channel" data-channel={mirrored ? 'feishu' : 'nova'}>{t(mirrored ? '主动提醒在 NearSide 和飞书都会收到' : '主动提醒只在 NearSide')}</p>
                </div>
                <div className="im-proactive-actions">
                    {mirrored && <Action disabled={busy} action={() => call('notifications.configure', { binding_id: 'nova' })}>{t('停止发到飞书')}</Action>}
                    {state?.available && state?.configured ? <>
                        {state.login_from_phone ? <p className="personal-hint">{t('这台电脑使用手机上的飞书登录，暂不能在电脑上授权飞书消息接收。')}</p> : !state.notification_ready ? <>
                            <Action disabled={busy} action={authorizeNotificationDelivery}>{t('授权飞书消息接收')}</Action>
                            {outbound && <Action disabled={busy} action={completeNotificationDelivery}>{t('已完成消息接收授权')}</Action>}
                        </> : (!mirrored || !state.notification_enabled) && <Action disabled={busy} action={switchToFeishu}>{t('同时发到飞书')}</Action>}
                    </> : <p className="personal-hint">{t('连接飞书应用后可同时发到飞书。')}</p>}
                </div>
                <DeliveryCounts counts={notifications.counts}/>
                <DeliveryRetries deliveries={retries} busy={busy} retry={retryDelivery}/>
                <details className="im-proactive-help">
                    <summary>{t('投递说明')}</summary>
                    <p className="personal-hint">{t('提醒总会出现在 NearSide 并推到手机；打开后飞书私聊也收一份。')}</p>
                    <p className="personal-hint">{t('飞书接收无需开启会话采集。飞书发送失败时会保留状态，可在下方重试；审批和继续任务仍在 NearSide 中操作。')}</p>
                </details>
                <div className="im-proactive-footer">
                    <Action disabled={busy} action={() => call('notifications.status')}>{t('刷新投递状态')}</Action>
                </div>
            </section>}

            {!state ? <p>{t('正在读取连接状态…')}</p> : !state.available ? <>
                <p className="personal-hint">{state.error || t('当前运行环境尚未启用飞书连接。')}</p>
                <p className="personal-hint">{t('需要安装 lark-cli 1.0.69 或更高版本，再重新打开 NearSide。')}</p>
            </> : <>
                {!connected && <ol className="im-steps" aria-label={t('飞书连接进度')}>
                    {['连接应用', '授权账号', '选择会话'].map((title, index) => <li key={title} aria-current={index === (!state.configured ? 0 : !connected ? 1 : 2) ? 'step' : undefined}>
                        <span className="im-step-index" aria-hidden="true">{index + 1}</span>
                        <span className="im-step-label">{t(title)}</span>
                    </li>)}
                </ol>}
                <FeishuSyncSection state={state} busy={busy} configure={change => call('sync.configure', change)}/>
                {!state.configured ? setupContent() : <>
                    <p className="im-feishu-state">{t(FEISHU_STATE_LABELS[state.state] ?? '尚未登录')}{state.account_name ? ' · ' + state.account_name : ''}</p>
                    <p role="status">{state.error}</p>
                    {!connected ? authContent() : state.sync?.enabled ? connectedContent() : null}
                </>}
            </>}
            {state?.available && <div className="im-feishu-actions">
                <Action disabled={busy} action={() => call('status')}>{t('刷新状态')}</Action>
                {state.configured && <>
                    {!pending.isHidden('feishu-history') && <Action disabled={busy} action={deleteHistory}>{t('删除本地历史')}</Action>}
                </>}
            </div>}
        </Card>
        {pending.notice}
    </div>;
}

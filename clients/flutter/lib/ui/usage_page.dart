import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:url_launcher/url_launcher.dart';

import '../usage/device_usage.dart';
import '../usage/usage_ledger.dart';
import '../usage/usage_pricing.dart';
import '../usage/usage_record.dart';
import '../usage/usage_share.dart';
import '../usage/usage_summary.dart';
import 'components.dart';
import 'motion.dart';
import 'nova_notice.dart';
import 'theme.dart';

// 设置 › 模型 › 用量与费用 (board mobile-usage-1211).

String _tr(String language, String zh, String en) => language == 'zh' ? zh : en;

/// ¥1.23, or ¥0.004 for a single call; below a tenth of a fen, <¥0.001.
String usageMoney(double value, {String symbol = '¥', bool fine = false}) {
  if (value > 0 && value < .001) return '<${symbol}0.001';
  return '$symbol${value.toStringAsFixed(fine && value < 1 ? 3 : 2)}';
}

/// Money of [t] in each currency it has, joined: ¥12.40 + $0.83.
String usageAmount(UsageTotals t, {bool fine = false}) {
  final parts = [
    if (t.cny > 0) usageMoney(t.cny, fine: fine),
    if (t.usd > 0) usageMoney(t.usd, symbol: r'$', fine: fine),
  ];
  if (parts.isNotEmpty) return parts.join(' + ');
  // Nothing spent: in dollars when every priced call is.
  final dollars = t.priced && t.dollarCalls == t.pricedCalls;
  return usageMoney(0, symbol: dollars ? r'$' : '¥');
}

String _count(int n, String language) {
  if (language == 'zh') {
    if (n >= 100000000) return '${(n / 1e8).toStringAsFixed(1)} 亿';
    if (n >= 10000) return '${(n / 1e4).toStringAsFixed(1)} 万';
    return '$n';
  }
  if (n >= 1000000) return '${(n / 1e6).toStringAsFixed(1)}M';
  if (n >= 1000) return '${(n / 1e3).toStringAsFixed(1)}K';
  return '$n';
}

String _duration(int ms, String language) {
  final minutes = ms ~/ 60000;
  if (minutes < 1) {
    return _tr(
      language,
      '${(ms / 1000).toStringAsFixed(1)} 秒',
      '${(ms / 1000).toStringAsFixed(1)} s',
    );
  }
  final h = minutes ~/ 60, m = minutes % 60;
  if (h == 0) return _tr(language, '$m 分钟', '$m min');
  return _tr(language, '$h 小时 $m 分', '$h h $m min');
}

/// The sizes [t] used, in each service's own unit.
String usageMeters(UsageTotals t, String language) {
  final parts = <String>[
    if (t.inputTokens + t.outputTokens > 0)
      _tr(
        language,
        '${_count(t.inputTokens + t.outputTokens, language)}词元',
        '${_count(t.inputTokens + t.outputTokens, language)} tokens',
      ),
    if (t.audioMs > 0 && t.services.contains(UsageService.asr))
      _duration(t.audioMs, language),
    if (t.characters > 0)
      _tr(
        language,
        '${_count(t.characters, language)} 字',
        '${_count(t.characters, language)} chars',
      ),
  ];
  return parts.isEmpty
      ? _tr(language, '${t.calls} 次调用', '${t.calls} calls')
      : parts.join(' · ');
}

/// The money line of a row: its amount, else why there is none.
String usageAmountOrReason(UsageTotals t, String language) {
  if (t.priced) return usageAmount(t);
  if (t.allUnbilled) return _tr(language, '不计费', 'Not billed');
  return _tr(language, '未定价', 'No price');
}

Future<void> openUsagePage(
  BuildContext context, {
  required String language,
  UsageLedger? ledger,
}) => Navigator.of(context).push<void>(
  novaRoute(
    (_) =>
        UsagePage(ledger: ledger ?? UsageLedger.instance, language: language),
  ),
);

/// The settings row's detail: this month's money, or its call count; null
/// when nothing was ever recorded (the row is then left out).
Future<String?> usageSettingsDetail(
  String language, {
  UsageLedger? ledger,
}) async {
  try {
    final l = ledger ?? UsageLedger.instance;
    final months = await l.months();
    if (months.isEmpty) {
      // Nothing here, but another device shares its totals.
      return UsageShare.instance.peers.any((p) => p.usage != null)
          ? _tr(language, '其他设备有记录', 'Other devices')
          : null;
    }
    final now = DateTime.now();
    final month = UsageMonth(await l.month(DateTime(now.year, now.month)));
    final t = month.total;
    if (t.priced) {
      return _tr(
        language,
        '本月 ${usageAmount(t)}',
        'This month ${usageAmount(t)}',
      );
    }
    return _tr(language, '本月 ${t.calls} 次', 'This month ${t.calls} calls');
  } catch (_) {
    return null;
  }
}

const _vendorColors = [
  Color(0xff2f62de),
  Color(0xff5a5fd6),
  Color(0xff3dbe8b),
  Color(0xfff29a1f),
  Color(0xff6e679e),
  Color(0xff4f7a55),
];

class UsagePage extends StatefulWidget {
  const UsagePage({
    super.key,
    required this.ledger,
    required this.language,
    this.share,
    this.now,
  });
  final UsageLedger ledger;
  final String language;

  /// Other members' totals; [UsageShare.instance] unless a test gives one.
  final UsageShare? share;
  final DateTime Function()? now;
  @override
  State<UsagePage> createState() => _UsagePageState();
}

class _UsagePageState extends State<UsagePage> {
  List<DateTime> _months = const [];
  DateTime? _month;
  UsageMonth? _data;
  bool _byFeature = false;

  /// `all`, `self`, or another member's device id
  /// (docs/specs/usage-cross-device.md §5).
  String _scope = 'all';
  String _t(String zh, String en) => _tr(widget.language, zh, en);

  UsageShare get _share => widget.share ?? UsageShare.instance;

  /// Members that published usage; without any, the page is this device's.
  List<PeerUsage> get _sharing => [
    for (final p in _share.peers)
      if (p.usage != null) p,
  ];

  @override
  void initState() {
    super.initState();
    widget.ledger.revision.addListener(_load);
    _share.revision.addListener(_load);
    unawaited(_load());
  }

  @override
  void dispose() {
    widget.ledger.revision.removeListener(_load);
    _share.revision.removeListener(_load);
    super.dispose();
  }

  int _loading = 0;

  Future<void> _load() async {
    final ledger = widget.ledger, token = ++_loading;
    final months = await ledger.months();
    final now = DateTime.now();
    final current = DateTime(now.year, now.month);
    // Months another member spent in, too.
    for (final p in _sharing) {
      for (final m in p.usage!.months) {
        final at = DateTime.tryParse('${m.month}-01');
        if (at != null && !months.contains(at)) months.add(at);
      }
    }
    if (!months.contains(current)) months.add(current);
    months.sort((a, b) => b.compareTo(a));
    final month = _month != null && months.contains(_month) ? _month! : current;
    final data = UsageMonth(await ledger.month(month));
    // Only the latest load, and only while the page is open.
    if (!mounted || token != _loading) return;
    setState(() {
      _months = months;
      _month = month;
      _data = data;
    });
  }

  void _step(int by) {
    final i = _months.indexOf(_month!) - by;
    if (i < 0 || i >= _months.length) return;
    _month = _months[i];
    unawaited(_load());
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    final sharing = _sharing;
    var scope = _scope;
    if (scope != 'all' &&
        scope != 'self' &&
        !sharing.any((p) => p.device == scope)) {
      scope = 'all';
    }
    return NovaPage(
      title: _t('用量与费用', 'Usage and cost'),
      body: data == null
          ? const SizedBox.shrink()
          : sharing.isNotEmpty && scope != 'self'
          ? _shared(data, sharing, scope)
          : ListView(
              padding: const EdgeInsets.only(top: 8, bottom: 24),
              children: [
                if (sharing.isNotEmpty) _scopes(sharing, scope),
                _totalCard(data),
                if (data.records.isEmpty)
                  EmptyNote(
                    _t(
                      '用自己的 Key 对话或通话后，花费会显示在这里。',
                      'Chat or call with your own key and the cost shows here.',
                    ),
                    title: _t('本月还没有调用', 'No calls this month'),
                    icon: LucideIcons.receipt,
                  )
                else ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                    child: CupertinoSlidingSegmentedControl<bool>(
                      key: const ValueKey('usage.dimension'),
                      groupValue: _byFeature,
                      onValueChanged: (v) =>
                          setState(() => _byFeature = v ?? false),
                      children: {
                        false: Text(_t('按厂商', 'By vendor')),
                        true: Text(_t('按功能', 'By feature')),
                      },
                    ),
                  ),
                  _byFeature ? _features(data) : _vendors(data),
                ],
                Padding(
                  padding: const EdgeInsets.fromLTRB(32, 4, 32, 0),
                  child: Text(
                    widget.ledger.failed
                        ? _t(
                            '部分用量记录读取或保存失败。',
                            'Some usage records could not be read or saved.',
                          )
                        : _t(
                            '费用是按用量估算的，以厂商账单为准。体验额度和端侧模型不计入。',
                            'Costs are estimates from usage; the vendor\'s bill is what counts. Trial access and on-device models are not included.',
                          ),
                    style: TextStyle(color: Nova.tertiary, fontSize: 12.5),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _totalCard(UsageMonth data) {
    final t = data.total;
    final month = _month!;
    final i = _months.indexOf(month);
    final now = DateTime.now();
    final current = month.year == now.year && month.month == now.month;
    final label = current
        ? _t('${month.month} 月', _monthName(month))
        : _t('${month.month} 月 · 已结束', '${_monthName(month)} · ended');
    final money = _barMoney(data);
    final shares = data.vendorsByCost.where((e) => money(e.value) > 0).toList();
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
      decoration: BoxDecoration(
        color: Nova.sheetCell,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _arrow(
                LucideIcons.chevronLeft,
                i < _months.length - 1 ? () => _step(-1) : null,
                'usage.prev',
              ),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Nova.secondary, fontSize: 13),
                ),
              ),
              _arrow(
                LucideIcons.chevronRight,
                i > 0 ? () => _step(1) : null,
                'usage.next',
              ),
              const Spacer(),
              Text(
                _t('${t.calls} 次调用', '${t.calls} calls'),
                style: TextStyle(color: Nova.tertiary, fontSize: 13),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            t.priced
                ? usageAmount(t)
                : (t.calls == 0
                      ? usageMoney(0)
                      : usageAmountOrReason(t, widget.language)),
            key: const ValueKey('usage.total'),
            style: TextStyle(
              fontSize: 30,
              fontWeight: FontWeight.w700,
              color: t.priced || t.calls == 0 ? Nova.text : Nova.tertiary,
            ),
          ),
          Text(
            t.priced
                ? _t(
                    '按 ${usagePriceDate.substring(5)} 价格估算${t.partial ? '，部分调用未定价' : ''}',
                    'Estimated at $usagePriceDate prices${t.partial ? '; some calls unpriced' : ''}',
                  )
                : t.calls == 0
                ? ''
                : _t(
                    '这些服务还没有单价，下面是原始用量',
                    'No prices for these services yet; usage is below',
                  ),
            style: TextStyle(color: Nova.tertiary, fontSize: 12),
          ),
          if (shares.length > 1) ...[
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: SizedBox(
                height: 6,
                child: Row(
                  children: [
                    for (var k = 0; k < shares.length; k++)
                      Expanded(
                        flex: (money(shares[k].value) / money(t) * 1000)
                            .round()
                            .clamp(1, 1000),
                        child: ColoredBox(
                          color: _vendorColors[k % _vendorColors.length],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  String _monthName(DateTime m) => const [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ][m.month - 1];

  Widget _arrow(IconData icon, VoidCallback? onTap, String key) =>
      GestureDetector(
        key: ValueKey(key),
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          child: Icon(
            icon,
            size: 16,
            color: onTap == null ? Nova.separator : Nova.accent,
          ),
        ),
      );

  /// The currency vendors' shares are in: yuan when any was spent, else
  /// dollars, so a month of only dollar vendors still has its bar. There is
  /// no exchange rate; the other currency's vendors take no share.
  static double Function(UsageTotals) _barMoney(UsageMonth data) =>
      data.total.cny > 0 ? (t) => t.cny : (t) => t.usd;

  Widget _vendors(UsageMonth data) {
    final money = _barMoney(data);
    final total = money(data.total);
    final rows = data.vendorsByCost;
    var colored = 0;
    return NovaSection(
      surface: Nova.sheetCell,
      children: [
        for (final MapEntry(key: vendor, value: t) in rows)
          NovaTile(
            key: ValueKey('usage.vendor.$vendor'),
            surface: Nova.sheetCell,
            leading: Container(
              width: 9,
              height: 9,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: money(t) > 0
                    ? _vendorColors[colored++ % _vendorColors.length]
                    : Nova.separator,
              ),
            ),
            leadingSize: 12,
            title: usageVendorLabel(vendor, widget.language),
            muted: !t.priced,
            subtitle: Text(
              (t.services.toList()..sort((a, b) => a.index.compareTo(b.index)))
                  .map((s) => usageServiceLabel(s, widget.language))
                  .join(' · '),
            ),
            trailing: _amount(
              t,
              t.priced
                  ? (money(t) > 0 && total > 0
                        ? '${(money(t) / total * 100).round()}%'
                        : vendor == 'openrouter'
                        ? _t('厂商返回', 'Reported')
                        : '')
                  : usageMeters(t, widget.language),
              chevron: true,
            ),
            onTap: () => Navigator.of(context).push<void>(
              novaRoute(
                (_) => UsageVendorPage(
                  ledger: widget.ledger,
                  language: widget.language,
                  month: _month!,
                  vendor: vendor,
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _features(UsageMonth data) => NovaSection(
    surface: Nova.sheetCell,
    children: [
      for (final MapEntry(key: feature, value: t) in data.featuresByCost)
        NovaTile(
          key: ValueKey('usage.feature.${feature.name}'),
          surface: Nova.sheetCell,
          title: usageFeatureLabel(feature, widget.language),
          muted: !t.priced,
          subtitle: Text(
            [
              ...(t.services.toList()
                    ..sort((a, b) => a.index.compareTo(b.index)))
                  .map((s) => usageServiceLabel(s, widget.language)),
              if (usageFeatureBackground(feature)) _t('后台', 'background'),
            ].join(' · '),
          ),
          trailing: _amount(t, t.priced ? '' : usageMeters(t, widget.language)),
        ),
    ],
  );

  /// 全部设备 / 本机 / each member that publishes usage.
  Widget _scopes(List<PeerUsage> sharing, String scope) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
    child: CupertinoSlidingSegmentedControl<String>(
      key: const ValueKey('usage.scope'),
      groupValue: scope,
      onValueChanged: (v) => setState(() => _scope = v ?? 'all'),
      children: {
        'all': Text(_t('全部设备', 'All devices')),
        'self': Text(_t('本机', 'This device')),
        for (final p in sharing)
          p.device: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      },
    ),
  );

  DateTime get _now => (widget.now ?? DateTime.now)();

  /// "Synced 10 min ago"; amber past a day, as that device's spending
  /// since then is missing.
  ({String text, bool stale}) _synced(DateTime at) {
    final ago = _now.difference(at);
    final text = ago.inMinutes < 1
        ? _t('刚刚同步', 'Synced just now')
        : ago.inHours < 1
        ? _t('${ago.inMinutes} 分钟前同步', 'Synced ${ago.inMinutes} min ago')
        : ago.inDays < 1
        ? _t('${ago.inHours} 小时前同步', 'Synced ${ago.inHours} h ago')
        : _t('${ago.inDays} 天前同步', 'Synced ${ago.inDays} d ago');
    return (text: text, stale: ago > const Duration(days: 1));
  }

  String _lineMoney(DeviceUsageLine l) {
    final parts = [
      if (l.cny > 0) usageMoney(l.cny),
      if (l.usd > 0) usageMoney(l.usd, symbol: r'$'),
    ];
    if (parts.isNotEmpty) return parts.join(' + ');
    if (l.calls > 0 && l.unpriced == l.calls) return _t('未定价', 'No price');
    return usageMoney(0);
  }

  static DeviceUsageLine _sum(String id, Iterable<DeviceUsageLine> lines) {
    var cny = .0, usd = .0, calls = 0, unpriced = 0;
    for (final l in lines) {
      cny += l.cny;
      usd += l.usd;
      calls += l.calls;
      unpriced += l.unpriced;
    }
    return DeviceUsageLine(
      id: id,
      cny: cny,
      usd: usd,
      calls: calls,
      unpriced: unpriced,
    );
  }

  /// The merged view (all devices) or one member's read-only totals.
  Widget _shared(UsageMonth data, List<PeerUsage> sharing, String scope) {
    final month = _month!;
    final key = DeviceUsageMonth.key(month);
    // Each device's month: this one from its records, members from what
    // they published.
    final devices =
        <
          ({
            String id,
            String name,
            DeviceUsageMonth? month,
            DateTime? synced,
            bool covered,
          })
        >[
          if (scope == 'all')
            (
              id: 'self',
              name: _t('本机', 'This device'),
              month: data.records.isEmpty
                  ? null
                  : DeviceUsageMonth.of(month, data.records),
              synced: null,
              covered: true,
            ),
          for (final p in sharing)
            if (scope == 'all' || scope == p.device)
              (
                id: p.device,
                name: p.name,
                // Outside what it synced, a month counts for nothing.
                month: p.usage!.covers(key) ? p.usage!.month(key) : null,
                synced: p.usage!.updatedAt,
                covered: p.usage!.covers(key),
              ),
        ];
    final total = _sum('total', [
      for (final d in devices)
        if (d.month != null) d.month!.total,
    ]);
    final single = scope != 'all';
    final peer = single ? sharing.firstWhere((p) => p.device == scope) : null;
    final notSynced = _t('该月未同步', 'Not synced for this month');
    final unknown = single && !peer!.usage!.covers(key);
    final stale = [
      for (final d in devices)
        // A month it never synced is told apart, not as late spending.
        if (d.covered && d.synced != null && _synced(d.synced!).stale) d.name,
    ];
    final i = _months.indexOf(month);
    Map<String, List<(String, DeviceUsageLine)>> grouped(
      List<DeviceUsageLine> Function(DeviceUsageMonth m) pick,
    ) {
      final out = <String, List<(String, DeviceUsageLine)>>{};
      for (final d in devices) {
        if (d.month == null) continue;
        for (final l in pick(d.month!)) {
          // Features this version does not know are 其他, one row.
          final id = _byFeature && !sharedUsageFeatures.contains(l.id)
              ? 'other'
              : l.id;
          (out[id] ??= []).add((d.name, l));
        }
      }
      return out;
    }

    final rows = grouped((m) => _byFeature ? m.features : m.vendors);
    // One currency, as for the vendors' bar: yuan when any was spent this
    // month, else dollars. There is no exchange rate to add them by.
    double money(DeviceUsageLine l) => total.cny > 0 ? l.cny : l.usd;
    final merged =
        [
          for (final e in rows.entries)
            (e.key, _sum(e.key, e.value.map((x) => x.$2)), e.value),
        ]..sort((a, b) {
          final c = money(b.$2).compareTo(money(a.$2));
          return c != 0 ? c : b.$2.calls.compareTo(a.$2.calls);
        });
    return ListView(
      key: const ValueKey('usage.shared'),
      padding: const EdgeInsets.only(top: 8, bottom: 24),
      children: [
        _scopes(sharing, scope),
        Container(
          margin: const EdgeInsets.fromLTRB(16, 0, 16, 10),
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
          decoration: BoxDecoration(
            color: Nova.sheetCell,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  _arrow(
                    LucideIcons.chevronLeft,
                    i < _months.length - 1 ? () => _step(-1) : null,
                    'usage.prev',
                  ),
                  Text(
                    _t('${month.month} 月', _monthName(month)),
                    style: TextStyle(color: Nova.secondary, fontSize: 13),
                  ),
                  _arrow(
                    LucideIcons.chevronRight,
                    i > 0 ? () => _step(1) : null,
                    'usage.next',
                  ),
                  const Spacer(),
                  Text(
                    single
                        ? _synced(peer!.usage!.updatedAt).text
                        : _t(
                            '${devices.length} 台设备',
                            '${devices.length} devices',
                          ),
                    style: TextStyle(color: Nova.tertiary, fontSize: 13),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                unknown ? notSynced : _lineMoney(total),
                key: const ValueKey('usage.total'),
                style: TextStyle(fontSize: 30, fontWeight: FontWeight.w700),
              ),
              Text(
                single
                    ? _t(
                        '只读，明细留在 ${peer!.name} 上',
                        'Read only; the details stay on ${peer.name}',
                      )
                    : [
                        for (final d in devices)
                          if (d.month != null)
                            '${d.name} ${_lineMoney(d.month!.total)}',
                      ].join(' · '),
                key: const ValueKey('usage.devices'),
                style: TextStyle(color: Nova.tertiary, fontSize: 12),
              ),
              if (stale.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    _t(
                      '${stale.join('、')} 超过一天没有同步，那之后的花费还没算进来',
                      '${stale.join(', ')} last synced over a day ago; spending since is not included',
                    ),
                    key: const ValueKey('usage.stale'),
                    style: TextStyle(color: Nova.amber, fontSize: 12),
                  ),
                ),
            ],
          ),
        ),
        if (!single)
          NovaSection(
            surface: Nova.sheetCell,
            header: _t('按设备', 'By device'),
            children: [
              for (final d in devices)
                NovaTile(
                  key: ValueKey('usage.device.${d.id}'),
                  surface: Nova.sheetCell,
                  title: d.name,
                  muted: d.month == null,
                  subtitle: Text(
                    d.synced == null
                        ? _t('本机记录', 'Recorded here')
                        : _synced(d.synced!).text,
                  ),
                  trailing: Text(
                    !d.covered
                        ? notSynced
                        : d.month == null
                        ? usageMoney(0)
                        : _lineMoney(d.month!.total),
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  onTap: d.id == 'self'
                      ? () => setState(() => _scope = 'self')
                      : () => setState(() => _scope = d.id),
                ),
              for (final p in _share.peers)
                if (p.usage == null)
                  NovaTile(
                    key: ValueKey('usage.device.${p.device}'),
                    surface: Nova.sheetCell,
                    title: p.name,
                    muted: true,
                    subtitle: Text(_t('未开启用量记录', 'Not recording usage')),
                  ),
            ],
          ),
        // A month it never synced already says so above.
        if (merged.isEmpty && !unknown)
          EmptyNote(
            _t(
              '用自己的 Key 对话或通话后，花费会显示在这里。',
              'Chat or call with your own key and the cost shows here.',
            ),
            title: _t('本月还没有调用', 'No calls this month'),
            icon: LucideIcons.receipt,
          )
        else ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            child: CupertinoSlidingSegmentedControl<bool>(
              key: const ValueKey('usage.dimension'),
              groupValue: _byFeature,
              onValueChanged: (v) => setState(() => _byFeature = v ?? false),
              children: {
                false: Text(_t('按厂商', 'By vendor')),
                true: Text(_t('按功能', 'By feature')),
              },
            ),
          ),
          NovaSection(
            surface: Nova.sheetCell,
            children: [
              for (final (id, line, parts) in merged)
                NovaTile(
                  key: ValueKey('usage.shared.$id'),
                  surface: Nova.sheetCell,
                  title: _byFeature
                      ? sharedUsageFeatureLabel(id, widget.language)
                      : usageVendorLabel(id, widget.language),
                  muted: !line.priced,
                  subtitle: Text(
                    single
                        ? (_byFeature
                              ? _t('${line.calls} 次', '${line.calls} calls')
                              : [
                                  for (final m in parts.first.$2.models.take(3))
                                    m.id,
                                ].join(' · '))
                        : [
                            for (final (name, l) in parts)
                              '$name ${_lineMoney(l)}',
                          ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: Text(
                    _lineMoney(line),
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: line.priced ? Nova.text : Nova.tertiary,
                    ),
                  ),
                ),
            ],
          ),
        ],
        Padding(
          padding: const EdgeInsets.fromLTRB(32, 8, 32, 0),
          child: Text(
            _t(
              '每台设备只记自己发出的调用，合在一起不会重复。其他设备只同步每月汇总，明细留在各自设备上。',
              'Each device records only its own calls, so the sum counts nothing twice. Other devices share monthly totals only; the details stay on each device.',
            ),
            style: TextStyle(color: Nova.tertiary, fontSize: 12.5),
          ),
        ),
      ],
    );
  }

  Widget _amount(UsageTotals t, String detail, {bool chevron = false}) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(
            usageAmountOrReason(t, widget.language),
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: t.priced ? Nova.text : Nova.tertiary,
            ),
          ),
          if (detail.isNotEmpty)
            Text(detail, style: TextStyle(fontSize: 12, color: Nova.tertiary)),
        ],
      ),
      if (chevron) ...[
        const SizedBox(width: 6),
        Icon(CupertinoIcons.chevron_right, size: 15, color: Nova.tertiary),
      ],
    ],
  );
}

/// [vendor]'s records of [month], read again whenever the ledger saves or
/// clears; nothing while the first read runs, and a note when there are
/// none (cleared meanwhile) or they could not be read.
class UsageMonthRecords extends StatefulWidget {
  const UsageMonthRecords({
    super.key,
    required this.ledger,
    required this.month,
    required this.vendor,
    required this.language,
    required this.builder,
  });
  final UsageLedger ledger;
  final DateTime month;
  final String vendor, language;
  final Widget Function(BuildContext context, List<UsageRecord> records)
  builder;
  @override
  State<UsageMonthRecords> createState() => _UsageMonthRecordsState();
}

class _UsageMonthRecordsState extends State<UsageMonthRecords> {
  List<UsageRecord>? _records;
  bool _failed = false;
  int _loading = 0;

  @override
  void initState() {
    super.initState();
    widget.ledger.revision.addListener(_load);
    unawaited(_load());
  }

  @override
  void didUpdateWidget(UsageMonthRecords old) {
    super.didUpdateWidget(old);
    if (!identical(old.ledger, widget.ledger)) {
      old.ledger.revision.removeListener(_load);
      widget.ledger.revision.addListener(_load);
    } else if (old.month == widget.month && old.vendor == widget.vendor) {
      return;
    }
    // Another month or vendor: nothing of the old one meanwhile.
    _records = null;
    unawaited(_load());
  }

  @override
  void dispose() {
    widget.ledger.revision.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final token = ++_loading;
    final vendor = widget.vendor;
    final read = await widget.ledger.monthRead(widget.month);
    final records = read.records.where((r) => usageVendor(r) == vendor);
    if (!mounted || token != _loading) return;
    setState(() {
      _records = records.toList();
      _failed = read.failed;
    });
  }

  @override
  Widget build(BuildContext context) {
    final records = _records;
    if (records == null) return const SizedBox.shrink();
    if (records.isNotEmpty) return widget.builder(context, records);
    final failed = _failed;
    return EmptyNote(
      failed
          ? _tr(
              widget.language,
              '用量记录读取失败，稍后再试。',
              'Usage records could not be read. Try again later.',
            )
          : _tr(
              widget.language,
              '这个月没有这家厂商的调用。',
              'No calls to this vendor this month.',
            ),
      icon: failed ? LucideIcons.circleAlert : LucideIcons.receipt,
    );
  }
}

/// One vendor's month: each service's models with their own units.
class UsageVendorPage extends StatelessWidget {
  const UsageVendorPage({
    super.key,
    required this.ledger,
    required this.language,
    required this.month,
    required this.vendor,
  });
  final UsageLedger ledger;
  final String language, vendor;
  final DateTime month;
  String _t(String zh, String en) => _tr(language, zh, en);

  @override
  Widget build(BuildContext context) => NovaPage(
    title: usageVendorLabel(vendor, language),
    body: UsageMonthRecords(
      ledger: ledger,
      month: month,
      vendor: vendor,
      language: language,
      builder: (context, records) {
        final data = UsageMonth(records);
        final t = data.vendors[vendor] ?? UsageTotals();
        final models = data.models(vendor);
        final source = t.source;
        return ListView(
          padding: const EdgeInsets.only(top: 8, bottom: 24),
          children: [
            Container(
              margin: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
              decoration: BoxDecoration(
                color: Nova.sheetCell,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        _t('${month.month} 月', '${month.year}-${month.month}'),
                        style: TextStyle(color: Nova.secondary, fontSize: 13),
                      ),
                      const Spacer(),
                      Text(
                        _t('${t.calls} 次调用', '${t.calls} calls'),
                        style: TextStyle(color: Nova.tertiary, fontSize: 13),
                      ),
                    ],
                  ),
                  Text(
                    usageAmountOrReason(t, language),
                    style: TextStyle(
                      fontSize: 30,
                      fontWeight: FontWeight.w700,
                      color: t.priced ? Nova.text : Nova.tertiary,
                    ),
                  ),
                  if (t.priced)
                    Text(
                      _t(
                        '按 ${usagePriceDate.substring(5)} 价格估算',
                        'Estimated at $usagePriceDate prices',
                      ),
                      style: TextStyle(color: Nova.tertiary, fontSize: 12),
                    ),
                ],
              ),
            ),
            for (final service in UsageService.values)
              if (models[service] case final byModel?)
                NovaSection(
                  header: usageServiceLabel(service, language),
                  surface: Nova.sheetCell,
                  children: [
                    for (final MapEntry(key: model, value: m)
                        in byModel.entries)
                      NovaTile(
                        surface: Nova.sheetCell,
                        title: model,
                        titleLines: 2,
                        muted: !m.priced,
                        subtitle: Text(
                          '${usageMeters(m, language)} · ${_t('${m.calls} 次', '${m.calls} calls')}',
                        ),
                        trailing: Text(
                          usageAmountOrReason(m, language),
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: m.priced ? Nova.text : Nova.tertiary,
                          ),
                        ),
                      ),
                  ],
                ),
            NovaSection(
              surface: Nova.sheetCell,
              children: [
                NovaTile(
                  key: const ValueKey('usage.recent'),
                  surface: Nova.sheetCell,
                  title: _t('最近调用', 'Recent calls'),
                  trailing: const Icon(CupertinoIcons.chevron_right, size: 16),
                  onTap: () => Navigator.of(context).push<void>(
                    novaRoute(
                      (_) => UsageCallsPage(
                        ledger: ledger,
                        language: language,
                        month: month,
                        vendor: vendor,
                      ),
                    ),
                  ),
                ),
                if (source != null)
                  NovaTile(
                    surface: Nova.sheetCell,
                    title: _t('单价来源', 'Price source'),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _t('官方价格页', 'Official page'),
                          style: TextStyle(color: Nova.secondary, fontSize: 15),
                        ),
                        const SizedBox(width: 6),
                        Icon(
                          LucideIcons.arrowUpRight,
                          size: 16,
                          color: Nova.secondary,
                        ),
                      ],
                    ),
                    onTap: () => unawaited(
                      launchUrl(
                        Uri.parse(source),
                        mode: LaunchMode.externalApplication,
                      ),
                    ),
                  ),
              ],
            ),
          ],
        );
      },
    ),
  );
}

/// A vendor's calls this month, newest first, by day.
class UsageCallsPage extends StatelessWidget {
  const UsageCallsPage({
    super.key,
    required this.ledger,
    required this.language,
    required this.month,
    required this.vendor,
  });
  final UsageLedger ledger;
  final String language, vendor;
  final DateTime month;
  String _t(String zh, String en) => _tr(language, zh, en);

  String _size(UsageRecord r) => switch (r.service) {
    UsageService.asr when r.audioMs != null => _duration(r.audioMs!, language),
    UsageService.tts when r.characters != null => _t(
      '${r.characters} 字',
      '${r.characters} chars',
    ),
    _ when r.inputTokens != null && r.outputTokens != null => _t(
      '输入 ${r.inputTokens} · 输出 ${r.outputTokens} 词元',
      'in ${r.inputTokens} · out ${r.outputTokens} tokens',
    ),
    _ => _t('未返回用量', 'No usage reported'),
  };

  @override
  Widget build(BuildContext context) => NovaPage(
    title: _t('最近调用', 'Recent calls'),
    actions: [
      TextButton(
        key: const ValueKey('usage.export'),
        onPressed: () =>
            unawaited(exportUsage(context, language: language, ledger: ledger)),
        child: Text(_t('导出', 'Export')),
      ),
    ],
    body: UsageMonthRecords(
      ledger: ledger,
      month: month,
      vendor: vendor,
      language: language,
      builder: (context, all) {
        final records = all.reversed.take(300).toList();
        final days = <DateTime, List<UsageRecord>>{};
        for (final r in records) {
          (days[DateTime(r.at.year, r.at.month, r.at.day)] ??= []).add(r);
        }
        final now = DateTime.now(),
            today = DateTime(now.year, now.month, now.day);
        return ListView(
          padding: const EdgeInsets.only(top: 8, bottom: 24),
          children: [
            for (final MapEntry(key: day, value: calls) in days.entries)
              NovaSection(
                header: day == today
                    ? _t('今天', 'Today')
                    : day == today.subtract(const Duration(days: 1))
                    ? _t('昨天', 'Yesterday')
                    : _t(
                        '${day.month} 月 ${day.day} 日',
                        '${day.month}/${day.day}',
                      ),
                surface: Nova.sheetCell,
                children: [
                  for (final r in calls)
                    NovaTile(
                      surface: Nova.sheetCell,
                      title:
                          '${usageFeatureLabel(r.feature, language)} · ${usageServiceLabel(r.service, language)}',
                      titleTag: switch (r.outcome) {
                        UsageOutcome.cancelled => _t('已打断', 'Interrupted'),
                        UsageOutcome.error => _t('失败', 'Failed'),
                        UsageOutcome.success => null,
                      },
                      subtitle: Text(
                        '${TimeOfDay.fromDateTime(r.at).format(context)} · ${r.model} · ${_size(r)}',
                      ),
                      trailing: Text(
                        _callAmount(r),
                        style: TextStyle(fontSize: 14, color: Nova.secondary),
                      ),
                    ),
                ],
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(32, 4, 32, 0),
              child: Text(
                _t('明细保留 12 个月。', 'Details are kept for 12 months.'),
                style: TextStyle(color: Nova.tertiary, fontSize: 12.5),
              ),
            ),
          ],
        );
      },
    ),
  );

  String _callAmount(UsageRecord r) {
    if (usageUnbilled(r)) return _t('不计费', 'Not billed');
    final p = priceUsage(r);
    if (p == null) return '—';
    final t = UsageTotals()
      ..cny = p.cny
      ..usd = p.usd
      ..pricedCalls = 1
      ..dollarCalls = p.dollars ? 1 : 0;
    return usageAmount(t, fine: true);
  }
}

/// Saves every kept record as CSV where the person chooses.
Future<void> exportUsage(
  BuildContext context, {
  required String language,
  UsageLedger? ledger,
}) async {
  try {
    final csv = await (ledger ?? UsageLedger.instance).exportCsv();
    final now = DateTime.now();
    await FilePicker.saveFile(
      mimeType: 'text/csv',
      fileName:
          'nearside-usage-${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}.csv',
      bytes: Uint8List.fromList(utf8.encode(csv)),
    );
  } catch (_) {
    if (!context.mounted) return;
    NovaFloatingNotice.show(
      context,
      title: _tr(language, '没能导出，请重试', 'Could not export. Try again.'),
      icon: LucideIcons.circleAlert,
    );
  }
}

/// Clears the records at once, with an undo.
Future<void> clearUsage(
  BuildContext context, {
  required String language,
  UsageLedger? ledger,
}) async {
  final l = ledger ?? UsageLedger.instance;
  final cleared = await l.clear();
  if (!context.mounted) return;
  if (!cleared) {
    NovaFloatingNotice.show(
      context,
      title: _tr(language, '没能清空，请重试', 'Could not clear. Try again.'),
      icon: LucideIcons.circleAlert,
    );
    return;
  }
  NovaFloatingNotice.show(
    context,
    title: _tr(language, '已清空用量记录', 'Usage records cleared'),
    icon: LucideIcons.trash2,
    actionLabel: _tr(language, '撤销', 'Undo'),
    onAction: () => unawaited(l.undoClear()),
  );
}

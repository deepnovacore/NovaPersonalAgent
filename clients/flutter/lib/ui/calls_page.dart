import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../call/call_answering.dart';
import '../call/call_controller.dart';
import '../call/call_platform.dart';
import '../call/call_records.dart';
import '../call/call_task.dart';
import 'components.dart';
import 'local_dialog.dart';
import 'theme.dart';
import '../call/call_sheet.dart' show callReasonCopy;
import '../persona/user_name.dart';
import 'nova_notice.dart';
import 'motion.dart';

/// Opens AI phone calls: answering, placing, and the call log.
Future<void> showCallsPage(
  BuildContext context,
  CallController calls, {
  required String language,
  CallRecordStore? records,
  Future<void> Function()? openPhoneControl,
}) => Navigator.of(context).push<void>(
  CupertinoPageRoute(
    builder: (_) => CallsPage(
      calls: calls,
      language: language,
      records: records,
      openPhoneControl: openPhoneControl,
    ),
  ),
);

enum _Segment { answer, place, log }

class CallsPage extends StatefulWidget {
  const CallsPage({
    super.key,
    required this.calls,
    required this.language,
    this.records,
    this.openPhoneControl,
  });
  final CallController calls;
  final String language;
  final CallRecordStore? records;

  /// Pairs the phone helper that carries call audio.
  final Future<void> Function()? openPhoneControl;
  @override
  State<CallsPage> createState() => _CallsPageState();
}

class _CallsPageState extends State<CallsPage> {
  _Segment _segment = _Segment.answer;
  CallAnsweringStatus? _status;
  CallReadiness? _readiness;
  bool _voice = true;
  String? _error;

  CallController get _calls => widget.calls;
  CallAnsweringConfig get _config => _calls.answering;
  String _t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  void initState() {
    super.initState();
    unawaited(_calls.ensureMonitorLoaded().then((_) => _refresh()));
    unawaited(widget.records?.open());
  }

  Future<void> _refresh() async {
    CallAnsweringStatus? status;
    CallReadiness? readiness;
    try {
      status = await _calls.platform.answeringStatus();
    } catch (_) {}
    try {
      readiness = await _calls.platform.status();
    } catch (_) {}
    final voice = await (_calls.voiceReady?.call() ?? Future.value(true))
        .catchError((Object _) => false);
    if (!mounted) return;
    setState(() {
      _status = status ?? _status;
      _readiness = readiness ?? _readiness;
      _voice = voice;
    });
  }

  Future<void> _update(CallAnsweringConfig next) async {
    await _calls.setAnswering(next);
    await _refresh();
  }

  bool get _ready => (_readiness?.ready ?? false) && _voice;

  // ── Shared pieces ──

  Widget _value(
    String id,
    IconData icon,
    String title,
    String value,
    VoidCallback? onTap,
  ) => NovaTile(
    key: ValueKey('calls.$id'),
    surface: Nova.sheetCell,
    leading: Icon(icon, size: 21, color: Nova.secondary),
    title: title,
    titleLines: 1,
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 140),
          child: Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: Nova.secondary, fontSize: 15),
          ),
        ),
        const SizedBox(width: 4),
        const CupertinoListTileChevron(),
      ],
    ),
    onTap: onTap,
  );

  Future<T?> _choose<T>(
    String title,
    List<(T, String, String?)> options,
    T current,
  ) => showNovaSheet<T>(
    context,
    useSafeArea: true,
    backgroundColor: Nova.sheet,
    builder: (context) => SafeArea(
      child: SingleChildScrollView(
        child: NovaSection(
          surface: Nova.sheetCell,
          margin: const EdgeInsets.fromLTRB(16, 16, 16, 12),
          header: title,
          children: [
            for (final (value, label, detail) in options)
              NovaTile(
                surface: Nova.sheetCell,
                title: label,
                subtitle: detail == null ? null : Text(detail),
                trailing: value == current
                    ? Icon(LucideIcons.check, size: 18, color: Nova.accent)
                    : null,
                onTap: () => Navigator.pop(context, value),
              ),
          ],
        ),
      ),
    ),
  );

  Future<void> _editText(
    String title,
    String value,
    int limit,
    void Function(String) save, {
    String? hint,
    int lines = 1,
  }) async {
    final next = await editTextSheet(
      context,
      language: widget.language,
      title: title,
      value: value,
      hint: hint,
      limit: limit,
      lines: lines,
    );
    if (next != null) save(next);
  }

  Future<void> _editName() => _editText(
    _t('称呼', 'What to call you'),
    // Callers hear this name, so it is only ever saved here; the chat's
    // name is offered, never used unasked.
    _config.ownerName.isEmpty ? UserNameStore.shared.name : _config.ownerName,
    CallAnsweringConfig.maxName,
    (v) => unawaited(_update(_config.copyWith(ownerName: v))),
    hint: _t('例如：王先生', 'For example: Alex'),
  );

  Widget _nameTile() => _value(
    'name',
    LucideIcons.userRound,
    _t('称呼', 'What to call you'),
    _config.ownerName.isEmpty ? _t('未设置', 'Not set') : _config.ownerName,
    _editName,
  );

  // ── Answering ──

  String get _standing {
    if (!_config.enabled) return _t('未开启', 'Off');
    if (!_ready) {
      return _t('还差准备，点右上角查看', 'Setup unfinished; see the top right');
    }
    if (_status?.keepAliveRunning == true) return _t('待命中', 'Standing by');
    return _t('已开启', 'On');
  }

  String _scopeLabel(CallAnswerScope scope) => switch (scope) {
    CallAnswerScope.unknown => _t('陌生号码', 'Unknown numbers'),
    CallAnswerScope.all => _t('全部来电', 'All calls'),
    CallAnswerScope.listed => _t('仅指定号码', 'Chosen numbers only'),
  };

  String _count(List<String> numbers) => numbers.isEmpty
      ? _t('未添加', 'None')
      : _t('${numbers.length} 个', '${numbers.length}');

  Future<void> _chooseMode() async {
    final mode = await _choose(_t('接听方式', 'How Nova answers'), [
      (
        CallAnswerMode.ask,
        _t('先问我', 'Ask me first'),
        _t(
          '来电时弹出通知，你点了才接',
          'A notification asks; Nova answers only if you tap',
        ),
      ),
      (
        CallAnswerMode.auto,
        _t('自动接听', 'Answer automatically'),
        _t('响铃几秒后由 Nova 接起', 'Nova picks up after a few rings'),
      ),
    ], _config.mode);
    if (mode == null || mode == _config.mode || !mounted) return;
    if (mode == CallAnswerMode.auto) {
      final ok = await showLocalDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(_t('让 Nova 自动接听？', 'Let Nova answer by itself?')),
          content: Text(
            _t(
              '符合接听范围的来电，响铃 ${_config.waitSeconds} 秒后 Nova 会直接接起，并说明自己是 AI 助手。接起前你可以自己接，或在通知里点「我自己接」；接起后也能随时接管。',
              'Calls in range are picked up after ${_config.waitSeconds} seconds of ringing, and Nova says it is an AI assistant. Until then you can answer yourself or tap I\'ll answer; after that you can take over at any time.',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(_t('取消', 'Cancel')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(_t('开启', 'Turn on')),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }
    await _update(_config.copyWith(mode: mode));
  }

  Future<void> _chooseWait() async {
    final wait = await _choose(_t('接听等待', 'Ring for'), [
      for (final s in CallAnsweringConfig.waitChoices)
        (s, _t('$s 秒', '$s seconds'), null),
    ], _config.waitSeconds);
    if (wait != null) await _update(_config.copyWith(waitSeconds: wait));
  }

  Future<void> _chooseScope() async {
    final scope = await _choose(_t('接听范围', 'Which calls'), [
      (
        CallAnswerScope.unknown,
        _scopeLabel(CallAnswerScope.unknown),
        _t('通讯录里的人来电照常响铃', 'Calls from your contacts ring as usual'),
      ),
      (
        CallAnswerScope.all,
        _scopeLabel(CallAnswerScope.all),
        _t('包括通讯录里的人', 'Contacts too'),
      ),
      (
        CallAnswerScope.listed,
        _scopeLabel(CallAnswerScope.listed),
        _t('只有你添加的号码', 'Only the numbers you add'),
      ),
    ], _config.scope);
    if (scope != null) await _update(_config.copyWith(scope: scope));
  }

  Future<void> _openNumbers({required bool always}) =>
      Navigator.of(context).push<void>(
        CupertinoPageRoute(
          builder: (_) => _NumbersPage(
            calls: _calls,
            always: always,
            language: widget.language,
          ),
        ),
      );

  Future<void> _contacts() async {
    try {
      await _calls.platform.requestContactsPermission();
    } catch (_) {}
    await _refresh();
  }

  List<Widget> _answering() => [
    NovaSection(
      surface: Nova.sheetCell,
      footer: _t(
        '开启后会有一条常驻通知，Nova 在后台待命。重启手机后需要重新配对手机助手。',
        'Shows a persistent notification while Nova stands by. After a restart, pair the phone helper again.',
      ),
      children: [
        NovaSwitchRow(
          key: const ValueKey('calls.enabled'),
          surface: Nova.sheetCell,
          leading: Icon(LucideIcons.bellRing, size: 21, color: Nova.secondary),
          title: _t('代接来电', 'Answer calls for me'),
          subtitle: _standing,
          value: _config.enabled,
          onChanged: (v) async {
            // Not ready, it could not answer anything: finish setup first.
            if (v && _readiness != null && !_ready) {
              await _openReadiness();
              if (!mounted || !_ready) return;
            }
            await _update(_config.copyWith(enabled: v, keepAlive: v));
          },
        ),
        if (_config.enabled && _readiness != null && !_ready)
          NovaTile(
            key: const ValueKey('calls.finish_setup'),
            surface: Nova.sheetCell,
            leading: Icon(LucideIcons.wrench, size: 21, color: Nova.star),
            title: _t('还差一步才能代接', 'One step left before Nova can answer'),
            subtitle: Text(_t('点这里完成准备', 'Tap to finish setup')),
            onTap: _openReadiness,
          ),
      ],
    ),
    if (_config.enabled)
      NovaSection(
        surface: Nova.sheetCell,
        header: _t('代接规则', 'Rules'),
        footer:
            _config.mode == CallAnswerMode.auto &&
                _status?.offerNotifications == false
            ? _t(
                '来电通知没有开启横幅：Nova 不会自动接听，来电照常响铃。在系统设置里打开 NearSide 的来电通知并允许横幅后才会生效。',
                'Call notifications can\'t show as a banner, so Nova will not answer by itself and calls ring as usual. Allow banners for NearSide\'s call notifications in system settings.',
              )
            : _config.mode == CallAnswerMode.auto
            ? _t(
                '响铃 ${_config.waitSeconds} 秒后 Nova 接起。在那之前你可以自己接，或在通知里点「我自己接」。',
                'Nova picks up after ${_config.waitSeconds} seconds. Until then you can answer yourself or tap I\'ll answer.',
              )
            : _t(
                '来电时会弹出通知问你，点了才接；不理会就照常响铃。',
                'A notification asks when a call comes in. Nova answers only if you tap; otherwise it rings as usual.',
              ),
        children: [
          _value(
            'mode',
            LucideIcons.hand,
            _t('接听方式', 'How Nova answers'),
            _config.mode == CallAnswerMode.auto
                ? _t('自动接听', 'Automatically')
                : _t('先问我', 'Ask me first'),
            _chooseMode,
          ),
          if (_config.mode == CallAnswerMode.auto)
            _value(
              'wait',
              LucideIcons.clock,
              _t('接听等待', 'Ring for'),
              _t('${_config.waitSeconds} 秒', '${_config.waitSeconds} s'),
              _chooseWait,
            ),
          _value(
            'scope',
            LucideIcons.users,
            _t('接听范围', 'Which calls'),
            _scopeLabel(_config.scope),
            _chooseScope,
          ),
          if (_config.scope == CallAnswerScope.listed)
            _value(
              'always',
              LucideIcons.listChecks,
              _t('指定号码', 'Chosen numbers'),
              _count(_config.always),
              () => _openNumbers(always: true),
            ),
          // With chosen numbers only, every other call already rings as usual.
          if (_config.scope != CallAnswerScope.listed)
            _value(
              'never',
              LucideIcons.heart,
              _t('始终由本人接听', 'Always answer myself'),
              _count(_config.never),
              () => _openNumbers(always: false),
            ),
          if (_config.scope == CallAnswerScope.unknown)
            NovaTile(
              key: const ValueKey('calls.contacts'),
              surface: Nova.sheetCell,
              leading: Icon(
                LucideIcons.bookUser,
                size: 21,
                color: Nova.secondary,
              ),
              title: _t('通讯录', 'Contacts'),
              subtitle: Text(
                _status == null
                    ? ''
                    : _status!.contactsPermission
                    ? _t(
                        '已允许：只用来判断来电是不是联系人',
                        'Allowed, only to tell contacts apart',
                      )
                    : _config.mode == CallAnswerMode.auto
                    ? _t(
                        '未允许：分不出联系人，Nova 只会先问你、不会自动接',
                        'Not allowed: contacts can\'t be told apart, so Nova asks instead of answering by itself',
                      )
                    : _t(
                        '未允许：所有来电都算陌生号码',
                        'Not allowed: every call counts as unknown',
                      ),
              ),
              trailing: _status?.contactsPermission == false
                  ? CupertinoButton(
                      padding: EdgeInsets.zero,
                      minimumSize: Size.zero,
                      onPressed: _contacts,
                      child: Text(_t('允许', 'Allow')),
                    )
                  : null,
            ),
        ],
      ),
    NovaSection(
      surface: Nova.sheetCell,
      header: _t('接起来怎么说', 'What Nova says'),
      children: [
        _value(
          'greeting',
          LucideIcons.messageCircle,
          _t('开场白', 'Opening line'),
          _config.greeting.isEmpty ? _t('默认', 'Default') : _t('已设置', 'Set'),
          () => _editText(
            _t('开场白', 'Opening line'),
            _config.greeting,
            CallAnsweringConfig.maxGreeting,
            (v) => unawaited(_update(_config.copyWith(greeting: v))),
            hint: _t(
              '您好，我是 Nova，TA 现在不方便接电话，我帮您带个话。',
              'Hi, this is Nova. They can\'t take the call right now, but I can pass on a message.',
            ),
            lines: 3,
          ),
        ),
        _value(
          'note',
          LucideIcons.fileText,
          _t('给 Nova 的交代', 'Notes for Nova'),
          _config.note.isEmpty ? _t('未填写', 'None') : _t('已填写', 'Written'),
          () => _editText(
            _t('给 Nova 的交代', 'Notes for Nova'),
            _config.note,
            CallAnsweringConfig.maxNote,
            (v) => unawaited(_update(_config.copyWith(note: v))),
            hint: _t(
              '快递放门口；推销一律婉拒',
              'Leave parcels at the door; decline sales calls',
            ),
            lines: 4,
          ),
        ),
        _nameTile(),
      ],
    ),
  ];

  // ── Placing ──

  Future<void> _dial() async {
    (String, String)? draft;
    String? problem;
    // A refused number reopens the sheet with what was typed and why.
    while (true) {
      draft = await showNovaSheet<(String, String)>(
        context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Nova.sheet,
        builder: (_) => _DialSheet(
          language: widget.language,
          number: draft?.$1 ?? '',
          goal: draft?.$2 ?? '',
          problem: problem,
        ),
      );
      if (draft == null || !mounted) return;
      if (!_calls.idle) {
        setState(
          () => _error = _t('已有一通电话在进行', 'A call is already in progress'),
        );
        return;
      }
      setState(() => _error = null);
      // The same confirmation card as a call Nova proposes in chat; the
      // name set for answering is how Nova introduces the owner here too.
      final result = await _calls.request({
        'number': draft.$1,
        'goal': draft.$2,
        if (_config.ownerName.isNotEmpty) 'caller_name': _config.ownerName,
      });
      if (!mounted) return;
      final reason = result['status'] == 'refused' ? result['reason'] : null;
      if (reason is! String) return;
      problem = reason.startsWith('invalid_')
          ? _t('号码或事由不能用，请检查后再试', 'Check the number and the purpose')
          : callReasonCopy(reason, _t);
      if (!reason.startsWith('invalid_') &&
          reason != 'emergency_number' &&
          reason != 'special_code') {
        setState(() => _error = problem);
        return;
      }
    }
  }

  Future<void> _chooseMonitor() async {
    final mode = await _choose(_t('通话时听谁', 'During a call, hear'), [
      (
        CallMonitorMode.farEnd,
        _t('听对方', 'The other party'),
        _t('这台手机同时只能放一边的声音', 'This phone can play only one side at a time'),
      ),
      (CallMonitorMode.agent, _t('听 Nova', 'Nova'), null),
    ], _calls.monitorMode);
    if (mode != null) await _calls.setMonitor(mode);
  }

  List<Widget> _placing() => [
    NovaSection(
      surface: Nova.sheetCell,
      footer: _t(
        '每通电话拨出前都会让你确认号码和要办的事。Nova 会先说明自己是 AI 助手。',
        'Before every call you confirm the number and the purpose. Nova says it is an AI assistant first.',
      ),
      children: [
        NovaTile(
          key: const ValueKey('calls.dial'),
          surface: Nova.sheetCell,
          leading: Icon(LucideIcons.phoneOutgoing, size: 21, color: Nova.voice),
          title: _t('让 Nova 打个电话', 'Have Nova make a call'),
          subtitle: Text(
            _t(
              '也可以直接在对话里说，比如「帮我订明晚两位」',
              'Or ask in chat, like "book a table for two tomorrow"',
            ),
          ),
          trailing: const CupertinoListTileChevron(),
          onTap: _calls.idle ? _dial : null,
        ),
      ],
    ),
    if (_error != null) NovaNotice(_error!),
    NovaSection(
      surface: Nova.sheetCell,
      header: _t('通话设置', 'Call settings'),
      children: [
        _value(
          'monitor',
          LucideIcons.headphones,
          _t('通话时听谁', 'During a call, hear'),
          _calls.monitorMode == CallMonitorMode.agent
              ? _t('听 Nova', 'Nova')
              : _t('听对方', 'The other party'),
          _chooseMonitor,
        ),
        _nameTile(),
      ],
    ),
  ];

  // ── Log ──

  String _day(DateTime t) {
    final today = DateUtils.dateOnly(DateTime.now());
    final day = DateUtils.dateOnly(t);
    final diff = today.difference(day).inDays;
    if (diff == 0) return _t('今天', 'Today');
    if (diff == 1) return _t('昨天', 'Yesterday');
    return _t('${t.month}月${t.day}日', '${t.month}/${t.day}');
  }

  List<Widget> _log() {
    final store = widget.records;
    final records = store?.records ?? const <CallRecord>[];
    if (records.isEmpty) {
      // Not empty, just unreadable for now (e.g. the phone is still locked).
      final unreadable = store?.damaged ?? false;
      return [
        Padding(
          padding: const EdgeInsets.fromLTRB(32, 64, 32, 0),
          child: Column(
            children: [
              Icon(LucideIcons.phone, size: 32, color: Nova.tertiary),
              const SizedBox(height: 12),
              Text(
                unreadable
                    ? _t('通话记录暂时读不出来', 'Call records can’t be read right now')
                    : _t('还没有通话记录', 'No calls yet'),
                style: NovaText.heading,
              ),
              const SizedBox(height: 6),
              Text(
                unreadable
                    ? _t(
                        '记录还在，解锁手机后重新打开这一页即可。',
                        'They are still there. Unlock the phone and open this page again.',
                      )
                    : _t(
                        'Nova 接打的电话会记在这里，只存文字，不存录音。',
                        'Calls Nova places or answers appear here, as text only.',
                      ),
                textAlign: TextAlign.center,
                style: TextStyle(color: Nova.secondary, height: 1.5),
              ),
            ],
          ),
        ),
      ];
    }
    final groups = <String, List<CallRecord>>{};
    for (final r in records) {
      (groups[_day(r.startedAt)] ??= []).add(r);
    }
    return [
      for (final MapEntry(key: day, value: rows) in groups.entries)
        NovaSection(
          surface: Nova.sheetCell,
          header: day,
          children: [for (final r in rows) _recordTile(r)],
        ),
      NovaSection(
        surface: Nova.sheetCell,
        children: [
          NovaTile(
            key: const ValueKey('calls.clear'),
            surface: Nova.sheetCell,
            title: _t('清空通话记录', 'Clear call log'),
            leading: Icon(LucideIcons.trash2, size: 20, color: Nova.red),
            onTap: _clearLog,
          ),
        ],
      ),
    ];
  }

  Widget _recordTile(CallRecord r) {
    final who = r.callee.isNotEmpty
        ? r.callee
        : r.number.isNotEmpty
        ? r.number
        : _t('未知号码', 'Unknown number');
    final line = r.result.isNotEmpty
        ? r.result.split('\n').first
        : callStatusLabel(r.status, widget.language);
    String two(int n) => n.toString().padLeft(2, '0');
    return NovaTile(
      key: ValueKey('calls.record.${r.id}'),
      surface: Nova.sheetCell,
      leading: Icon(
        r.incoming ? LucideIcons.phoneIncoming : LucideIcons.phoneOutgoing,
        size: 20,
        color: r.connectedSeconds > 0 ? Nova.voice : Nova.tertiary,
      ),
      title: who,
      titleLines: 1,
      subtitle: Text(line, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(
            '${two(r.startedAt.hour)}:${two(r.startedAt.minute)}',
            style: TextStyle(color: Nova.secondary, fontSize: 13),
          ),
          if (r.connectedSeconds > 0)
            Text(
              formatCallDuration(r.connectedSeconds, widget.language),
              style: TextStyle(color: Nova.tertiary, fontSize: 12),
            ),
        ],
      ),
      onTap: () => Navigator.of(context).push<void>(
        CupertinoPageRoute(
          builder: (_) => _RecordPage(
            record: r,
            language: widget.language,
            onDelete: () async {
              try {
                await widget.records?.remove(r.id);
                return true;
              } catch (_) {
                return false;
              }
            },
          ),
        ),
      ),
    );
  }

  Future<void> _clearLog() async {
    final ok = await showLocalDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(_t('清空通话记录？', 'Clear the call log?')),
        content: Text(
          _t(
            '所有通话的文字记录都会从这台手机删除，无法恢复。对话里的通话摘要不受影响。',
            'Every call record is deleted from this phone. This can not be undone. Call summaries in your chats stay.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(_t('取消', 'Cancel')),
          ),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: Nova.red),
            onPressed: () => Navigator.pop(context, true),
            child: Text(_t('清空', 'Clear')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await widget.records?.clear();
    } catch (_) {
      if (mounted) {
        NovaFloatingNotice.show(
          context,
          title: _t('没能清空，请重试。', 'Could not clear. Please retry.'),
          tone: NovaNoticeTone.error,
        );
      }
    }
  }

  // ── Readiness ──

  Future<void> _openReadiness() async {
    await _refresh();
    if (!mounted) return;
    await Navigator.of(context).push<void>(
      CupertinoPageRoute(
        builder: (_) => _ReadinessPage(
          calls: _calls,
          language: widget.language,
          openPhoneControl: widget.openPhoneControl,
        ),
      ),
    );
    await _refresh();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Nova.sheet,
    appBar: AppBar(
      backgroundColor: Nova.sheet,
      centerTitle: true,
      title: Text(
        _t('AI 接打电话', 'AI phone calls'),
        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
      ),
      actions: [
        IconButton(
          key: const ValueKey('calls.readiness'),
          tooltip: _t('准备情况', 'Setup'),
          icon: Badge(
            isLabelVisible: _readiness != null && !_ready,
            smallSize: 8,
            backgroundColor: Nova.star,
            child: const Icon(LucideIcons.settings2, size: 22),
          ),
          onPressed: _openReadiness,
        ),
        const SizedBox(width: 6),
      ],
    ),
    body: Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: SizedBox(
            width: double.infinity,
            child: CupertinoSlidingSegmentedControl<_Segment>(
              key: const ValueKey('calls.segments'),
              groupValue: _segment,
              thumbColor: Nova.sheetCell,
              backgroundColor: Nova.inset,
              onValueChanged: (v) {
                if (v != null) setState(() => _segment = v);
              },
              children: {
                _Segment.answer: _segmentLabel(_t('接听', 'Answer')),
                _Segment.place: _segmentLabel(_t('拨打', 'Place')),
                _Segment.log: _segmentLabel(_t('记录', 'Log')),
              },
            ),
          ),
        ),
        Expanded(
          child: ListenableBuilder(
            listenable: Listenable.merge([_calls, ?widget.records]),
            builder: (context, _) => ListView(
              key: ValueKey('calls.list.${_segment.name}'),
              padding: EdgeInsets.only(
                top: 8,
                bottom: 28 + MediaQuery.paddingOf(context).bottom,
              ),
              children: [
                ...switch (_segment) {
                  _Segment.answer => _answering(),
                  _Segment.place => _placing(),
                  _Segment.log => _log(),
                },
                Padding(
                  padding: const EdgeInsets.fromLTRB(32, 12, 32, 0),
                  child: Text(
                    _t(
                      '仅在 AI 接管期间把通话音频发给你选的语音服务，不保存录音。文字记录加密保存在这台手机上，随时可以接管。',
                      'Call audio goes to your chosen voice service only while Nova is on the call, and is never recorded. Text records stay encrypted on this phone. You can take over at any time.',
                    ),
                    style: TextStyle(
                      color: Nova.tertiary,
                      fontSize: 12.5,
                      height: 1.5,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );

  Widget _segmentLabel(String text) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 7),
    child: Text(
      text,
      style: TextStyle(
        color: Nova.text,
        fontSize: 15,
        fontWeight: FontWeight.w500,
      ),
    ),
  );
}

/// Where AI calling stands, as the Settings row says it.
String callsStandingLabel(CallController calls, String language) {
  final zh = language == 'zh';
  if (!calls.answering.enabled) return zh ? '未开启' : 'Off';
  if (calls.standingBy == false) return zh ? '还差准备' : 'Setup unfinished';
  return zh ? '待命中' : 'Standing by';
}

/// What a call ended as, in the owner's words.
String callStatusLabel(CallStatus status, String language) {
  final zh = language == 'zh';
  return switch (status) {
    CallStatus.completed => zh ? '已完成' : 'Completed',
    CallStatus.unanswered => zh ? '未接通' : 'Not answered',
    CallStatus.busy => zh ? '对方忙' : 'Busy',
    CallStatus.noVoice => zh ? '对方没有说话' : 'No one spoke',
    CallStatus.takenOver => zh ? '你接管了通话' : 'You took over',
    CallStatus.declined => zh ? '已取消' : 'Cancelled',
    CallStatus.timeLimit => zh ? '到时挂断' : 'Time limit',
    CallStatus.failed => zh ? '通话出了问题' : 'Something went wrong',
  };
}

String formatCallDuration(int seconds, String language) {
  final zh = language == 'zh';
  if (seconds < 60) return zh ? '$seconds 秒' : '${seconds}s';
  final m = seconds ~/ 60, s = seconds % 60;
  return zh
      ? (s == 0 ? '$m 分' : '$m 分 $s 秒')
      : (s == 0 ? '${m}m' : '${m}m ${s}s');
}

/// The "always" or "never" list; a number sits in one list only.
class _NumbersPage extends StatefulWidget {
  const _NumbersPage({
    required this.calls,
    required this.always,
    required this.language,
  });
  final CallController calls;
  final bool always;
  final String language;
  @override
  State<_NumbersPage> createState() => _NumbersPageState();
}

class _NumbersPageState extends State<_NumbersPage> {
  String? _error;
  String _t(String zh, String en) => widget.language == 'zh' ? zh : en;
  CallAnsweringConfig get _config => widget.calls.answering;
  List<String> get _mine => widget.always ? _config.always : _config.never;

  Future<void> _add() async {
    final typed = await editTextSheet(
      context,
      language: widget.language,
      title: _t('添加号码', 'Add a number'),
      hint: _t('电话号码', 'Phone number'),
      limit: 40,
    );
    if (!mounted || typed == null || typed.trim().isEmpty) return;
    final String number;
    try {
      number = await widget.calls.platform.validate(typed);
    } on PlatformException {
      if (mounted) {
        setState(() => _error = _t('这个号码无法使用', 'That number can not be used'));
      }
      return;
    } catch (_) {
      if (mounted) {
        setState(() => _error = _t('暂时无法检查号码', 'Could not check the number'));
      }
      return;
    }
    // Left before the check finished: add nothing the owner can not see.
    if (!mounted) return;
    setState(() => _error = null);
    // One line sits in one list, however it was written (+86 or bare).
    final key = callNumberKey(number);
    final mine = [..._mine];
    final other = [
      for (final n in widget.always ? _config.never : _config.always)
        if (callNumberKey(n) != key) n,
    ];
    if (!mine.any((n) => callNumberKey(n) == key) &&
        mine.length < CallAnsweringConfig.maxNumbers) {
      mine.add(number);
    }
    await widget.calls.setAnswering(
      widget.always
          ? _config.copyWith(always: mine, never: other)
          : _config.copyWith(never: mine, always: other),
    );
  }

  Future<void> _remove(String number) async {
    final before = _config;
    final mine = [..._mine]..remove(number);
    await widget.calls.setAnswering(
      widget.always
          ? _config.copyWith(always: mine)
          : _config.copyWith(never: mine),
    );
    if (!mounted) return;
    NovaFloatingNotice.show(
      context,
      title: widget.language == 'zh' ? '已移除 $number' : 'Removed $number',
      tone: NovaNoticeTone.info,
      actionLabel: widget.language == 'zh' ? '撤销' : 'Undo',
      onAction: () => unawaited(widget.calls.setAnswering(before)),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Nova.sheet,
    appBar: AppBar(
      backgroundColor: Nova.sheet,
      centerTitle: true,
      title: Text(
        widget.always
            ? _t('指定号码', 'Chosen numbers')
            : _t('始终由本人接听', 'Always answer myself'),
      ),
    ),
    body: ListenableBuilder(
      listenable: widget.calls,
      builder: (context, _) => ListView(
        padding: const EdgeInsets.only(top: 8, bottom: 28),
        children: [
          if (_error != null) NovaNotice(_error!),
          NovaSection(
            surface: Nova.sheetCell,
            footer: widget.always
                ? _t(
                    '只有这些号码来电时，Nova 才会接。',
                    'Nova answers only calls from these numbers.',
                  )
                : _t(
                    '这些号码来电时 Nova 不会接，照常响铃。',
                    'Nova never answers these numbers; the phone just rings.',
                  ),
            children: [
              for (final n in _mine)
                NovaTile(
                  surface: Nova.sheetCell,
                  title: n,
                  trailing: IconButton(
                    tooltip: _t('移除', 'Remove'),
                    icon: Icon(LucideIcons.x, size: 18, color: Nova.secondary),
                    onPressed: () => _remove(n),
                  ),
                ),
              NovaTile(
                key: const ValueKey('calls.numbers.add'),
                surface: Nova.sheetCell,
                title: _t('添加号码', 'Add a number'),
                leading: Icon(LucideIcons.plus, size: 20, color: Nova.accent),
                onTap: _add,
              ),
            ],
          ),
        ],
      ),
    ),
  );
}

/// The number and the purpose of a call the owner asks for by hand.
class _DialSheet extends StatefulWidget {
  const _DialSheet({
    required this.language,
    this.number = '',
    this.goal = '',
    this.problem,
  });
  final String language;
  final String number, goal;

  /// Why the last try was refused; shown under the number.
  final String? problem;
  @override
  State<_DialSheet> createState() => _DialSheetState();
}

class _DialSheetState extends State<_DialSheet> {
  late final _number = TextEditingController(text: widget.number),
      _goal = TextEditingController(text: widget.goal);
  String _t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  void dispose() {
    _number.dispose();
    _goal.dispose();
    super.dispose();
  }

  bool get _valid =>
      _number.text.trim().isNotEmpty &&
      _goal.text.trim().isNotEmpty &&
      _goal.text.trim().length <= CallTask.maxGoal;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(
      20,
      16,
      20,
      16 + MediaQuery.viewInsetsOf(context).bottom,
    ),
    child: ListenableBuilder(
      listenable: Listenable.merge([_number, _goal]),
      builder: (context, _) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            _t('让 Nova 打个电话', 'Have Nova make a call'),
            style: NovaText.heading,
          ),
          const SizedBox(height: 14),
          TextField(
            key: const ValueKey('calls.dial.number'),
            controller: _number,
            autofocus: true,
            keyboardType: TextInputType.phone,
            maxLength: 40,
            decoration: InputDecoration(
              labelText: _t('电话号码', 'Phone number'),
              counterText: '',
              errorText: widget.problem,
              errorMaxLines: 2,
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            key: const ValueKey('calls.dial.goal'),
            controller: _goal,
            minLines: 2,
            maxLines: 4,
            maxLength: CallTask.maxGoal,
            decoration: InputDecoration(
              labelText: _t('要办的事', 'What it is about'),
              hintText: _t(
                '问问明晚 7 点有没有两位的位子',
                'Ask if there is a table for two tomorrow at 7',
              ),
            ),
          ),
          const SizedBox(height: 8),
          FilledButton(
            key: const ValueKey('calls.dial.next'),
            onPressed: _valid
                ? () => Navigator.pop(context, (
                    _number.text.trim(),
                    _goal.text.trim(),
                  ))
                : null,
            child: Text(_t('下一步：确认', 'Next: confirm')),
          ),
        ],
      ),
    ),
  );
}

class _RecordPage extends StatelessWidget {
  const _RecordPage({
    required this.record,
    required this.language,
    required this.onDelete,
  });
  final CallRecord record;
  final String language;

  /// False when the log could not be rewritten.
  final Future<bool> Function()? onDelete;
  String _t(String zh, String en) => language == 'zh' ? zh : en;

  @override
  Widget build(BuildContext context) {
    final r = record;
    String two(int n) => n.toString().padLeft(2, '0');
    final when =
        '${r.startedAt.month}/${r.startedAt.day} ${two(r.startedAt.hour)}:${two(r.startedAt.minute)}';
    return Scaffold(
      backgroundColor: Nova.sheet,
      appBar: AppBar(
        backgroundColor: Nova.sheet,
        centerTitle: true,
        title: Text(
          r.incoming ? _t('来电', 'Incoming call') : _t('去电', 'Outgoing call'),
        ),
        actions: [
          if (onDelete != null)
            IconButton(
              tooltip: _t('删除这条记录', 'Delete this record'),
              icon: Icon(LucideIcons.trash2, size: 21, color: Nova.red),
              onPressed: () async {
                final sure = await showLocalDialog<bool>(
                  context: context,
                  builder: (dialog) => AlertDialog(
                    title: Text(_t('删除这条记录？', 'Delete this record?')),
                    content: Text(
                      _t(
                        '这通电话的文字记录会从这台手机删除，无法恢复。',
                        'This call\'s record is deleted from this phone. This can not be undone.',
                      ),
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(dialog, false),
                        child: Text(_t('取消', 'Cancel')),
                      ),
                      TextButton(
                        onPressed: () => Navigator.pop(dialog, true),
                        child: Text(
                          _t('删除', 'Delete'),
                          style: TextStyle(color: Nova.red),
                        ),
                      ),
                    ],
                  ),
                );
                if (sure != true || !context.mounted) return;
                final deleted = await onDelete!();
                if (!context.mounted) return;
                if (deleted) {
                  Navigator.pop(context);
                } else {
                  NovaFloatingNotice.show(
                    context,
                    title: _t('没能删除，请重试。', 'Could not delete. Please retry.'),
                    tone: NovaNoticeTone.error,
                  );
                }
              },
            ),
        ],
      ),
      body: SelectionArea(
        child: ListView(
          padding: const EdgeInsets.only(top: 8, bottom: 28),
          children: [
            NovaSection(
              surface: Nova.sheetCell,
              children: [
                NovaTile(
                  surface: Nova.sheetCell,
                  title: r.callee.isNotEmpty
                      ? r.callee
                      : r.number.isNotEmpty
                      ? r.number
                      : _t('未知号码', 'Unknown number'),
                  subtitle: Text(
                    [
                      if (r.callee.isNotEmpty && r.number.isNotEmpty) r.number,
                      when,
                      if (r.connectedSeconds > 0)
                        formatCallDuration(r.connectedSeconds, language),
                      callStatusLabel(r.status, language),
                    ].join(' · '),
                  ),
                ),
                if (r.goal.isNotEmpty)
                  NovaTile(
                    surface: Nova.sheetCell,
                    title: _t('要办的事', 'Purpose'),
                    subtitle: Text(r.goal),
                  ),
                if (r.result.isNotEmpty)
                  NovaTile(
                    surface: Nova.sheetCell,
                    title: _t('结果', 'Result'),
                    subtitle: Text(r.result),
                  ),
              ],
            ),
            if (r.transcript.isNotEmpty)
              NovaSection(
                surface: Nova.sheetCell,
                header: _t('文字记录', 'Transcript'),
                children: [
                  for (final (agent, text) in r.transcript)
                    NovaTile(
                      surface: Nova.sheetCell,
                      title: agent ? 'Nova' : _t('对方', 'Caller'),
                      subtitle: Text(text),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// Everything a call needs, each with its own fix.
class _ReadinessPage extends StatefulWidget {
  const _ReadinessPage({
    required this.calls,
    required this.language,
    this.openPhoneControl,
  });
  final CallController calls;
  final String language;
  final Future<void> Function()? openPhoneControl;
  @override
  State<_ReadinessPage> createState() => _ReadinessPageState();
}

class _ReadinessPageState extends State<_ReadinessPage> {
  CallReadiness? _readiness;
  bool _voice = true, _working = false;
  String? _error;
  String _t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    CallReadiness? readiness;
    try {
      readiness = await widget.calls.platform.status();
    } catch (_) {}
    final voice = await (widget.calls.voiceReady?.call() ?? Future.value(true))
        .catchError((Object _) => false);
    if (mounted) {
      setState(() {
        _readiness = readiness;
        _voice = voice;
      });
    }
  }

  Future<void> _run(Future<void> Function() fix) async {
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      await fix();
    } finally {
      await _refresh();
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _setUp() => _run(() async {
    final error = await widget.calls.setUp();
    if (error != null && mounted) {
      setState(
        () => _error = _t('没能完成设置（$error）', 'Setup did not finish ($error)'),
      );
    }
  });

  Widget _item(
    String id,
    String title,
    String detail,
    bool ok,
    VoidCallback? fix,
  ) => NovaTile(
    key: ValueKey('calls.ready.$id'),
    surface: Nova.sheetCell,
    leading: NovaSwitcher.icon(
      child: Icon(
        ok ? LucideIcons.circleCheck : LucideIcons.circleAlert,
        key: ValueKey(ok),
        size: 21,
        color: ok ? Nova.ok : Nova.amber,
      ),
    ),
    title: title,
    subtitle: Text(detail),
    trailing: ok || fix == null
        ? null
        : CupertinoButton(
            padding: EdgeInsets.zero,
            minimumSize: Size.zero,
            onPressed: _working ? null : fix,
            child: Text(_t('去设置', 'Set up')),
          ),
  );

  @override
  Widget build(BuildContext context) {
    final r = _readiness;
    return Scaffold(
      backgroundColor: Nova.sheet,
      appBar: AppBar(
        backgroundColor: Nova.sheet,
        centerTitle: true,
        title: Text(_t('准备情况', 'Setup')),
      ),
      body: ListView(
        padding: const EdgeInsets.only(top: 8, bottom: 28),
        children: [
          if (r != null && !r.supported)
            NovaNotice(
              _t(
                '这台手机的系统版本不支持 AI 接打电话。',
                'This phone\'s system version does not support AI calls.',
              ),
              tone: NovaTone.warning,
            ),
          if (_error != null) NovaNotice(_error!),
          NovaSection(
            surface: Nova.sheetCell,
            footer: _t(
              '通话声音经由手机助手转给 Nova，配对一次即可；手机重启后需要重新配对。',
              'Call audio reaches Nova through the phone helper. Pair once; pair again after a restart.',
            ),
            children: [
              _item(
                'helper',
                _t('手机助手', 'Phone helper'),
                r?.helper == true
                    ? _t('已连接', 'Connected')
                    : _t('未连接', 'Not connected'),
                r?.helper == true,
                widget.openPhoneControl == null
                    ? null
                    : () => _run(widget.openPhoneControl!),
              ),
              _item(
                'companion',
                _t('通话权限', 'Call access'),
                r?.granted == true
                    ? _t('已授权', 'Granted')
                    : _t('未授权', 'Not granted'),
                r?.granted == true,
                r?.helper == true ? _setUp : null,
              ),
              _item(
                'phone',
                _t('电话权限', 'Phone permission'),
                r?.phonePermission == true
                    ? _t('已允许', 'Allowed')
                    : _t('未允许', 'Not allowed'),
                r?.phonePermission == true,
                r?.helper == true ? _setUp : null,
              ),
              _item(
                'voice',
                _t('语音服务', 'Voice service'),
                _voice
                    ? _t('已配置', 'Configured')
                    : _t(
                        'Nova 需要语音服务才能在电话里说话',
                        'Nova needs a voice service to speak on calls',
                      ),
                _voice,
                () => _run(widget.calls.setUpVoice),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

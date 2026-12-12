import 'dart:async';
import 'hub_failure_text.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../persona/persona.dart';
import '../persona/user_name.dart';
import '../space/notice_prefs.dart';
import '../sync/hub_client.dart';
import '../sync/settings_sync.dart';
import '../sync/space_logs.dart';
import '../sync/space_sync.dart';
import 'components.dart';
import '../ledger/join_merge.dart';
import 'join_conflicts.dart';
import 'sync_pages.dart';
import 'theme.dart';
import 'motion.dart';

/// S2 board A ③ on the new device: scan another device's QR (or paste the
/// link), compare six digits, wait for approval. The binding is persisted in
/// the keychain under [localSpace]; the Space's ledger finishes the join the
/// next time it opens (or through `LifeHost.joinSyncedSpace`). Null when the
/// user cancelled.
///
/// Once admitted, the Space is read and every difference asked (11 §10.1):
/// the settings always, the ledger when [hasContent] (this phone has data of
/// its own; [localState] gives its ledger state to compare, a private copy).
/// The decision, empty when nothing differs, is saved as the join plan the
/// ledger joins with.
Future<SpaceSync?> openJoinSpace(
  BuildContext context, {
  required String language,
  required String localSpace,
  required Directory directory,
  bool hasContent = false,
  Future<Map<String, dynamic>?> Function()? localState,
  Future<void> Function()? beforeBind,
}) => Navigator.of(context).push<SpaceSync>(
  novaRoute(
    (_) => _JoinSpacePage(
      language: language,
      localSpace: localSpace,
      directory: directory,
      hasContent: hasContent,
      localState: localState,
      beforeBind: beforeBind,
    ),
  ),
);

/// After the approval: the Space is being read, or could not be; or what
/// this phone brings cannot go in (an emptied Space, too much for one merge).
enum _Stage { reading, unread, empty, tooLarge }

class _JoinSpacePage extends StatefulWidget {
  const _JoinSpacePage({
    required this.language,
    required this.localSpace,
    required this.directory,
    required this.hasContent,
    this.localState,
    this.beforeBind,
  });
  final String language, localSpace;
  final Directory directory;
  final bool hasContent;
  final Future<Map<String, dynamic>?> Function()? localState;

  /// Runs once the other device admitted this one, before the binding is
  /// saved (see [PendingJoin.poll]).
  final Future<void> Function()? beforeBind;
  @override
  State<_JoinSpacePage> createState() => _JoinSpacePageState();
}

class _JoinSpacePageState extends State<_JoinSpacePage> {
  bool busy = false;
  String? error;
  PendingJoin? pending;
  Timer? _poll;

  /// Admitted, not merged yet (11 §10.1): the binding is saved; cancelling
  /// now leaves the Space again.
  SpaceSync? admitted;
  _Stage? stage;
  DateTime? _since;
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _read(String text) async {
    if (busy || pending != null) return;
    final invitation = JoinInvitation.decode(text.trim());
    if (invitation == null) {
      setState(
        () => error = named(
          t('这不是 NearSide 的加入码', 'That isn’t a NearSide join code'),
          assistantNameIn(activeAssistantName, widget.language),
        ),
      );
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    if (widget.hasContent && !await _confirmMerge()) {
      if (mounted) setState(() => busy = false);
      return;
    }
    try {
      final next = await SpaceSync.requestJoin(invitation);
      if (!mounted) return;
      setState(() {
        pending = next;
        busy = false;
        _since = DateTime.now();
      });
      _poll = Timer.periodic(const Duration(seconds: 2), (_) => _check());
    } on HubFailure catch (failure) {
      if (!mounted) return;
      setState(() {
        busy = false;
        error = failure.unreachable
            ? t('连不上，联网后再扫', 'Can’t connect. Scan again when online.')
            : hubWaitText(failure, widget.language) ??
                  (failure.code == 'invalid_invitation'
                      ? t(
                          '这个码已过期，请在那台设备上重新添加',
                          'This code has expired. Add the device again on the other device.',
                        )
                      : t(
                          '没能加入（${failure.code}）',
                          'Couldn’t join (${failure.code})',
                        ));
      });
    } catch (_) {
      // A code that decodes but names no usable hub.
      if (!mounted) return;
      setState(() {
        busy = false;
        error = named(
          t('这不是 NearSide 的加入码', 'That isn’t a NearSide join code'),
          assistantNameIn(activeAssistantName, widget.language),
        );
      });
    }
  }

  bool _checking = false;
  Future<void> _check() async {
    final current = pending;
    if (current == null || _checking) return;
    _checking = true;
    final localSpace = widget.localSpace, directory = widget.directory;
    SpaceSync? sync;
    try {
      sync = await current.poll(
        localSpace: localSpace,
        store: const KeychainBindingStore(),
        directory: directory,
        beforeBind: widget.beforeBind,
      );
    } catch (_) {
      // Offline for a moment (or the room for the binding could not be made
      // yet): the next tick asks again.
      _checking = false;
      return;
    }
    try {
      if (!mounted || pending != current) {
        // Cancelled while the answer was on its way: drop the binding so
        // the Space is not joined behind the user's back.
        if (sync != null) {
          await SpaceSync.unbind(
            localSpace,
            const KeychainBindingStore(),
            directory: directory,
          );
        }
        return;
      }
      if (sync != null) {
        _poll?.cancel();
        admitted = sync;
        // Every join is decided before it is adopted, a fresh Space too:
        // its settings are compared, and the decision (perhaps empty) is
        // what tells a decided join from one never asked (11 §10.1).
        await _settle(sync, current);
      } else if (DateTime.now().difference(_since!) >
          const Duration(minutes: 10)) {
        _poll?.cancel();
        setState(() {
          pending = null;
          error = t('对方没有批准', 'The other device didn’t approve');
        });
      }
    } catch (_) {
      // Unbinding a cancelled join failed: a binding never decided is
      // dropped when the ledger next opens.
    } finally {
      _checking = false;
    }
  }

  /// This phone's synced settings, read once each store is loaded. A fresh
  /// Space has no name for the user yet (the name is kept per Space): only
  /// the assistant and quiet hours, which this phone shares, are compared.
  Future<Map<String, Object?>> _phoneSettings() async {
    final names = UserNameStore.shared, persona = PersonaStore.shared;
    final notice = NoticePrefsStore.shared;
    await Future.wait([
      if (!names.loaded) names.load(),
      if (!persona.loaded) persona.load(),
      if (!notice.loaded) notice.load(),
    ]);
    final phone = PhoneSettingsBinding(names, persona, notice).read();
    if (!widget.hasContent) phone.remove('user_name');
    return phone;
  }

  /// 11 §10.1: before the ledger and the logs join (nothing is overwritten
  /// yet), read the Space once and ask about every difference. A failed read
  /// or save merges nothing: the page waits for a retry or a cancel.
  Future<void> _settle(SpaceSync sync, PendingJoin current) async {
    bool live() => pending == current && admitted == sync;
    if (stage == _Stage.reading) return;
    setState(() => stage = _Stage.reading);
    try {
      // A decision left from an earlier, abandoned join is not this one's.
      await clearJoinPlan(sync.directory);
      final mine = await widget.localState?.call();
      final peeked = await sync.peekLedger().timeout(
        const Duration(seconds: 30),
      );
      final space = await SpaceLogs.peekSettings(
        sync,
      ).timeout(const Duration(seconds: 15));
      final phone = await _phoneSettings();
      if (!mounted || !live()) return;
      final review = joinReview(
        peeked: peeked,
        mine: mine,
        hasContent: widget.hasContent,
        space: space,
        phone: phone,
        language: widget.language,
      );
      if (review == null) {
        // A Space whose content was deleted from the server can take nothing
        // of this phone's: only leaving is left (a retry reads it the same).
        final emptied = !peeked.genesis && mine != null && hasJoinContent(mine);
        setState(() => stage = emptied ? _Stage.empty : _Stage.unread);
        return;
      }
      var choices = const <String, JoinSide>{};
      var items = review.items;
      var changed = false;
      for (;;) {
        if (items.isNotEmpty) {
          final chosen = await chooseJoinConflicts(
            context,
            language: widget.language,
            items: items,
            initial: choices,
            changed: changed,
          );
          if (!mounted || !live()) return;
          if (chosen == null) return await _leave();
          choices = chosen;
        }
        // This phone is read again as the choices go in: what it wrote
        // while they were made is merged or asked about, never lost.
        final decision = await recordJoinDecision(
          sync.directory,
          peeked: peeked,
          readMine: () => widget.localState?.call(),
          choices: choices,
          settings: review.settings,
          hasContent: widget.hasContent,
          language: widget.language,
          device: sync.device,
        );
        if (!mounted || !live()) {
          // Left while saving: the binding is going, the decision with it.
          await clearJoinPlan(sync.directory);
          return;
        }
        switch (decision.outcome) {
          case JoinDecision.saved:
            admitted = null;
            Navigator.pop(context, sync);
            return;
          case JoinDecision.changed:
            items = decision.review!.items;
            changed = true;
          case JoinDecision.emptied:
            setState(() => stage = _Stage.empty);
            return;
          case JoinDecision.tooLarge:
            setState(() => stage = _Stage.tooLarge);
            return;
          case JoinDecision.unread:
            setState(() => stage = _Stage.unread);
            return;
        }
      }
    } catch (_) {
      if (mounted && live()) setState(() => stage = _Stage.unread);
    }
  }

  bool _leaving = false;

  /// Cancelled after the approval: the binding and any decision go, the
  /// Space is not joined. The page closes only once the binding is gone, so
  /// nothing behind it can adopt the binding meanwhile.
  Future<void> _leave() async {
    if (_leaving) return;
    _leaving = true;
    _poll?.cancel();
    final sync = admitted;
    admitted = null;
    pending = null;
    if (sync != null) {
      try {
        await clearJoinPlan(sync.directory);
        await SpaceSync.unbind(
          widget.localSpace,
          const KeychainBindingStore(),
          directory: widget.directory,
        );
      } catch (_) {
        // A binding never decided is dropped when the ledger next opens.
      }
    }
    if (mounted) Navigator.pop(context);
  }

  Future<bool> _confirmMerge() async =>
      await showNovaSheet<bool>(
        context,
        builder: (sheet) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  t('这台设备上已有内容', 'This device already has content'),
                  style: NovaText.heading,
                ),
                const SizedBox(height: 8),
                Text(
                  t(
                    '加入后，你的对话、日记、待办和明确让我记住的事都会带过去，两边不一样的地方会逐处问你留哪边；我自己推断的记忆会在那边重新整理一遍。',
                    'Your chats, diary, to-dos and what you asked me to remember come along, and wherever the two sides differ you choose which to keep; memories I inferred are rebuilt there.',
                  ),
                  style: NovaText.body.copyWith(color: Nova.secondary),
                ),
                const SizedBox(height: 20),
                SizedBox(
                  height: 52,
                  child: FilledButton(
                    key: const ValueKey('join.merge'),
                    onPressed: () => Navigator.pop(sheet, true),
                    child: Text(t('加入', 'Join')),
                  ),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(sheet, false),
                  child: Text(t('取消', 'Cancel')),
                ),
              ],
            ),
          ),
        ),
      ) ==
      true;

  Future<void> _paste() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (text != null && mounted) await _read(text);
  }

  @override
  Widget build(BuildContext context) {
    final current = pending;
    if (current != null) {
      // Back counts as cancel: a late approval must not pop again or keep
      // its binding.
      return PopScope(
        // Admitted: back is a cancel that waits for the binding to go.
        canPop: admitted == null,
        onPopInvokedWithResult: (didPop, result) {
          if (!didPop) {
            unawaited(_leave());
          } else if (result == null) {
            // Not admitted yet: a late approval is dropped by [_check].
            _poll?.cancel();
            pending = null;
          }
        },
        child: switch (stage) {
          _Stage.reading => _reading(),
          _Stage.unread => _unread(current),
          _Stage.empty => _empty(),
          _Stage.tooLarge => JoinTooLargeView(
            language: widget.language,
            onLeave: () => unawaited(_leave()),
          ),
          null => _waiting(current),
        },
      );
    }
    return _scan();
  }

  Widget _center(List<Widget> children) => _joinCenter(children);

  Widget _orb({required bool spinning, required Color color}) =>
      _joinOrb(spinning: spinning, color: color);

  Widget _reading() => _center([
    _orb(spinning: true, color: Nova.accent),
    const SizedBox(height: 18),
    Text(
      t('正在对比两边的内容', 'Comparing both sides'),
      key: const ValueKey('join.reading'),
      style: NovaText.heading,
      textAlign: TextAlign.center,
    ),
    const SizedBox(height: 6),
    Text(
      t('这部手机上的东西还没动', 'Nothing on this phone has changed yet'),
      style: NovaText.body.copyWith(color: Nova.secondary),
      textAlign: TextAlign.center,
    ),
  ]);

  Widget _unread(PendingJoin current) => _center([
    _orb(spinning: false, color: Nova.amber),
    const SizedBox(height: 18),
    Text(
      t('没能读到那边的内容', 'Couldn’t read the other side'),
      key: const ValueKey('join.unread'),
      style: NovaText.heading,
      textAlign: TextAlign.center,
    ),
    const SizedBox(height: 6),
    Text(
      t(
        '已经加入，但还没合并。联网后再试，这部手机上的东西都还在。',
        'Joined, but nothing is merged yet. Try again when online; everything on this phone is still here.',
      ),
      style: NovaText.body.copyWith(color: Nova.secondary),
      textAlign: TextAlign.center,
    ),
    const SizedBox(height: 28),
    SizedBox(
      width: double.infinity,
      height: 52,
      child: FilledButton(
        key: const ValueKey('join.retry'),
        onPressed: () {
          final sync = admitted;
          if (sync != null) unawaited(_settle(sync, current));
        },
        child: Text(t('重试', 'Try again')),
      ),
    ),
    const SizedBox(height: 4),
    TextButton(
      key: const ValueKey('join.leave'),
      onPressed: () => unawaited(_leave()),
      child: Text(t('取消加入', 'Cancel joining')),
    ),
  ]);

  Widget _empty() => JoinEmptiedView(
    language: widget.language,
    onLeave: () => unawaited(_leave()),
  );

  Widget _waiting(PendingJoin current) {
    return NovaPage(
      title: t('在另一台设备上确认', 'Confirm on the other device'),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(24, 24, 24, 24),
          children: [
            Text(
              t(
                '核对那台设备显示的数字和这里一样，然后在那台设备上点「一样，加入」。',
                'Check the other device shows the same number, then tap “Same, let it join” there.',
              ),
              style: NovaText.body.copyWith(color: Nova.secondary),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 32),
            JoinDigits(current.code),
            const SizedBox(height: 24),
            Text(
              t('等待中…', 'Waiting…'),
              style: NovaText.caption,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            TextButton(
              key: const ValueKey('join.cancel'),
              onPressed: () {
                _poll?.cancel();
                setState(() => pending = null);
                Navigator.pop(context);
              },
              child: Text(t('取消', 'Cancel')),
            ),
          ],
        ),
      ),
    );
  }

  Widget _scan() {
    return NovaPage(
      title: t('扫码加入', 'Scan to join'),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          children: [
            Text(
              named(
                t(
                  '在已有 NearSide 的设备上打开 设置 › 设备 › 添加设备，扫那里的二维码。',
                  'On a device that has NearSide, open Settings › Devices › Add device and scan the code.',
                ),
                assistantNameIn(activeAssistantName, widget.language),
              ),
              style: NovaText.body.copyWith(color: Nova.secondary),
            ),
            const SizedBox(height: 16),
            ClipRRect(
              borderRadius: BorderRadius.circular(NovaRadius.panel),
              child: SizedBox(
                height: 300,
                child: busy
                    ? const Center(child: CircularProgressIndicator.adaptive())
                    : MobileScanner(
                        onDetect: (capture) {
                          final value = capture.barcodes.firstOrNull?.rawValue;
                          if (value != null) unawaited(_read(value));
                        },
                      ),
              ),
            ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(error!, style: TextStyle(color: Nova.red)),
              ),
            const SizedBox(height: 12),
            TextButton(
              key: const ValueKey('join.paste'),
              onPressed: busy ? null : () => unawaited(_paste()),
              child: Text(t('粘贴邀请链接', 'Paste invitation link')),
            ),
          ],
        ),
      ),
    );
  }
}

Widget _joinCenter(List<Widget> children) => NovaPage(
  title: '',
  body: SafeArea(
    child: Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(mainAxisSize: MainAxisSize.min, children: children),
      ),
    ),
  ),
);

Widget _joinOrb({required bool spinning, required Color color}) => SizedBox(
  width: 84,
  height: 84,
  child: Stack(
    alignment: Alignment.center,
    children: [
      if (spinning)
        SizedBox(
          width: 84,
          height: 84,
          child: CircularProgressIndicator(
            strokeWidth: 2.5,
            color: Nova.accent,
            backgroundColor: Nova.accent.withValues(alpha: 0.14),
          ),
        ),
      Container(
        width: 64,
        height: 64,
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.13),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Icon(Icons.cloud_outlined, size: 30, color: color),
      ),
    ],
  ),
);

/// 11 §1, §10.1: what this phone brings is more than one merge op can carry:
/// choosing again cannot change that, so the only way on is to cancel.
/// Desktop says the same.
class JoinTooLargeView extends StatelessWidget {
  const JoinTooLargeView({
    super.key,
    required this.language,
    required this.onLeave,
  });
  final String language;
  final VoidCallback onLeave;

  @override
  Widget build(BuildContext context) {
    String t(String zh, String en) => language == 'zh' ? zh : en;
    return _joinCenter([
      _joinOrb(spinning: false, color: Nova.amber),
      const SizedBox(height: 18),
      Text(
        t('要带的内容太多，放不进一次合并', 'Too much to bring over in one merge'),
        key: const ValueKey('join.too_large'),
        style: NovaText.heading,
        textAlign: TextAlign.center,
      ),
      const SizedBox(height: 6),
      Text(
        t(
          '这部手机上的东西都还在，也没有动那边。取消后一切照旧。',
          'Everything on this phone is still here, and nothing changed on the other side. Cancel and everything stays as it was.',
        ),
        style: NovaText.body.copyWith(color: Nova.secondary),
        textAlign: TextAlign.center,
      ),
      const SizedBox(height: 28),
      TextButton(
        key: const ValueKey('join.leave'),
        onPressed: onLeave,
        child: Text(t('取消加入', 'Cancel joining')),
      ),
    ]);
  }
}

/// 11 §10.1: the Space joined has no content on the server (deleted there)
/// while this phone has its own: nothing can be merged, so the only way on
/// is to cancel (a retry would read the same). Desktop says the same.
class JoinEmptiedView extends StatelessWidget {
  const JoinEmptiedView({
    super.key,
    required this.language,
    required this.onLeave,
  });
  final String language;
  final VoidCallback onLeave;

  @override
  Widget build(BuildContext context) {
    String t(String zh, String en) => language == 'zh' ? zh : en;
    return _joinCenter([
      _joinOrb(spinning: false, color: Nova.amber),
      const SizedBox(height: 18),
      Text(
        t(
          '这个 Space 的内容已从服务器删除',
          'This Space’s content was deleted from the server',
        ),
        key: const ValueKey('join.empty'),
        style: NovaText.heading,
        textAlign: TextAlign.center,
      ),
      const SizedBox(height: 6),
      Text(
        t(
          '这部手机上的东西没法并进去。取消后一切照旧；可以新建一个 Space，或在还有内容的设备上重新邀请。',
          'What’s on this phone can’t be merged into it. Cancel and everything stays as it was; you can create a new Space, or be invited again from a device that still has its content.',
        ),
        style: NovaText.body.copyWith(color: Nova.secondary),
        textAlign: TextAlign.center,
      ),
      const SizedBox(height: 28),
      TextButton(
        key: const ValueKey('join.leave'),
        onPressed: onLeave,
        child: Text(t('取消加入', 'Cancel joining')),
      ),
    ]);
  }
}

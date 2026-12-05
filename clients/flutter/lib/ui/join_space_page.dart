import 'dart:async';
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
import 'join_settings.dart';
import 'sync_pages.dart';
import 'theme.dart';

/// S2 board A ③ on the new device: scan another device's QR (or paste the
/// link), compare six digits, wait for approval. The binding is persisted in
/// the keychain under [localSpace]; the Space's ledger finishes the join the
/// next time it opens (or through `LifeHost.joinSyncedSpace`). Null when the
/// user cancelled.
Future<SpaceSync?> openJoinSpace(
  BuildContext context, {
  required String language,
  required String localSpace,
  required Directory directory,
  bool hasContent = false,
}) => Navigator.of(context).push<SpaceSync>(
  MaterialPageRoute(
    builder: (_) => _JoinSpacePage(
      language: language,
      localSpace: localSpace,
      directory: directory,
      hasContent: hasContent,
    ),
  ),
);

class _JoinSpacePage extends StatefulWidget {
  const _JoinSpacePage({
    required this.language,
    required this.localSpace,
    required this.directory,
    required this.hasContent,
  });
  final String language, localSpace;
  final Directory directory;
  final bool hasContent;
  @override
  State<_JoinSpacePage> createState() => _JoinSpacePageState();
}

class _JoinSpacePageState extends State<_JoinSpacePage> {
  bool busy = false;
  String? error;
  PendingJoin? pending;
  Timer? _poll;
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
      setState(() => error = t('这不是诺诺的加入码', 'That isn’t a Nova join code'));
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
            : failure.code == 'invalid_invitation'
            ? t(
                '这个码已过期，请在那台设备上重新添加',
                'This code has expired. Add the device again on the other device.',
              )
            : t('没能加入（${failure.code}）', 'Couldn’t join (${failure.code})');
      });
    } catch (_) {
      // A code that decodes but names no usable hub.
      if (!mounted) return;
      setState(() {
        busy = false;
        error = t('这不是诺诺的加入码', 'That isn’t a Nova join code');
      });
    }
  }

  bool _checking = false;
  Future<void> _check() async {
    final current = pending;
    if (current == null || _checking) return;
    _checking = true;
    final localSpace = widget.localSpace, directory = widget.directory;
    try {
      final sync = await current.poll(
        localSpace: localSpace,
        store: const KeychainBindingStore(),
        directory: directory,
      );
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
        // A fresh Space has no settings of its own: the stores on hand are
        // another Space's, so there is nothing to compare.
        if (widget.hasContent) await _settleSettings(sync, current);
        if (!mounted || pending != current) {
          // Cancelled while the settings were read.
          await SpaceSync.unbind(
            localSpace,
            const KeychainBindingStore(),
            directory: directory,
          );
          return;
        }
        Navigator.pop(context, sync);
      } else if (DateTime.now().difference(_since!) >
          const Duration(minutes: 10)) {
        _poll?.cancel();
        setState(() {
          pending = null;
          error = t('对方没有批准', 'The other device didn’t approve');
        });
      }
    } catch (_) {
      // Offline for a moment: the next tick asks again.
    } finally {
      _checking = false;
    }
  }

  /// Board C ③: before the logs are attached (nothing is overwritten yet),
  /// ask which side's settings to keep when they differ.
  Future<void> _settleSettings(SpaceSync sync, PendingJoin current) async {
    Map<String, Object?> space;
    try {
      space = await SpaceLogs.peekSettings(
        sync,
      ).timeout(const Duration(seconds: 8));
    } catch (_) {
      return; // Unreadable for now: the Space's values win as usual.
    }
    final phone = PhoneSettingsBinding(
      UserNameStore.shared,
      PersonaStore.shared,
      NoticePrefsStore.shared,
    ).read();
    // Cancel pops the page, which stays mounted through its exit animation:
    // no sheet over a page that is going away.
    if (!mounted || pending != current) return;
    final usePhone = await chooseJoinSettings(
      context,
      language: widget.language,
      rows: joinSettingDifferences(space, phone, widget.language),
    );
    if (usePhone && pending == current) {
      SpaceLogs.useThisDeviceSettings(sync.directory);
    }
  }

  Future<bool> _confirmMerge() async =>
      await showModalBottomSheet<bool>(
        context: context,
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
                    '加入后，你的对话、日记、待办和明确让我记住的事都会带过去；我自己推断的记忆会在那边重新整理一遍。',
                    'Your chats, diary, to-dos and what you asked me to remember come along; memories I inferred are rebuilt there.',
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
        onPopInvokedWithResult: (didPop, result) {
          if (didPop && result == null) {
            _poll?.cancel();
            pending = null;
          }
        },
        child: _waiting(current),
      );
    }
    return _scan();
  }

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
              t(
                '在已有诺诺的设备上打开 设置 › 设备 › 添加设备，扫那里的二维码。',
                'On a device that has Nova, open Settings › Devices › Add device and scan the code.',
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

import 'dart:async';

import 'hub_failure_text.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:qr/qr.dart';

import '../sync/device_targets.dart' show shortIds;
import '../sync/hub_client.dart';
import '../sync/member_chain.dart';
import '../sync/space_sync.dart';
import '../sync/sync_crypto.dart';
import 'components.dart';
import 'theme.dart';
import 'motion.dart';
import '../persona/persona.dart'
    show named, assistantNameIn, activeAssistantName;

// S2 boards A ② ③ and B ①: the recovery code, adding a device and the
// shared pieces of the join flow.

String _t(String language, String zh, String en) => language == 'zh' ? zh : en;

/// A QR code drawn from [data], dark modules on white in either theme.
class QrView extends StatelessWidget {
  const QrView(this.data, {super.key, this.size = 220});
  final String data;
  final double size;
  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(NovaRadius.panel),
    ),
    child: CustomPaint(
      painter: _QrPainter(QrImage(QrCode(payload: QrPayload.fromString(data)))),
    ),
  );
}

class _QrPainter extends CustomPainter {
  _QrPainter(this.image);
  final QrImage image;
  @override
  void paint(Canvas canvas, Size size) {
    final n = image.moduleCount, cell = size.width / n;
    final paint = Paint()..color = Colors.black;
    for (var r = 0; r < n; r++) {
      for (var c = 0; c < n; c++) {
        if (image.isDark(r, c)) {
          canvas.drawRect(
            Rect.fromLTWH(c * cell, r * cell, cell + .5, cell + .5),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter old) => old.image != image;
}

/// The six digits, split in two for reading aloud.
class JoinDigits extends StatelessWidget {
  const JoinDigits(this.code, {super.key});
  final String code;
  @override
  Widget build(BuildContext context) => Text(
    '${code.substring(0, 3)} ${code.substring(3)}',
    textAlign: TextAlign.center,
    style: TextStyle(
      color: Nova.text,
      fontSize: 40,
      fontWeight: FontWeight.w700,
      letterSpacing: 4,
      fontFeatures: const [FontFeature.tabularFigures()],
    ),
  );
}

Widget _primary(String label, VoidCallback? onPressed, {Key? key}) => SizedBox(
  height: 52,
  width: double.infinity,
  child: FilledButton(
    key: key,
    style: FilledButton.styleFrom(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
    onPressed: onPressed,
    child: Text(label),
  ),
);

/// Board official-hub-1205 A⑤: opened from the recovery card on the devices
/// page. Resolves true once the user says it is saved; going back keeps the
/// card.
Future<bool> showRecoveryCode(
  BuildContext context, {
  required String code,
  required String language,
}) async =>
    await Navigator.of(context).push<bool>(
      novaRoute((_) => _RecoveryCodePage(code: code, language: language)),
    ) ==
    true;

class _RecoveryCodePage extends StatelessWidget {
  const _RecoveryCodePage({required this.code, required this.language});
  final String code, language;
  String t(String zh, String en) => _t(language, zh, en);

  @override
  Widget build(BuildContext context) {
    final groups = formatRecoveryCode(code).split('-');
    return NovaPage(
      title: t('恢复码', 'Recovery code'),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
          children: [
            Text(
              t(
                '所有设备都丢了时，用它找回这个空间里的一切。存进密码管理器，或写在纸上；保存后这台设备不再留底。',
                'If every device is lost, this brings back everything in this Space. Keep it in a password manager or on paper; once saved, this device keeps no copy.',
              ),
              style: NovaText.body.copyWith(color: Nova.secondary),
            ),
            const SizedBox(height: 24),
            Container(
              padding: const EdgeInsets.symmetric(vertical: 18),
              decoration: BoxDecoration(
                color: Nova.sheetCell,
                borderRadius: BorderRadius.circular(NovaRadius.panel),
              ),
              child: Column(
                children: [
                  for (var i = 0; i < groups.length; i += 2)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: SelectableText(
                        groups.skip(i).take(2).join('  '),
                        key: i == 0 ? const ValueKey('recovery.code') : null,
                        style: TextStyle(
                          color: Nova.text,
                          fontSize: 24,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 3,
                          fontFamily: 'Menlo',
                          fontFamilyFallback: const ['Courier', 'monospace'],
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Align(
              child: TextButton(
                onPressed: () =>
                    Clipboard.setData(ClipboardData(text: groups.join(' '))),
                child: Text(t('复制', 'Copy')),
              ),
            ),
            const SizedBox(height: 24),
            _primary(
              t('已保存', 'Saved'),
              () => Navigator.pop(context, true),
              key: const ValueKey('recovery.saved'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Board official-hub-1205 A④: at the top of the devices page until the
/// recovery code is saved. Nothing dismisses it but saving.
class RecoveryCard extends StatelessWidget {
  const RecoveryCard({super.key, required this.language, required this.onOpen});
  final String language;
  final VoidCallback onOpen;
  @override
  Widget build(BuildContext context) => NovaSection(
    children: [
      NovaTile(
        key: const ValueKey('devices.recovery'),
        leading: const NovaIconTile(LucideIcons.keyRound),
        title: _t(language, '保存恢复码', 'Save your recovery code'),
        subtitle: Text(
          _t(
            language,
            '所有设备都丢了时，用它找回这个空间。',
            'If every device is lost, this brings the Space back.',
          ),
        ),
        trailing: const CupertinoListTileChevron(),
        onTap: onOpen,
      ),
    ],
  );
}

/// The one line under every invitation (board official-hub-1205 A②).
Widget encryptedFootnote(String language) => Row(
  mainAxisAlignment: MainAxisAlignment.center,
  children: [
    Icon(LucideIcons.lock, size: 13, color: Nova.tertiary),
    const SizedBox(width: 6),
    Flexible(
      child: Text(
        _t(
          language,
          '内容在设备上加密，服务器读不到',
          'Encrypted on your devices. The server can’t read it.',
        ),
        style: NovaText.caption,
      ),
    ),
  ],
);

/// Board A ③a and ③c on a device already in the Space: show the QR, then
/// compare digits with the device that scanned it and admit it.
class AddDevicePage extends StatefulWidget {
  const AddDevicePage({super.key, required this.sync, required this.language});
  final SpaceSync sync;
  final String language;
  @override
  State<AddDevicePage> createState() => _AddDevicePageState();
}

class _AddDevicePageState extends State<AddDevicePage> {
  JoinInvitation? invitation;
  String? error;
  Timer? _poll;
  bool _asking = false;
  final _seen = <String>{};
  String t(String zh, String en) => _t(widget.language, zh, en);

  @override
  void initState() {
    super.initState();
    unawaited(_invite());
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _invite() async {
    setState(() {
      error = null;
      invitation = null;
    });
    try {
      final next = await widget.sync.invite();
      if (!mounted) return;
      setState(() => invitation = next);
      _poll?.cancel();
      _poll = Timer.periodic(const Duration(seconds: 2), (_) => _check());
    } on HubFailure catch (failure) {
      if (!mounted) return;
      setState(
        () => error = failure.unreachable
            ? t(
                '无法连接同步服务器，请联网后重试',
                'Can’t reach the sync server. Try again when online.',
              )
            : hubWaitText(failure, widget.language) ??
                  t(
                    '现在不能添加设备（$failure）',
                    'Can’t add a device right now ($failure)',
                  ),
      );
    }
  }

  Future<void> _check() async {
    final current = invitation;
    if (_asking || current == null || !mounted) return;
    _asking = true;
    try {
      await _checkRequests(current);
    } finally {
      _asking = false;
    }
  }

  Future<void> _checkRequests(JoinInvitation current) async {
    final List<Json> requests;
    try {
      requests = await widget.sync.joinRequests();
    } catch (_) {
      return;
    }
    for (final request in requests) {
      // Requests carry no invitation id: a request made with another
      // invitation shows different digits and is turned down.
      final device = request['device'] as String;
      if (!_seen.add(device) || !mounted) continue;
      final code = joinCode(
        current.secret,
        Map<String, dynamic>.from(request['signingPublicKey'] as Map),
        Map<String, dynamic>.from(request['encryptionPublicKey'] as Map),
      );
      final same = await _confirm(code);
      if (!mounted) return;
      if (same == true) {
        try {
          await widget.sync.admit(request);
          if (mounted) Navigator.pop(context, true);
        } catch (_) {
          // Offered again on the next tick.
          _seen.remove(device);
          if (mounted) {
            setState(
              () =>
                  error = t('加入没有完成，请重试', 'Joining didn’t finish. Try again.'),
            );
          }
        }
      } else {
        // Possibly someone else's scan: this invitation is spent.
        _poll?.cancel();
        setState(() {
          invitation = null;
          error = t(
            '可能扫到了别人的码，请重新添加',
            'Someone else may have scanned it. Add the device again.',
          );
        });
      }
      return;
    }
  }

  Future<bool?> _confirm(String code) => showNovaSheet<bool>(
    context,
    isDismissible: false,
    enableDrag: false,
    builder: (sheet) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 24, 20, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              t('有设备请求加入', 'A device wants to join'),
              style: NovaText.heading,
            ),
            const SizedBox(height: 8),
            Text(
              t('两台设备上显示的数字一样吗？', 'Do both devices show the same number?'),
              style: NovaText.body.copyWith(color: Nova.secondary),
            ),
            const SizedBox(height: 16),
            JoinDigits(code),
            const SizedBox(height: 20),
            _primary(
              t('一样，加入', 'Same, let it join'),
              () => Navigator.pop(sheet, true),
              key: const ValueKey('join.approve'),
            ),
            TextButton(
              key: const ValueKey('join.reject'),
              onPressed: () => Navigator.pop(sheet, false),
              child: Text(t('不一样', 'Different')),
            ),
          ],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final current = invitation;
    return NovaPage(
      title: t('添加设备', 'Add device'),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
          children: [
            Text(
              named(
                t('用另一台设备上的 NearSide 扫码', 'Scan with NearSide on the other device'),
                assistantNameIn(activeAssistantName, widget.language),
              ),
              style: NovaText.body.copyWith(color: Nova.secondary),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            Center(
              child: current == null
                  ? SizedBox(
                      height: 220,
                      child: Center(
                        child: error == null
                            ? const CircularProgressIndicator.adaptive()
                            : TextButton(
                                onPressed: _invite,
                                child: Text(t('重新生成', 'Try again')),
                              ),
                      ),
                    )
                  : QrView(current.encode()),
            ),
            const SizedBox(height: 12),
            if (current != null) ...[
              Text(
                t('10 分钟内有效', 'Valid for 10 minutes'),
                style: NovaText.caption,
                textAlign: TextAlign.center,
              ),
              TextButton(
                onPressed: () =>
                    Clipboard.setData(ClipboardData(text: current.encode())),
                child: Text(t('复制邀请链接', 'Copy invitation link')),
              ),
              const SizedBox(height: 16),
              encryptedFootnote(widget.language),
            ],
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  error!,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Nova.red),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// A device's display name, or a short id until device names arrive with the
/// settings log (S6).
String deviceLabel(SpaceSync sync, String device, String language) =>
    memberLabel(
      self: sync.device,
      device: device,
      members: sync.chain.members.keys,
      names: sync.deviceNames,
      language: language,
    );

/// [deviceLabel] on plain values. Two other members with one name ("iPhone")
/// each get a short id after it, as "@" and the pickers show them
/// (device_targets.dart).
String memberLabel({
  required String self,
  required String device,
  required Iterable<String> members,
  required Map<String, String> names,
  required String language,
}) {
  if (device == self) return _t(language, '本机', 'This device');
  String short(String d) =>
      (d.length > 4 ? d.substring(0, 4) : d).toUpperCase();
  String given(String d) {
    final name = names[d] ?? '';
    return name.isEmpty ? '${_t(language, '设备', 'Device')} ${short(d)}' : name;
  }

  final name = given(device);
  final group = {
    device,
    for (final d in members)
      if (d != self && given(d).toLowerCase() == name.toLowerCase()) d,
  }.toList();
  return group.length > 1 ? '$name (${shortIds(group)[device]})' : name;
}

/// When [member] joined, from its chain record.
DateTime? joinedAt(MemberChain chain, String member) {
  for (final jws in chain.records) {
    final (record, _) = MemberChain.decode(jws);
    final d = record['device'];
    if (d is Map && d['device'] == member && record['at'] is int) {
      return DateTime.fromMillisecondsSinceEpoch(record['at'] as int);
    }
  }
  return null;
}

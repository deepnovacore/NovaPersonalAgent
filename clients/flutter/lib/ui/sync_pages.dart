import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr/qr.dart';

import '../sync/hub_client.dart';
import '../sync/member_chain.dart';
import '../sync/space_sync.dart';
import '../sync/sync_crypto.dart';
import 'components.dart';
import 'theme.dart';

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

/// Board A ②: shown once, right after a Space starts syncing. Resolves when
/// the user saved or skipped it; the code is not kept anywhere.
Future<void> showRecoveryCode(
  BuildContext context, {
  required String code,
  required String language,
}) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    fullscreenDialog: true,
    builder: (_) => _RecoveryCodePage(code: code, language: language),
  ),
);

class _RecoveryCodePage extends StatelessWidget {
  const _RecoveryCodePage({required this.code, required this.language});
  final String code, language;
  String t(String zh, String en) => _t(language, zh, en);

  Future<void> _skip(BuildContext context) async {
    final skip = await showModalBottomSheet<bool>(
      context: context,
      builder: (sheet) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                t('跳过后不能再查看', 'You can’t view it again'),
                style: NovaText.heading,
              ),
              const SizedBox(height: 8),
              Text(
                t(
                  '以后只要还有一台设备在，就不受影响；所有设备都丢了，就找不回了。',
                  'Fine while any device remains; if every device is lost, the Space can’t be recovered.',
                ),
                style: NovaText.body.copyWith(color: Nova.secondary),
              ),
              const SizedBox(height: 20),
              _primary(
                t('回去保存', 'Go back and save'),
                () => Navigator.pop(sheet, false),
              ),
              TextButton(
                key: const ValueKey('recovery.skip.confirm'),
                onPressed: () => Navigator.pop(sheet, true),
                child: Text(
                  t('仍然跳过', 'Skip anyway'),
                  style: TextStyle(color: Nova.red),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (skip == true && context.mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final groups = formatRecoveryCode(code).split('-');
    return PopScope(
      canPop: false,
      child: NovaPage(
        title: '',
        leading: const SizedBox.shrink(),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
            children: [
              Text(
                t('保存恢复码', 'Save your recovery code'),
                style: NovaText.title,
              ),
              const SizedBox(height: 8),
              Text(
                t(
                  '所有设备都丢了时，用它找回这个空间里的一切。只显示这一次，这台设备不会留底。',
                  'If every device is lost, this brings back everything in this Space. It is shown only once and not kept on this device.',
                ),
                style: NovaText.body.copyWith(color: Nova.secondary),
              ),
              const SizedBox(height: 4),
              Text(
                t(
                  '可以存进密码管理器，或写在纸上。',
                  'Keep it in a password manager or on paper.',
                ),
                style: NovaText.caption,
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
                t('我已保存', 'I saved it'),
                () => Navigator.pop(context),
                key: const ValueKey('recovery.saved'),
              ),
              TextButton(
                key: const ValueKey('recovery.skip'),
                onPressed: () => _skip(context),
                child: Text(
                  t('跳过', 'Skip'),
                  style: TextStyle(color: Nova.secondary),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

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
                '连不上同步服务器，联网后再试',
                'Can’t reach the sync server. Try again when online.',
              )
            : t(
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

  Future<bool?> _confirm(String code) => showModalBottomSheet<bool>(
    context: context,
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
              t(
                '在新设备上打开诺诺，点「扫码加入」扫这个码。',
                'Open Nova on the new device, tap “Scan to join” and scan this code.',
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

/// A device's display name until device names arrive with the settings log
/// (S6).
String deviceLabel(SpaceSync sync, String device, String language) =>
    device == sync.device
    ? _t(language, '这台设备', 'This device')
    : sync.deviceNames[device] ??
          '${_t(language, '设备', 'Device')} ${device.substring(0, 4).toUpperCase()}';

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

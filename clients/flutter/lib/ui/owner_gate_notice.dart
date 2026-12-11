import 'dart:async';

import 'package:flutter/material.dart';

import '../context/owner_gate.dart';
import '../sync/derived_log.dart' show DerivedResults;
import 'theme.dart';

/// D14: the one line a device that does not own background work shows on the
/// Timeline and profile pages. It scrolls with the list and never interrupts.
/// Paused, it names the owner and offers to update here too; once on, it
/// turns quiet, says the cost in one line, and offers to pause again. Once
/// the owner's results reached this device ([derived]), it says when the
/// owner last updated them instead of promising a wait.
class OwnerGateNotice extends StatelessWidget {
  const OwnerGateNotice({
    super.key,
    required this.gate,
    this.derived,
    this.language = 'zh',
    this.padding = const EdgeInsets.only(bottom: 14),
  });

  static const actionKey = ValueKey('owner-gate-notice.action');

  final OwnerGate gate;
  final DerivedResults? derived;
  final String language;
  final EdgeInsetsGeometry padding;

  String _t(String zh, String en) => language == 'zh' ? zh : en;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([gate, ?derived]),
    builder: (context, _) {
      if (!gate.noticeShown) return const SizedBox.shrink();
      final on = gate.runHere;
      final name = gate.ownerName();
      final owner = gate.ownerDevice();
      final at = owner == null ? null : derived?.updatedAt(owner)?.toLocal();
      String two(int n) => n.toString().padLeft(2, '0');
      final clock = at == null ? null : '${two(at.hour)}:${two(at.minute)}';
      final title = on
          ? _t('本机也在更新', 'This device is updating too')
          : clock != null
          ? name == null
                ? _t('由另一台设备更新 · $clock', 'Updated by another device · $clock')
                : _t('由 $name 更新 · $clock', 'Updated by $name · $clock')
          : name == null
          ? _t('由另一台设备负责更新', 'Another device keeps this updated')
          : _t('由 $name 负责更新', '$name keeps this updated');
      final detail = on
          ? _t('两台设备会各自调用模型', 'Both devices call the model separately')
          : _t('本机已暂停', 'Paused on this device');
      return Padding(
        padding: padding,
        child: Container(
          key: ValueKey(
            on ? 'owner-gate-notice.on' : 'owner-gate-notice.paused',
          ),
          padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
          decoration: BoxDecoration(
            color: on ? Nova.inset : Nova.cell,
            borderRadius: BorderRadius.circular(NovaRadius.panel),
          ),
          child: Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: on ? Nova.tertiary : Nova.star,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: NovaText.caption.copyWith(color: Nova.text),
                    ),
                    Text(
                      detail,
                      style: NovaText.caption.copyWith(
                        color: Nova.tertiary,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              TextButton(
                key: actionKey,
                onPressed: () => unawaited(gate.setRunHere(!on)),
                child: Text(
                  on
                      ? _t('改回暂停', 'Pause here')
                      : _t('在本机也更新', 'Update here too'),
                  style: TextStyle(
                    color: Nova.accent,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

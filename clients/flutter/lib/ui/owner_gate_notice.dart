import 'dart:async';

import 'package:flutter/material.dart';

import '../context/owner_gate.dart';
import 'theme.dart';

/// D14: the one line a device that does not own background work shows on the
/// Timeline and profile pages. It scrolls with the list and never interrupts.
/// Paused, it names the owner and offers to update here too; once on, it
/// turns quiet, says the cost in one line, and offers to pause again.
class OwnerGateNotice extends StatelessWidget {
  const OwnerGateNotice({
    super.key,
    required this.gate,
    this.language = 'zh',
    this.padding = const EdgeInsets.only(bottom: 14),
  });

  static const actionKey = ValueKey('owner-gate-notice.action');

  final OwnerGate gate;
  final String language;
  final EdgeInsetsGeometry padding;

  String _t(String zh, String en) => language == 'zh' ? zh : en;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: gate,
    builder: (context, _) {
      if (!gate.noticeShown) return const SizedBox.shrink();
      final on = gate.runHere;
      final name = gate.ownerName();
      final title = on
          ? _t('本机也在更新', 'This device is updating too')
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

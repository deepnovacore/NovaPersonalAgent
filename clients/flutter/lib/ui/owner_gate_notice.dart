import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../context/owner_gate.dart';
import '../sync/derived_log.dart' show DerivedResults;
import 'nova_menu.dart';
import 'theme.dart';

/// D14: on a device that does not own background work, a small ⓘ in the
/// profile's bar (board 1211-A ②) instead of a banner over the list. Paused
/// here, it wears an amber dot. A tap opens a pull-down naming the owner and,
/// once its results reached this device ([derived]), when it last updated
/// them; its one row updates here too, or pauses again. The owner sees
/// nothing.
class OwnerGateInfo extends StatelessWidget {
  const OwnerGateInfo({
    super.key,
    required this.gate,
    this.derived,
    this.language = 'zh',
  });

  static const infoKey = ValueKey('owner-gate.info');
  static const dotKey = ValueKey('owner-gate.dot');
  static const actionKey = ValueKey('owner-gate:toggle');

  final OwnerGate gate;
  final DerivedResults? derived;
  final String language;

  String _t(String zh, String en) => language == 'zh' ? zh : en;

  /// Who keeps the profile updated, and when it last did.
  String _title() {
    final name = gate.ownerName();
    final owner = gate.ownerDevice();
    final at = owner == null ? null : derived?.updatedAt(owner)?.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    final clock = at == null ? null : '${two(at.hour)}:${two(at.minute)}';
    if (gate.runHere) {
      return _t('本机也在更新', 'This device is updating too');
    }
    if (clock != null) {
      return name == null
          ? _t('由另一台设备更新 · $clock', 'Updated by another device · $clock')
          : _t('由 $name 更新 · $clock', 'Updated by $name · $clock');
    }
    return name == null
        ? _t('由另一台设备负责更新', 'Another device keeps this updated')
        : _t('由 $name 负责更新', '$name keeps this updated');
  }

  Future<void> _open(BuildContext anchor) async {
    final on = gate.runHere;
    final choice = await showNovaMenu<String>(
      anchor,
      alignEnd: true,
      keyPrefix: 'owner-gate',
      width: 268,
      title: _title(),
      footer: on
          ? _t('两台设备会各自调用模型', 'Both devices call the model separately')
          : _t(
              '本机已暂停，省得两台设备各调一次模型',
              'Paused on this device, so the model is not called twice',
            ),
      items: [
        NovaMenuItem(
          value: 'toggle',
          title: on
              ? _t('改回暂停', 'Pause here')
              : _t('在本机也更新', 'Update here too'),
          icon: on ? LucideIcons.pause : LucideIcons.refreshCw,
        ),
      ],
    );
    if (choice == 'toggle') unawaited(gate.setRunHere(!on));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([gate, ?derived]),
    builder: (context, _) {
      if (!gate.noticeShown) return const SizedBox.shrink();
      final paused = !gate.runHere;
      final label = paused
          ? '${_title()}${_t('，本机已暂停', ', paused here')}'
          : _title();
      return Builder(
        builder: (anchor) => Tooltip(
          message: label,
          child: Semantics(
            button: true,
            label: label,
            child: InkResponse(
              key: infoKey,
              radius: 20,
              onTap: () => unawaited(_open(anchor)),
              // A 44×44 hit area; the icon itself stays 19.
              child: SizedBox(
                width: 44,
                height: 44,
                child: ExcludeSemantics(
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Icon(LucideIcons.info, size: 19, color: Nova.secondary),
                      if (paused)
                        Positioned(
                          top: 11,
                          right: 11,
                          child: Container(
                            key: dotKey,
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: Nova.star,
                              shape: BoxShape.circle,
                              border: Border.all(color: Nova.page, width: 1.5),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

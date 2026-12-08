import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../sync/device_targets.dart';
import 'device_menu.dart';
import 'device_picker_sheet.dart' show deviceIcon;
import 'glass.dart';
import 'motion.dart';
import 'theme.dart';

/// Board cross-device-1206 ②A/B: the Tasks tab's device filter, top left. A
/// pull-down of 全部设备 / 本机 / each other device; the pill names the one
/// chosen. [value] is null for all, `''` for this device, else a device id.
class TaskDeviceFilter extends StatelessWidget {
  const TaskDeviceFilter({
    super.key,
    required this.devices,
    required this.value,
    required this.onChanged,
    this.language = 'zh',
  });
  final List<SpaceDevice> devices;
  final String? value;
  final ValueChanged<String?> onChanged;
  final String language;

  String t(String zh, String en) => language == 'zh' ? zh : en;

  String _label(String? v) => switch (v) {
    null => t('全部设备', 'All devices'),
    '' => t('本机', 'This device'),
    final id =>
      devices.where((d) => d.device == id).firstOrNull?.name ??
          t('全部设备', 'All devices'),
  };

  IconData _icon(String? v) => switch (v) {
    null => LucideIcons.layers,
    '' => deviceIcon(thisDeviceKind),
    final id => deviceIcon(
      devices.where((d) => d.device == id).firstOrNull?.kind ?? 'desktop',
    ),
  };

  @override
  Widget build(BuildContext context) {
    final here = devices.where((d) => d.here).firstOrNull;
    final items = [
      DeviceMenuItem(
        value: '*',
        icon: LucideIcons.layers,
        title: t('全部设备', 'All devices'),
        divider: true,
      ),
      DeviceMenuItem(
        value: '',
        icon: deviceIcon(here?.kind ?? thisDeviceKind),
        title: t('本机', 'This device'),
      ),
      for (final d in devices)
        if (!d.here) deviceMenuItem(d, language),
    ];
    // The pill names what is shown: the chosen device's own icon and name.
    final pill = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(_icon(value), size: 16, color: Nova.text),
          const SizedBox(width: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 120),
            child: Text(
              value == null ? t('全部', 'All') : _label(value),
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: Nova.text,
              ),
            ),
          ),
          const SizedBox(width: 4),
          Icon(LucideIcons.chevronDown, size: 14, color: Nova.secondary),
        ],
      ),
    );
    Future<void> open(BuildContext anchor) async {
      final picked = await showDeviceMenu(
        anchor,
        items: items,
        current: value ?? '*',
        keyPrefix: 'tasks.device-filter',
      );
      if (picked != null && picked != (value ?? '*')) {
        onChanged(picked == '*' ? null : picked);
      }
    }

    return Builder(
      builder: (anchor) => Semantics(
        button: true,
        label: t('按设备筛选：', 'Filter by device: ') + _label(value),
        excludeSemantics: true,
        onTap: () => unawaited(open(anchor)),
        child: NovaPressScale(
          scale: 1.04,
          child: GestureDetector(
            key: const ValueKey('tasks.device-filter'),
            behavior: HitTestBehavior.opaque,
            onTap: () => unawaited(open(anchor)),
            child: SizedBox(
              height: 44,
              child: NovaGlass(
                radius: 22,
                fallback: BoxDecoration(
                  color: Nova.cell,
                  borderRadius: BorderRadius.circular(22),
                ),
                child: Center(widthFactor: 1, child: pill),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

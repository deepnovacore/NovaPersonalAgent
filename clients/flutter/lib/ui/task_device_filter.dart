import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../sync/device_targets.dart';
import 'glass.dart';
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

  @override
  Widget build(BuildContext context) {
    final options = <String?>[
      null,
      '',
      for (final d in devices)
        if (!d.here) d.device,
    ];
    final pill = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(LucideIcons.listFilter, size: 16, color: Nova.text),
          const SizedBox(width: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 120),
            child: Text(
              _label(value),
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
    return PopupMenuButton<String>(
      key: const ValueKey('tasks.device-filter'),
      tooltip: t('按设备筛选', 'Filter by device'),
      position: PopupMenuPosition.under,
      color: Nova.dark ? Nova.cell : Nova.page,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      // PopupMenuButton cannot carry null: '*' stands for all.
      onSelected: (v) => onChanged(v == '*' ? null : v),
      itemBuilder: (context) => [
        for (final o in options)
          PopupMenuItem<String>(
            key: ValueKey('tasks.device-filter:${o ?? '*'}'),
            value: o ?? '*',
            child: Row(
              children: [
                SizedBox(
                  width: 24,
                  child: o == value
                      ? Icon(LucideIcons.check, size: 16, color: Nova.text)
                      : null,
                ),
                Flexible(child: Text(_label(o))),
              ],
            ),
          ),
      ],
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
    );
  }
}

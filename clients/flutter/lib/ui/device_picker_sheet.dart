import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../sync/device_targets.dart';
import 'components.dart';
import 'motion.dart';
import 'theme.dart';

// Board cross-device-1206: one sheet for "which device", whatever it picks
// for (memory extraction, schedules, a new task). Unavailable devices stay
// listed, greyed, with why.

String _t(String language, String zh, String en) => language == 'zh' ? zh : en;

/// How [d] is doing, in words (never by colour alone): 本机 / 在线 /
/// 2 小时前在线 / 还没上线过.
String devicePresence(SpaceDevice d, String language, {DateTime? now}) {
  if (d.here) return _t(language, '本机', 'This device');
  if (deviceOnline(d, now: now)) return _t(language, '在线', 'Online');
  final seen = d.seen;
  if (seen == null) return _t(language, '还没上线过', 'Not seen yet');
  final ago = relativeTime(seen.toIso8601String(), language, now: now);
  return language == 'zh' ? '$ago在线' : 'Seen $ago';
}

IconData deviceIcon(String kind) =>
    kind == 'phone' ? LucideIcons.smartphone : LucideIcons.laptop;

/// A small dot beside the presence words: filled when online, hollow when
/// not.
class PresenceText extends StatelessWidget {
  const PresenceText(
    this.device, {
    super.key,
    required this.language,
    this.extra,
  });
  final SpaceDevice device;
  final String language;

  /// Said after the presence, e.g. 「上线后开始」.
  final String? extra;

  @override
  Widget build(BuildContext context) {
    final online = deviceOnline(device);
    final words = [devicePresence(device, language), ?extra].join(' · ');
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!device.here) ...[
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: online ? Nova.ok : null,
              border: online
                  ? null
                  : Border.all(color: Nova.tertiary, width: 1.4),
            ),
          ),
          const SizedBox(width: 5),
        ],
        Flexible(child: Text(words, overflow: TextOverflow.ellipsis)),
      ],
    );
  }
}

/// One row of [pickDeviceSheet]: [value] is returned when chosen; a row with
/// a [disabled] reason is shown greyed and cannot be chosen.
typedef DeviceOption = ({
  String value,
  String title,
  Widget? subtitle,
  String? disabled,
});

/// The option for "Automatic", saying who that is now.
DeviceOption automaticOption(String language, String? nowName) => (
  value: 'auto',
  title: _t(language, '自动', 'Automatic'),
  subtitle: Text(
    nowName == null
        ? _t(language, '优先常开的电脑', 'Prefers an always-on computer')
        : _t(language, '现在是 $nowName', 'Now $nowName'),
  ),
  disabled: null,
);

/// The option for [d], with its presence.
DeviceOption deviceOption(
  SpaceDevice d,
  String language, {
  String? disabled,
  String? extra,
  String? title,
}) => (
  value: d.device,
  title: title ?? d.name,
  subtitle: disabled != null
      ? Text(disabled)
      : PresenceText(d, language: language, extra: extra),
  disabled: disabled,
);

/// Asks which device; null when dismissed or the current one was kept.
Future<String?> pickDeviceSheet(
  BuildContext context, {
  required String title,
  required List<DeviceOption> options,
  required String current,
  String? footer,
  String keyPrefix = 'device',
}) async {
  final prefix = keyPrefix;
  final picked = await showNovaSheet<String>(
    context,
    useSafeArea: true,
    backgroundColor: Nova.sheet,
    // Many devices or large text scroll; the home indicator stays clear.
    builder: (sheet) => SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(top: 16, bottom: 8),
        child: NovaSection(
          header: title,
          footer: footer,
          surface: Nova.sheetCell,
          children: [
            for (final o in options)
              NovaTile(
                key: ValueKey('$prefix:${o.value}'),
                surface: Nova.sheetCell,
                title: o.title,
                muted: o.disabled != null,
                subtitle: o.subtitle == null
                    ? null
                    : DefaultTextStyle.merge(
                        style: TextStyle(
                          color: o.disabled != null ? Nova.tertiary : null,
                        ),
                        child: o.subtitle!,
                      ),
                trailing: o.value == current
                    ? Icon(Icons.check, size: 18, color: Nova.accent)
                    : null,
                onTap: o.disabled != null
                    ? null
                    : () => Navigator.pop(sheet, o.value),
              ),
          ],
        ),
      ),
    ),
  );
  return picked == null || picked == current ? null : picked;
}

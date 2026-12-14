import '../ui/motion.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'components.dart';
import 'theme.dart';

List<(String, String, IconData)> conversationSettingsRows(String language) => [
  (
    'model_services',
    language == 'zh' ? '模型服务' : 'Model services',
    LucideIcons.server,
  ),
  ('devices', language == 'zh' ? '设备' : 'Devices', LucideIcons.monitor),
  (
    'pet_avatar',
    language == 'zh' ? '头像' : 'Avatar',
    LucideIcons.circleUserRound,
  ),
];

/// The phone-control entry; Android only, and only where a phone bridge is
/// available. iOS has no counterpart.
List<(String, String, IconData)> phoneControlSettingsRows(
  String language, {
  bool available = true,
}) => available
    ? [
        (
          'phone_control',
          language == 'zh' ? '手机操作' : 'Phone control',
          LucideIcons.hand,
        ),
      ]
    : const [];

Future<String?> showSettingsSheet(
  BuildContext context, {
  required String language,
  required WidgetBuilder builder,
}) => showNovaSheet<String>(
  context,
  isScrollControlled: true,
  useSafeArea: true,
  clipBehavior: Clip.antiAlias,
  builder: (context) => FractionallySizedBox(
    heightFactor: .9,
    child: Scaffold(
      backgroundColor: Nova.sheet,
      appBar: AppBar(
        centerTitle: true,
        automaticallyImplyLeading: false,
        title: Text(
          language == 'zh' ? '设置' : 'Settings',
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(language == 'zh' ? '完成' : 'Done'),
          ),
        ],
      ),
      body: builder(context),
    ),
  ),
);

class SettingsGroup extends StatelessWidget {
  const SettingsGroup({
    super.key,
    required this.title,
    required this.rows,
    this.subtitles = const {},
    this.details = const {},
    this.attention = const {},
    this.selected,
    this.onSelected,
    this.disabled = const {},
    this.destructive = const {},
    this.hue,
    this.raised,
    this.footer,
    this.onTitleHold,
  });

  /// See [NovaSection.onHeaderHold].
  final VoidCallback? onTitleHold;

  /// A line under the group.
  final String? footer;

  /// Rows that lose something: a red title and no chevron.
  final Set<String> destructive;
  final String? title;

  /// The group's [NovaHue], tinting every row's icon; null keeps them ink.
  final Color? hue;

  /// See [NovaSection.raised].
  final bool? raised;
  final List<(String, String, IconData)> rows;
  final Map<String, String> subtitles;

  /// Rows whose subtitle asks for a look: an amber dot and amber text.
  final Set<String> attention;

  /// Short state shown after a row's label on the same line.
  final Map<String, String> details;
  final String? selected;
  final ValueChanged<String>? onSelected;
  final Set<String> disabled;
  @override
  Widget build(BuildContext context) => NovaSection(
    header: title,
    onHeaderHold: onTitleHold,
    footer: footer,
    surface: Nova.sheetCell,
    raised: raised,
    children: [
      for (final row in rows)
        NovaTile(
          surface: Nova.sheetCell,
          leading: NovaIconTile(
            row.$3,
            color: destructive.contains(row.$1) ? Nova.red : hue,
          ),
          destructive: destructive.contains(row.$1),
          title: row.$2,
          titleDetail: details[row.$1],
          muted: disabled.contains(row.$1),
          subtitle: switch (subtitles[row.$1]) {
            null => null,
            final text when attention.contains(row.$1) => Row(
              children: [
                Container(
                  width: 6,
                  height: 6,
                  margin: const EdgeInsets.only(right: 6),
                  decoration: BoxDecoration(
                    color: Nova.amber,
                    shape: BoxShape.circle,
                  ),
                ),
                Flexible(
                  child: Text(text, style: TextStyle(color: Nova.amber)),
                ),
              ],
            ),
            final text => Text(text),
          },
          trailing: destructive.contains(row.$1)
              ? null
              : selected == null
              ? const CupertinoListTileChevron()
              : NovaCheck(
                  on: selected == row.$1,
                  icon: Icon(LucideIcons.check, size: 18, color: Nova.accent),
                ),
          onTap: disabled.contains(row.$1)
              ? null
              : () => onSelected != null
                    ? onSelected!(row.$1)
                    : Navigator.pop(context, row.$1),
        ),
    ],
  );
}

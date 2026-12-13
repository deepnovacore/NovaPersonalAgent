import 'dart:async';
import '../ui/motion.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import '../persona/persona.dart' show named;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/preferences.dart';
import 'settings_sheet.dart';
import 'nova_notice.dart';
import 'components.dart';
import 'package:flutter/cupertino.dart' show CupertinoListTileChevron;
import 'theme.dart';
import 'home_tab_bar.dart' show toggleHomeTabLabels;

/// How big the agent browser's picture-in-picture is: its width folded and
/// open, and the most of the available height its picture may take.
enum PipSize {
  small(64, 150, .3),
  medium(80, 190, .4),
  large(104, 260, .52);

  const PipSize(this.collapsed, this.expanded, this.heightShare);
  final double collapsed, expanded, heightShare;

  static PipSize parse(String? wire) => PipSize.values.firstWhere(
    (size) => size.name == wire,
    orElse: () => PipSize.medium,
  );
}

ThemeMode parseThemeMode(String? wire) => ThemeMode.values.firstWhere(
  (mode) => mode.name == wire,
  orElse: () => ThemeMode.system,
);

/// App-wide appearance choices. Loaded once before the first frame so the
/// chosen palette paints from the start; a choice in Settings applies at once.
abstract final class NovaAppearance {
  static final theme = ValueNotifier<ThemeMode>(ThemeMode.system);
  static final pip = ValueNotifier<PipSize>(PipSize.medium);

  /// The accent family chosen in Settings; NearSide blue unless changed.
  static final accent = ValueNotifier<NovaTint>(NovaTint.nova);

  /// The app's language (`zh` or `en`) as the locale of system widgets: text
  /// selection menus, date pickers, tooltips. Null follows the system.
  static final locale = ValueNotifier<Locale?>(null);

  /// Whether the home tab bar shows its keys' names. Long-pressing NearSide's
  /// key toggles it (see [BottomAppBarTabs]); no setting lists it.
  static final tabLabels = ValueNotifier<bool>(true);
  static void setLanguage(String language) {
    final value = Locale(language == 'zh' ? 'zh' : 'en');
    // MaterialApp listens: a change made while widgets build waits for the frame.
    final binding = SchedulerBinding.instance;
    if (binding.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      binding.addPostFrameCallback((_) => locale.value = value);
    } else {
      locale.value = value;
    }
  }

  static void load(Preferences saved) {
    theme.value = parseThemeMode(saved.themeMode);
    pip.value = PipSize.parse(saved.pipSize);
    accent.value = NovaTint.parse(saved.accentChoice) ?? NovaTint.nova;
    tabLabels.value = saved.homeTabLabels;
  }

  /// The palette [NovaBrightness] should force; null follows the system.
  static Brightness? brightnessFor(ThemeMode mode) => switch (mode) {
    ThemeMode.system => null,
    ThemeMode.light => Brightness.light,
    ThemeMode.dark => Brightness.dark,
  };
}

String _t(String language, String zh, String en) => language == 'zh' ? zh : en;

/// The Settings row that opens [AppearancePage]: theme and accent together.
(String, String, IconData) appearanceSettingsRow(String language) =>
    ('appearance', _t(language, '外观', 'Appearance'), LucideIcons.palette);

/// How big the browser window floats while NearSide uses a website: a behaviour
/// of the browser, so it sits with the website rows, not with appearance.
(String, String, IconData) browserWindowSettingsRow(String language) => (
  'appearance_pip',
  _t(language, '浏览器小窗', 'Browser window'),
  LucideIcons.pictureInPicture2,
);

String _themeLabel(String language, ThemeMode mode) => switch (mode) {
  ThemeMode.system => _t(language, '跟随系统', 'Match system'),
  ThemeMode.light => _t(language, '浅色', 'Light'),
  ThemeMode.dark => _t(language, '深色', 'Dark'),
};

/// Theme and accent colour, one page under Settings' 「外观」.
class AppearancePage extends StatelessWidget {
  const AppearancePage({super.key, required this.language, this.preferences});
  final String language;
  final Preferences? preferences;

  @override
  Widget build(BuildContext context) => NovaPage(
    title: _t(language, '外观', 'Appearance'),
    body: ListenableBuilder(
      listenable: Listenable.merge([
        NovaAppearance.theme,
        NovaAppearance.accent,
        NovaAppearance.tabLabels,
      ]),
      builder: (context, _) => ListView(
        padding: const EdgeInsets.only(top: 8, bottom: 32),
        children: [
          NovaSection(
            children: [
              NovaTile(
                key: const ValueKey('appearance.theme'),
                leading: const NovaIconTile(LucideIcons.moon),
                title: _t(language, '主题', 'Theme'),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _themeLabel(language, NovaAppearance.theme.value),
                      style: TextStyle(color: Nova.secondary, fontSize: 15),
                    ),
                    const CupertinoListTileChevron(),
                  ],
                ),
                onTap: () => openAppearanceSetting(
                  context,
                  'appearance_theme',
                  language: language,
                  preferences: preferences,
                ),
              ),
              NovaTile(
                key: const ValueKey('appearance.accent'),
                leading: const NovaIconTile(LucideIcons.palette),
                title: _t(language, '主题色', 'Accent colour'),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 18,
                      height: 18,
                      decoration: BoxDecoration(
                        color: Nova.accent,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const CupertinoListTileChevron(),
                  ],
                ),
                onTap: () => openAppearanceSetting(
                  context,
                  'appearance_accent',
                  language: language,
                  preferences: preferences,
                ),
              ),
            ],
          ),
          NovaSection(
            footer: _t(
              language,
              '关闭后底部只显示图标。也可以长按底部中间的图标切换。',
              'With this off the tab bar shows only icons. Long-press the middle key to switch too.',
            ),
            children: [
              NovaSwitchRow(
                key: const ValueKey('appearance.tabLabels'),
                leading: const NovaIconTile(LucideIcons.type),
                title: _t(language, '底部标签显示文字', 'Show tab names'),
                value: NovaAppearance.tabLabels.value,
                onChanged: (_) =>
                    unawaited(toggleHomeTabLabels(preferences: preferences)),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}

/// Opens the picker for [id] when it is an appearance row; false otherwise.
Future<bool> openAppearanceSetting(
  BuildContext context,
  String id, {
  required String language,
  Preferences? preferences,
}) async {
  switch (id) {
    case 'appearance':
      await Navigator.of(context).push<void>(
        novaRoute(
          (_) => AppearancePage(language: language, preferences: preferences),
        ),
      );
      return true;
    case 'appearance_theme':
      final choice = await _pick(
        context,
        _t(language, '主题', 'Theme'),
        [
          (
            ThemeMode.system.name,
            _t(language, '跟随系统', 'Match system'),
            LucideIcons.smartphone,
          ),
          (ThemeMode.light.name, _t(language, '浅色', 'Light'), LucideIcons.sun),
          (ThemeMode.dark.name, _t(language, '深色', 'Dark'), LucideIcons.moon),
        ],
        NovaAppearance.theme.value.name,
        subtitles: {
          ThemeMode.system.name: _t(
            language,
            '随系统外观自动切换',
            'Follows the device appearance',
          ),
        },
      );
      if (choice == null) return true;
      final mode = parseThemeMode(choice);
      if (mode == NovaAppearance.theme.value) return true;
      if (!context.mounted) return true;
      await _save(
        context,
        language,
        preferences,
        (saved) => saved.saveThemeMode(mode.name),
        () => NovaAppearance.theme.value = mode,
      );
      return true;
    case 'appearance_accent':
      final tint = await showNovaSheet<NovaTint>(
        context,
        useSafeArea: true,
        isScrollControlled: true,
        builder: (_) => AccentPicker(
          language: language,
          selected: NovaAppearance.accent.value,
        ),
      );
      if (tint == null || !context.mounted) return true;
      if (tint == NovaAppearance.accent.value) return true;
      await _save(
        context,
        language,
        preferences,
        (saved) => saved.saveAccentChoice(tint.name),
        () => NovaAppearance.accent.value = tint,
      );
      return true;
    case 'appearance_pip':
      final choice = await _pick(
        context,
        _t(language, '浏览器小窗', 'Browser window'),
        [
          (
            PipSize.small.name,
            _t(language, '小', 'Small'),
            LucideIcons.minimize2,
          ),
          (
            PipSize.medium.name,
            _t(language, '中', 'Medium'),
            LucideIcons.square,
          ),
          (
            PipSize.large.name,
            _t(language, '大', 'Large'),
            LucideIcons.maximize2,
          ),
        ],
        NovaAppearance.pip.value.name,
        footer: _t(
          language,
          named('NearSide 操作网页时浮在对话上的画面大小。'),
          named(
            'Size of the picture NearSide shows over the chat while it uses a website.',
          ),
        ),
      );
      if (choice == null) return true;
      final size = PipSize.parse(choice);
      if (size == NovaAppearance.pip.value) return true;
      if (!context.mounted) return true;
      await _save(
        context,
        language,
        preferences,
        (saved) => saved.savePipSize(size.name),
        () => NovaAppearance.pip.value = size,
      );
      return true;
  }
  return false;
}

Future<String?> _pick(
  BuildContext context,
  String title,
  List<(String, String, IconData)> rows,
  String selected, {
  Map<String, String> subtitles = const {},
  String? footer,
}) => showNovaSheet<String>(
  context,
  useSafeArea: true,
  isScrollControlled: true,
  builder: (context) => SingleChildScrollView(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 16),
        SettingsGroup(
          title: title,
          rows: rows,
          subtitles: subtitles,
          selected: selected,
          onSelected: (choice) => Navigator.pop(context, choice),
        ),
        if (footer != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(32, 0, 32, 16),
            child: Text(
              footer,
              style: TextStyle(
                fontSize: 13,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
      ],
    ),
  ),
);

/// Saves first, then applies, so the screen never shows a choice that was
/// not kept.
Future<void> _save(
  BuildContext context,
  String language,
  Preferences? preferences,
  Future<void> Function(Preferences) write,
  VoidCallback apply,
) async {
  try {
    await write(
      preferences ?? Preferences(await SharedPreferences.getInstance()),
    );
    apply();
  } catch (_) {
    if (context.mounted) {
      NovaFloatingNotice.show(
        context,
        title: _t(
          language,
          '无法保存外观设置，请重试。',
          'Could not save appearance. Please retry.',
        ),
        tone: NovaNoticeTone.error,
      );
    }
  }
}

/// What a tint is called in the picker.
String accentName(NovaTint tint, String language) => switch (tint) {
  NovaTint.nova => _t(language, 'NearSide 蓝', 'NearSide blue'),
  NovaTint.sprig => _t(language, '芽芽绿', 'Sprig green'),
  NovaTint.mallow => _t(language, '棉棉紫', 'Mallow violet'),
  NovaTint.pip => _t(language, '啾啾赭', 'Pip ochre'),
  NovaTint.rose => _t(language, '豆沙粉', 'Dusty rose'),
  NovaTint.slate => _t(language, '墨灰', 'Slate'),
};

/// The accent sheet: a small preview over one row of swatches. Tapping a
/// swatch previews it; 完成 keeps it.
class AccentPicker extends StatefulWidget {
  const AccentPicker({
    super.key,
    required this.language,
    this.selected = NovaTint.nova,
  });
  final String language;
  final NovaTint selected;

  @override
  State<AccentPicker> createState() => _AccentPickerState();
}

class _AccentPickerState extends State<AccentPicker> {
  late NovaTint _picked = widget.selected;

  String t(String zh, String en) => _t(widget.language, zh, en);

  @override
  Widget build(BuildContext context) {
    final shown = _picked;
    final dark = Nova.dark;
    Color c(int light, int night) => Color(dark ? night : light);
    final accent = c(shown.accent, shown.darkAccent);
    return SafeArea(
      // Large text or a landscape phone: the sheet scrolls instead of
      // overflowing.
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(t('取消', 'Cancel')),
                ),
                Expanded(
                  child: Text(
                    t('主题色', 'Accent colour'),
                    textAlign: TextAlign.center,
                    style: NovaText.heading,
                  ),
                ),
                TextButton(
                  key: const ValueKey('accent.done'),
                  onPressed: () => Navigator.pop(context, _picked),
                  child: Text(t('完成', 'Done')),
                ),
              ],
            ),
            const SizedBox(height: 8),
            // The chat as it would look.
            ExcludeSemantics(
              child: Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Nova.sheetCell,
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: c(shown.wash, shown.darkWash),
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Text(
                          t('先跑步', 'A run first'),
                          style: TextStyle(
                            color: c(shown.ink, shown.darkInk),
                            fontSize: 14,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Container(
                          height: 30,
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: accent,
                            borderRadius: BorderRadius.circular(15),
                          ),
                          child: Text(
                            t('完成', 'Done'),
                            style: TextStyle(
                              color: Nova.onAccent,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Text(
                          t('查看日历', 'Open calendar'),
                          style: TextStyle(
                            color: accent,
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            // Three to a row: six tones fill two even rows, and each label
            // gets a third of the sheet instead of being cut short.
            LayoutBuilder(
              builder: (context, box) => Wrap(
                runSpacing: 14,
                children: [
                  for (final tint in NovaTint.values)
                    _swatch(
                      tint,
                      accentName(tint, widget.language),
                      box.maxWidth / 3,
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _swatch(NovaTint tint, String label, double width) {
    final selected = _picked == tint;
    final dark = Nova.dark;
    final ring = Color(dark ? tint.darkAccent : tint.accent);
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: InkWell(
        key: ValueKey('accent.${tint.name}'),
        borderRadius: BorderRadius.circular(12),
        onTap: () => setState(() => _picked = tint),
        child: SizedBox(
          width: width,
          child: ExcludeSemantics(
            child: Column(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: ring,
                    border: selected
                        ? Border.all(color: Nova.sheet, width: 3)
                        : null,
                    boxShadow: selected
                        ? [BoxShadow(color: ring, spreadRadius: 2)]
                        : null,
                  ),
                  child: Center(
                    child: NovaCheck(
                      on: selected,
                      icon: Icon(
                        LucideIcons.check,
                        size: 18,
                        color: Nova.onAccent,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Nova.secondary, fontSize: 12),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import '../persona/persona.dart' show named;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/preferences.dart';
import 'settings_sheet.dart';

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

  /// The app's language (`zh` or `en`) as the locale of system widgets: text
  /// selection menus, date pickers, tooltips. Null follows the system.
  static final locale = ValueNotifier<Locale?>(null);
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
  }

  /// The palette [NovaBrightness] should force; null follows the system.
  static Brightness? brightnessFor(ThemeMode mode) => switch (mode) {
    ThemeMode.system => null,
    ThemeMode.light => Brightness.light,
    ThemeMode.dark => Brightness.dark,
  };
}

String _t(String language, String zh, String en) => language == 'zh' ? zh : en;

/// Rows for the Settings page's Appearance section.
List<(String, String, IconData)> appearanceSettingsRows(
  String language, {
  bool browser = true,
}) => [
  ('appearance_theme', _t(language, '主题', 'Theme'), LucideIcons.moon),
  if (browser)
    (
      'appearance_pip',
      _t(language, '浏览器小窗', 'Browser window'),
      LucideIcons.pictureInPicture2,
    ),
];

String appearanceSectionTitle(String language) =>
    _t(language, '外观', 'Appearance');

/// Opens the picker for [id] when it is an appearance row; false otherwise.
Future<bool> openAppearanceSetting(
  BuildContext context,
  String id, {
  required String language,
  Preferences? preferences,
}) async {
  switch (id) {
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
          named('Nova 操作网页时浮在对话上的画面大小。'),
          named(
            'Size of the picture Nova shows over the chat while it uses a website.',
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
}) => showModalBottomSheet<String>(
  context: context,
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
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    await write(
      preferences ?? Preferences(await SharedPreferences.getInstance()),
    );
    apply();
  } catch (_) {
    messenger?.showSnackBar(
      SnackBar(
        content: Text(
          _t(
            language,
            '无法保存外观设置，请重试。',
            'Could not save appearance. Please retry.',
          ),
        ),
      ),
    );
  }
}

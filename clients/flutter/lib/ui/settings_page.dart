import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import 'settings_sheet.dart';
import 'theme.dart';

/// One group of [SettingsPage]: rows are (id, label, icon).
class SettingsSection {
  const SettingsSection(
    this.title,
    this.rows, {
    this.subtitles = const {},
    this.disabled = const {},
  });
  final String title;
  final List<(String, String, IconData)> rows;
  final Map<String, String> subtitles;
  final Set<String> disabled;
}

/// Pushes the full-screen Settings. A row opens its page on top of Settings,
/// so going back from it returns here, not to the chat.
Future<void> showSettingsPage(
  BuildContext context, {
  required String Function() language,
  required List<SettingsSection> Function() sections,
  required Future<void> Function(String id) onOpen,
  Listenable? changes,
}) => Navigator.of(context).push<void>(
  CupertinoPageRoute(
    settings: const RouteSettings(name: 'settings'),
    builder: (_) => SettingsPage(
      language: language,
      sections: sections,
      onOpen: onOpen,
      changes: changes,
    ),
  ),
);

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.language,
    required this.sections,
    required this.onOpen,
    this.changes,
  });

  /// Read on every build: changing the language here retitles the page.
  final String Function() language;
  final List<SettingsSection> Function() sections;
  final Future<void> Function(String id) onOpen;

  /// Rebuilds the rows' subtitles when the state behind them changes.
  final Listenable? changes;
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  bool _opening = false;

  Future<void> _open(String id) async {
    // One page at a time: a double tap must not open the same page twice.
    if (_opening) return;
    _opening = true;
    try {
      await widget.onOpen(id);
    } finally {
      _opening = false;
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final zh = widget.language() == 'zh';
    Widget list() => ListView(
      key: const ValueKey('settings.list'),
      padding: EdgeInsets.fromLTRB(
        4,
        12,
        4,
        28 + MediaQuery.paddingOf(context).bottom,
      ),
      children: [
        for (final section in widget.sections())
          if (section.rows.isNotEmpty)
            SettingsGroup(
              title: section.title,
              rows: section.rows,
              subtitles: section.subtitles,
              disabled: section.disabled,
              onSelected: (id) => _open(id),
            ),
      ],
    );
    return Scaffold(
      backgroundColor: Nova.sheet,
      appBar: AppBar(
        backgroundColor: Nova.sheet,
        centerTitle: true,
        title: Text(
          zh ? '设置' : 'Settings',
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
        ),
      ),
      body: widget.changes == null
          ? list()
          : ListenableBuilder(
              listenable: widget.changes!,
              builder: (_, _) => list(),
            ),
    );
  }
}

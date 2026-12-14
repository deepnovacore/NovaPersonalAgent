import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'home_header.dart' show novaPageBar, novaPageBody;

import 'pet_avatar.dart';
import 'settings_sheet.dart';
import 'motion.dart';
import 'theme.dart';

/// One group of [SettingsPage]: rows are (id, label, icon). A null [title]
/// shows the group without a header.
class SettingsSection {
  const SettingsSection(
    this.title,
    this.rows, {
    this.subtitles = const {},
    this.details = const {},
    this.attention = const {},
    this.disabled = const {},
    this.destructive = const {},
    this.hue,
    this.footer,
    this.onTitleHold,
  });
  final String? title;

  /// See [NovaSection.onHeaderHold]. Left out of [sameAs]: it changes no
  /// pixel.
  final VoidCallback? onTitleHold;

  /// See [SettingsGroup.destructive].
  final Set<String> destructive;

  /// A line under the group, e.g. what a destructive row leaves alone.
  final String? footer;

  /// The group's [NovaHue] for its row icons.
  final Color? hue;
  final List<(String, String, IconData)> rows;
  final Map<String, String> subtitles;
  final Map<String, String> details;
  final Set<String> attention;
  final Set<String> disabled;

  /// Whether [other] shows the same: [SettingsPage] skips a rebuild when a
  /// change behind it leaves every group as it was.
  bool sameAs(SettingsSection other) =>
      title == other.title &&
      footer == other.footer &&
      hue == other.hue &&
      listEquals(rows, other.rows) &&
      mapEquals(subtitles, other.subtitles) &&
      mapEquals(details, other.details) &&
      setEquals(attention, other.attention) &&
      setEquals(disabled, other.disabled) &&
      setEquals(destructive, other.destructive);
}

bool _sameSections(List<SettingsSection> a, List<SettingsSection> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (!a[i].sameAs(b[i])) return false;
  }
  return true;
}

/// Pushes the full-screen Settings. A row opens its page on top of Settings,
/// so going back from it returns here, not to the chat. [title] retitles
/// the page for other lists of the same kind.
Future<void> showSettingsPage(
  BuildContext context, {
  required String Function() language,
  required List<SettingsSection> Function() sections,
  required Future<void> Function(String id) onOpen,
  Listenable? changes,
  String Function()? title,
  Widget Function()? header,
  List<Widget> Function()? actions,
  String routeName = 'settings',
}) => Navigator.of(context).push<void>(
  novaRoute(
    settings: RouteSettings(name: routeName),
    (_) => SettingsPage(
      language: language,
      sections: sections,
      onOpen: onOpen,
      changes: changes,
      title: title,
      header: header,
      actions: actions,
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
    this.title,
    this.header,
    this.actions,
  });

  /// Above the groups, such as [SettingsIdentityCard]; rebuilt with them.
  final Widget Function()? header;

  /// Keys at the right of the bar, such as switching Space.
  final List<Widget> Function()? actions;

  /// Replaces "Settings" as the page title.
  final String Function()? title;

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

  /// The groups as last shown. [SettingsPage.changes] fires for much that
  /// Settings never shows (a streamed reply notifies its host every few
  /// frames); only a change to the groups themselves rebuilds the list.
  late List<SettingsSection> _sections = widget.sections();

  @override
  void initState() {
    super.initState();
    widget.changes?.addListener(_changed);
  }

  @override
  void didUpdateWidget(covariant SettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.changes != widget.changes) {
      oldWidget.changes?.removeListener(_changed);
      widget.changes?.addListener(_changed);
    }
    _sections = widget.sections();
  }

  @override
  void dispose() {
    widget.changes?.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    final next = widget.sections();
    if (_sameSections(next, _sections)) return;
    setState(() => _sections = next);
  }

  Future<void> _open(String id) async {
    // One page at a time: a double tap must not open the same page twice.
    if (_opening) return;
    _opening = true;
    try {
      await widget.onOpen(id);
    } finally {
      _opening = false;
      if (mounted) setState(() => _sections = widget.sections());
    }
  }

  @override
  Widget build(BuildContext context) {
    final zh = widget.language() == 'zh';
    final changes = widget.changes;
    final list = ListView(
      key: const ValueKey('settings.list'),
      padding: EdgeInsets.fromLTRB(
        4,
        12,
        4,
        28 + MediaQuery.paddingOf(context).bottom,
      ),
      children: [
        if (widget.header case final header?)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
            // The card reads state of its own (the name, where NearSide
            // runs): it follows every change, and alone.
            child: changes == null
                ? header()
                : ListenableBuilder(
                    listenable: changes,
                    builder: (_, _) => header(),
                  ),
          ),
        for (final section in _sections)
          if (section.rows.isNotEmpty)
            SettingsGroup(
              title: section.title,
              rows: section.rows,
              subtitles: section.subtitles,
              details: section.details,
              attention: section.attention,
              disabled: section.disabled,
              destructive: section.destructive,
              footer: section.footer,
              hue: section.hue,
              onTitleHold: section.onTitleHold,
              raised: true,
              onSelected: (id) => _open(id),
            ),
      ],
    );
    // The home's cool-to-warm ground, so the white groups read as raised;
    // high contrast keeps the plain sheet.
    final contrast = MediaQuery.highContrastOf(context);
    return DecoratedBox(
      decoration: contrast ? BoxDecoration(color: Nova.sheet) : novaBackground,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: novaPageBar(
          language: widget.language(),
          AppBar(
            backgroundColor: Colors.transparent,
            surfaceTintColor: Colors.transparent,
            centerTitle: true,
            title: Text(
              widget.title?.call() ?? (zh ? '设置' : 'Settings'),
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
            ),
            actions: [...?widget.actions?.call(), const SizedBox(width: 12)],
          ),
        ),
        body: novaPageBody(list),
      ),
    );
  }
}

/// The top of Settings: the companion's look, name and where it runs. A tap
/// opens 「定制你的伙伴」; a null [onTap] shows it as plain information.
class SettingsIdentityCard extends StatelessWidget {
  const SettingsIdentityCard({
    super.key,
    required this.avatar,
    required this.name,
    required this.where,
    required this.language,
    this.onDevice = false,
    this.onTap,
  });
  final PetAvatarStore avatar;
  final String name;

  /// The same line as the drawer's header (「在这台手机上」 or the Space).
  final String where;
  final String language;

  /// The chat runs on this phone's own model: the mint dot, as in the
  /// chat header.
  final bool onDevice;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final zh = language == 'zh';
    final large = MediaQuery.textScalerOf(context).scale(17) > 24;
    final status = onDevice
        ? '$where · ${zh ? '本地模型' : 'On-device model'}'
        : where;
    final radius = BorderRadius.circular(NovaRadius.panel);
    return Semantics(
      key: const ValueKey('settings.identity'),
      button: onTap != null,
      label: '$name, $status',
      hint: onTap == null ? null : (zh ? '个性化' : 'Personalize'),
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: novaSurface(
          context,
          level: NovaLevel.resting,
          radius: radius,
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: radius,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(16, 14, 12, 14),
              child: Row(
                children: [
                  PetAvatar(
                    store: avatar,
                    size: large ? 48 : 60,
                    borderRadius: BorderRadius.circular(large ? 24 : 30),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          name,
                          maxLines: large ? 2 : 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Nova.text,
                            fontSize: 20,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Row(
                          children: [
                            if (onDevice) ...[
                              Container(
                                width: 7,
                                height: 7,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: Nova.mint,
                                ),
                              ),
                              const SizedBox(width: 6),
                            ],
                            Expanded(
                              child: Text(
                                status,
                                maxLines: large ? 2 : 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: Nova.secondary,
                                  fontSize: 14,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  if (onTap != null) const CupertinoListTileChevron(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

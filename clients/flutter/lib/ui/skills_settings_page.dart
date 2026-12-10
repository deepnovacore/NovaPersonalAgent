import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../agent_core/skill_store.dart';
import '../agent_core/skills.dart';
import 'components.dart';
import 'nova_notice.dart';
import 'theme.dart';

/// Built-in skills listed when nothing is known about this phone's tools
/// (no chat registry yet): the two that need no connector.
const settingsBuiltInSkills = ['workspace', 'browser'];

/// What Settings › Skills reads about this phone, on every build.
class SkillSources {
  const SkillSources({
    required this.skills,
    this.mcpServer,
    this.connect,
    this.changes,
  });

  /// Every skill on this phone with its access (the chat registry's
  /// [ToolRegistry.phoneSkills]); null while there is no registry.
  final List<({Skill skill, SkillAccess access})>? Function() skills;

  /// An MCP server's name, and whether it ships with the app.
  final ({String name, bool builtin})? Function(String server)? mcpServer;

  /// Connects a skill's connector in place; true once connected.
  final Future<bool> Function(String connector)? connect;

  /// Notifies when a connector or the skills change.
  final Listenable? changes;
}

enum SkillState { on, off, alwaysOn, needsConnection }

/// One built-in or MCP skill as Settings shows it.
class SkillEntry {
  const SkillEntry({
    required this.id,
    required this.name,
    required this.sub,
    required this.icon,
    required this.state,
    this.connector,
    this.userServer = false,
  });
  final String id, name, sub;
  final IconData icon;
  final SkillState state;

  /// The connector to connect, when [SkillState.needsConnection].
  final String? connector;

  /// A skill from an MCP server the user added.
  final bool userServer;

  bool get counts => state == SkillState.on || state == SkillState.alwaysOn;
}

({String name, String sub, IconData icon})? _builtInText(String id, bool zh) =>
    switch (id) {
      'workspace' => (
        name: zh ? '工作区' : 'Workspace',
        sub: zh ? '文件、命令、生成文档和网页' : 'Files, commands, docs and web pages',
        icon: LucideIcons.folderCode,
      ),
      'browser' => (
        name: zh ? '浏览器' : 'Browser',
        sub: zh ? '打开网页，替你点击和填写' : 'Opens pages, clicks and fills in for you',
        icon: LucideIcons.compass,
      ),
      'github' => (
        name: 'GitHub',
        sub: zh ? '搜索、阅读、开 issue 和评论' : 'Search, read, open issues, comment',
        icon: LucideIcons.gitBranch,
      ),
      'notion' => (
        name: 'Notion',
        sub: zh ? '搜索、阅读、写入你的 Notion' : 'Search, read and write your Notion',
        icon: LucideIcons.notebookText,
      ),
      'map' => (
        name: zh ? '地图' : 'Map',
        sub: zh ? '地点、路线和导航' : 'Places, routes and navigation',
        icon: LucideIcons.map,
      ),
      'music' => (
        name: zh ? '音乐' : 'Music',
        sub: zh ? '播放和控制 Apple Music' : 'Plays and controls Apple Music',
        icon: LucideIcons.music,
      ),
      'alarms' => (
        name: zh ? '闹钟' : 'Alarms',
        sub: zh ? '定闹钟，静音也会响' : 'Alarms that ring even on silent',
        icon: LucideIcons.alarmClock,
      ),
      'photos' => (
        name: zh ? '照片' : 'Photos',
        sub: zh ? '最近去了哪、拍了什么' : 'Where you went and what you shot',
        icon: LucideIcons.image,
      ),
      'device' => (
        name: zh ? '操作手机' : 'Phone apps',
        sub: zh ? '打开 App，替你搜索、点击和阅读' : 'Opens apps, searches, taps and reads',
        icon: LucideIcons.smartphone,
      ),
      'phone' => (
        name: zh ? '打电话' : 'Calls',
        sub: zh ? '替你打电话订位、问营业时间' : 'Calls to book a table or ask hours',
        icon: LucideIcons.phone,
      ),
      _ => null,
    };

/// A connector's name, for 「要先连接…」.
String connectorName(String id, bool zh) => switch (id) {
  'maps' => zh ? '地图' : 'Maps',
  'music' => zh ? '音乐' : 'Music',
  'alarms' => zh ? '闹钟' : 'Alarms',
  'github' => 'GitHub',
  'notion' => 'Notion',
  'location' => zh ? '定位' : 'Location',
  _ => id,
};

/// The built-in and MCP skills of this phone, in order: those that work now
/// first, those waiting for a connector last.
List<SkillEntry> skillEntries(
  SkillStore store,
  SkillSources? sources,
  String language,
) {
  final zh = language == 'zh';
  final phone = sources?.skills();
  if (phone == null) {
    return [
      for (final id in settingsBuiltInSkills)
        () {
          final text = _builtInText(id, zh)!;
          return SkillEntry(
            id: id,
            name: text.name,
            sub: text.sub,
            icon: text.icon,
            state: store.isEnabled(id) ? SkillState.on : SkillState.off,
          );
        }(),
    ];
  }
  final entries = <SkillEntry>[];
  for (final (:skill, :access) in phone) {
    if (skill.custom) continue;
    final mcp = skill.id.startsWith('mcp-');
    final server = mcp ? sources?.mcpServer?.call(skill.id.substring(4)) : null;
    final text = _builtInText(skill.id, zh);
    entries.add(
      SkillEntry(
        id: skill.id,
        name: server?.name ?? text?.name ?? skill.name,
        sub: text?.sub ?? (zh ? '来自 MCP 服务的工具' : 'Tools from an MCP server'),
        icon: text?.icon ?? LucideIcons.plug,
        userServer: mcp && server?.builtin != true,
        connector: access.ready ? null : access.connector,
        state: skill.alwaysOn
            ? SkillState.alwaysOn
            : !access.ready
            ? SkillState.needsConnection
            : store.isEnabled(skill.id)
            ? SkillState.on
            : SkillState.off,
      ),
    );
  }
  return [
    ...entries.where((e) => e.state != SkillState.needsConnection),
    ...entries.where((e) => e.state == SkillState.needsConnection),
  ];
}

/// 「技能 · N 个已启用」: skills Nova can use now (on, or always on) and the
/// user's own that are on. One waiting for its connector does not count.
int enabledSkillCount(SkillStore store, [SkillSources? sources]) =>
    skillEntries(store, sources, 'en').where((e) => e.counts).length +
    store.custom.where((s) => store.isEnabled(s.id)).length;

/// Which file the import reads: its bytes and name. Replaced in tests.
@visibleForTesting
Future<(List<int>, String)?> Function() pickSkillFile = () async {
  final file = await FilePicker.pickFile(
    type: FileType.custom,
    allowedExtensions: ['md', 'markdown'],
  );
  final path = file?.path;
  if (path == null) return null;
  final handle = File(path);
  // Far past what a skill can hold; the editor asks to trim anything over.
  if (await handle.length() > 1024 * 1024) return (const <int>[0], file!.name);
  return (await handle.readAsBytes(), file!.name);
};

/// Settings › Skills: the skills this phone has, MCP servers' and the
/// user's own. A switch acts at once; a skill whose connector is not
/// connected is greyed with Connect; one that is always on has no switch;
/// deleting a custom skill offers undo.
class SkillsSettingsPage extends StatelessWidget {
  const SkillsSettingsPage({
    super.key,
    required this.store,
    required this.language,
    this.sources,
  });
  final SkillStore store;
  final String language;
  final SkillSources? sources;

  bool get _zh => language == 'zh';
  String _t(String zh, String en) => _zh ? zh : en;

  Future<void> _add(BuildContext context) async {
    final choice = await showNovaActions(
      context,
      language: language,
      actions: [
        (
          value: 'import',
          label: _t('从文件导入', 'Import from Files'),
          destructive: false,
        ),
        (value: 'new', label: _t('新建', 'Write a new one'), destructive: false),
      ],
    );
    if (choice == null || !context.mounted) return;
    if (choice == 'new') {
      await _openEditor(context);
      return;
    }
    (List<int>, String)? picked;
    var unreadable = false;
    try {
      picked = await pickSkillFile();
    } catch (error) {
      // A file that cannot be opened (permissions, a cloud file not on the
      // phone) says so, the same as one that is not text.
      debugPrint('[NovaSkills] not imported: ${error.runtimeType}');
      unreadable = true;
    }
    if (!context.mounted || (picked == null && !unreadable)) return;
    final draft = picked == null ? null : skillDraft(picked.$1, picked.$2);
    if (picked == null || draft == null) {
      NovaFloatingNotice.show(
        context,
        title: _t(
          '读不出这个文件，换一个 .md 文本文件试试',
          'Couldn’t read that file. Try a .md text file.',
        ),
        tone: NovaNoticeTone.warning,
      );
      return;
    }
    await _openEditor(
      context,
      name: draft.name,
      description: draft.description,
      body: draft.body,
      source: picked.$2,
      files: draft.files,
    );
  }

  Future<void> _openEditor(
    BuildContext context, {
    String name = '',
    String description = '',
    String body = '',
    String? source,
    List<String> files = const [],
    String? replacing,
  }) => Navigator.of(context).push<void>(
    CupertinoPageRoute(
      fullscreenDialog: true,
      builder: (_) => SkillEditorPage(
        store: store,
        language: language,
        name: name,
        description: description,
        body: body,
        source: source,
        files: files,
        replacing: replacing,
      ),
    ),
  );

  Future<void> _openDetail(BuildContext context, String id) async {
    final deleted = await Navigator.of(context).push<(Skill, int, bool)?>(
      CupertinoPageRoute(
        builder: (_) => SkillDetailPage(
          store: store,
          language: language,
          id: id,
          sources: sources,
        ),
      ),
    );
    if (deleted == null || !context.mounted) return;
    final (skill, index, enabled) = deleted;
    NovaFloatingNotice.show(
      context,
      title: _t('已删除「${skill.name}」', 'Deleted “${skill.name}”'),
      actionLabel: _t('撤销', 'Undo'),
      duration: const Duration(seconds: 5),
      onAction: () => unawaited(_undoDelete(context, skill, index, enabled)),
    );
  }

  Future<void> _undoDelete(
    BuildContext context,
    Skill skill,
    int index,
    bool enabled,
  ) async {
    try {
      await store.save(
        name: skill.name,
        description: skill.description,
        body: skill.body,
        at: index,
        asId: skill.id,
        enabled: enabled,
      );
    } catch (error) {
      debugPrint('[NovaSkills] not restored: ${error.runtimeType}');
      if (!context.mounted) return;
      NovaFloatingNotice.show(
        context,
        title: _t('没能撤销，技能已删除', 'Couldn’t undo. The skill stays deleted.'),
        tone: NovaNoticeTone.warning,
      );
    }
  }

  Widget _row(BuildContext context, SkillEntry e) => NovaTile(
    key: ValueKey('skill.${e.id}'),
    surface: Nova.sheetCell,
    leading: NovaIconTile(e.icon),
    title: e.name,
    titleTag: e.userServer ? 'MCP' : null,
    muted: !e.counts,
    subtitle: Text(skillSubtitle(e, language)),
    trailing: switch (e.state) {
      SkillState.alwaysOn => _AlwaysOn(_t('常开', 'Always on')),
      SkillState.needsConnection => _ConnectButton(
        id: e.id,
        label: _t('去连接', 'Connect'),
        onPressed: _connectOf(sources, e),
      ),
      _ => _Switch(
        value: e.state == SkillState.on,
        label: e.name,
        onChanged: (v) => unawaited(store.setEnabled(e.id, v)),
      ),
    },
    onTap: () => _openDetail(context, e.id),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([store, ?sources?.changes]),
    builder: (context, _) {
      final entries = skillEntries(store, sources, language);
      final builtIn = [
        for (final e in entries)
          if (!e.userServer) _row(context, e),
      ];
      final servers = [
        for (final e in entries)
          if (e.userServer) _row(context, e),
      ];
      final rows = <Widget>[
        for (final skill in store.custom)
          NovaTile(
            key: ValueKey('skill.${skill.id}'),
            surface: Nova.sheetCell,
            leading: const NovaIconTile(LucideIcons.fileText),
            title: skill.name,
            muted: !store.isEnabled(skill.id),
            subtitle: Text(
              store.isEnabled(skill.id)
                  ? skill.description
                  : _t('关闭后 Nova 不会再用它', 'Off: Nova won’t use it'),
            ),
            trailing: _Switch(
              value: store.isEnabled(skill.id),
              label: skill.name,
              onChanged: (v) => unawaited(store.setEnabled(skill.id, v)),
            ),
            onTap: () => _openDetail(context, skill.id),
          ),
      ];
      return NovaPage(
        title: _t('技能', 'Skills'),
        body: ListView(
          key: const ValueKey('skills.list'),
          padding: EdgeInsets.fromLTRB(
            4,
            12,
            4,
            28 + MediaQuery.paddingOf(context).bottom,
          ),
          children: [
            NovaSection(
              header: _t('内置', 'Built in'),
              surface: Nova.sheetCell,
              children: builtIn,
            ),
            if (servers.isNotEmpty)
              NovaSection(
                header: _t('MCP 服务', 'MCP servers'),
                surface: Nova.sheetCell,
                children: servers,
              ),
            if (rows.isNotEmpty)
              NovaSection(
                header: _t('自定义', 'Custom'),
                surface: Nova.sheetCell,
                children: rows,
              ),
            if (store.custom.isEmpty)
              _Note(
                _t(
                  '技能是 Nova 需要时才翻开的做法说明。',
                  'A skill is a playbook Nova opens only when it needs it.',
                ),
              ),
            if (store.full)
              _Note(
                _t(
                  '自定义技能最多 20 个，删掉一个再添加。',
                  'Up to 20 custom skills. Delete one to add another.',
                ),
              )
            else
              NovaSection(
                surface: Nova.sheetCell,
                children: [
                  NovaTile(
                    key: const ValueKey('skills.add'),
                    surface: Nova.sheetCell,
                    leading: Icon(LucideIcons.plus, color: Nova.accent),
                    title: _t('添加技能', 'Add skill'),
                    onTap: () => _add(context),
                  ),
                ],
              ),
          ],
        ),
      );
    },
  );
}

/// A skill row's second line: what it does, or why it is greyed.
String skillSubtitle(SkillEntry e, String language) {
  final zh = language == 'zh';
  final connector = connectorName(e.connector ?? '', zh);
  return switch (e.state) {
    SkillState.off =>
      zh ? '关闭后 Nova 不会再用${e.name}' : 'Off: Nova won’t use ${e.name}',
    SkillState.needsConnection =>
      zh ? '要先连接「$connector」' : 'Connect $connector first',
    _ => e.sub,
  };
}

VoidCallback? _connectOf(SkillSources? sources, SkillEntry e) {
  final connect = sources?.connect, connector = e.connector;
  if (connect == null || connector == null) return null;
  return () => unawaited(connect(connector));
}

class _AlwaysOn extends StatelessWidget {
  const _AlwaysOn(this.label);
  final String label;
  @override
  Widget build(BuildContext context) =>
      Text(label, style: TextStyle(color: Nova.tertiary, fontSize: 15));
}

/// Connect, as on the Connectors page: the accent word, no frame.
class _ConnectButton extends StatelessWidget {
  const _ConnectButton({
    required this.id,
    required this.label,
    required this.onPressed,
  });
  final String id, label;
  final VoidCallback? onPressed;
  @override
  Widget build(BuildContext context) => CupertinoButton(
    key: ValueKey('skill.connect.$id'),
    padding: const EdgeInsets.symmetric(horizontal: 4),
    minimumSize: const Size(44, 44),
    onPressed: onPressed,
    child: Text(
      label,
      style: TextStyle(
        color: onPressed == null ? Nova.tertiary : Nova.accent,
        fontSize: 15,
        fontWeight: FontWeight.w600,
      ),
    ),
  );
}

class _Switch extends StatelessWidget {
  const _Switch({
    required this.value,
    required this.label,
    required this.onChanged,
  });
  final bool value;
  final String label;
  final ValueChanged<bool> onChanged;
  @override
  Widget build(BuildContext context) => Semantics(
    label: label,
    child: CupertinoSwitch(
      value: value,
      activeTrackColor: Nova.accent,
      onChanged: onChanged,
    ),
  );
}

class _Note extends StatelessWidget {
  const _Note(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(32, 0, 32, 14),
    child: Text(
      text,
      style: TextStyle(color: Nova.secondary, fontSize: 13, height: 1.45),
    ),
  );
}

/// One skill: what it is and its switch. Built-in skills keep their
/// instructions to themselves; a custom one shows them, can be edited and
/// deleted (popping with the deleted skill and its place, for undo).
class SkillDetailPage extends StatefulWidget {
  const SkillDetailPage({
    super.key,
    required this.store,
    required this.language,
    required this.id,
    this.sources,
  });
  final SkillStore store;
  final String language;
  final String id;
  final SkillSources? sources;

  @override
  State<SkillDetailPage> createState() => _SkillDetailPageState();
}

class _SkillDetailPageState extends State<SkillDetailPage> {
  // Follows a rename made from this page.
  late String id = widget.id;
  SkillStore get store => widget.store;
  String get language => widget.language;

  @override
  Widget build(BuildContext context) {
    final zh = language == 'zh';
    String t(String a, String b) => zh ? a : b;
    final sources = widget.sources;
    return ListenableBuilder(
      listenable: Listenable.merge([store, ?sources?.changes]),
      builder: (context, _) {
        final custom = store.custom.where((s) => s.id == id).firstOrNull;
        final builtIn = custom == null
            ? skillEntries(
                store,
                sources,
                language,
              ).where((e) => e.id == id).firstOrNull
            : null;
        // Just deleted (or gone from this phone): the page is on its way out.
        if (custom == null && builtIn == null) {
          return Scaffold(backgroundColor: Nova.sheet);
        }
        final name = custom?.name ?? builtIn!.name;
        final on = store.isEnabled(id);
        final state = builtIn?.state;
        return NovaPage(
          title: '',
          actions: [
            if (custom != null)
              TextButton(
                key: const ValueKey('skill.edit'),
                onPressed: () async {
                  final saved = await Navigator.of(context).push<Skill>(
                    CupertinoPageRoute(
                      fullscreenDialog: true,
                      builder: (_) => SkillEditorPage(
                        store: store,
                        language: language,
                        name: custom.name,
                        description: custom.description,
                        body: custom.body,
                        replacing: custom.id,
                      ),
                    ),
                  );
                  if (saved != null && mounted) {
                    setState(() => id = saved.id);
                  }
                },
                child: Text(t('编辑', 'Edit')),
              ),
          ],
          body: ListView(
            padding: EdgeInsets.fromLTRB(
              4,
              4,
              4,
              28 + MediaQuery.paddingOf(context).bottom,
            ),
            children: [
              NovaSection(
                surface: Nova.sheetCell,
                children: [
                  NovaTile(
                    surface: Nova.sheetCell,
                    leading: NovaIconTile(
                      builtIn?.icon ?? LucideIcons.fileText,
                    ),
                    title: name,
                    muted: state == SkillState.needsConnection,
                    titleTag: custom != null
                        ? t('自定义', 'Custom')
                        : builtIn!.userServer
                        ? 'MCP'
                        : null,
                    subtitle: Text(custom?.description ?? builtIn!.sub),
                  ),
                  if (state == SkillState.alwaysOn)
                    NovaTile(
                      key: const ValueKey('skill.alwaysOn'),
                      surface: Nova.sheetCell,
                      title: t('常开', 'Always on'),
                      subtitle: Text(
                        t(
                          '没有开关：Nova 用到时才翻开它',
                          'No switch: Nova opens it only when needed',
                        ),
                      ),
                    )
                  else if (state == SkillState.needsConnection)
                    NovaTile(
                      key: const ValueKey('skill.needsConnection'),
                      surface: Nova.sheetCell,
                      title: skillSubtitle(builtIn!, language),
                      subtitle: Text(
                        t('连上后这里会出现开关', 'Its switch appears once connected'),
                      ),
                      trailing: _ConnectButton(
                        id: id,
                        label: t('去连接', 'Connect'),
                        onPressed: _connectOf(sources, builtIn),
                      ),
                    )
                  else
                    NovaSwitchRow(
                      key: const ValueKey('skill.enabled'),
                      surface: Nova.sheetCell,
                      title: t('启用', 'On'),
                      value: on,
                      onChanged: (v) => unawaited(store.setEnabled(id, v)),
                    ),
                ],
              ),
              if (custom != null) ...[
                NovaSection(
                  header: t('正文', 'Instructions'),
                  surface: Nova.sheetCell,
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: SelectableText(
                        custom.body,
                        style: TextStyle(
                          color: Nova.text,
                          fontSize: 14,
                          height: 1.5,
                          fontFamily: 'Menlo',
                          fontFamilyFallback: const ['monospace'],
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                NovaSection(
                  surface: Nova.sheetCell,
                  children: [
                    NovaTile(
                      key: const ValueKey('skill.delete'),
                      surface: Nova.sheetCell,
                      title: t('删除技能', 'Delete skill'),
                      leading: NovaIconTile(
                        LucideIcons.trash2,
                        color: Nova.red,
                      ),
                      onTap: () async {
                        final navigator = Navigator.of(context);
                        try {
                          navigator.pop(await store.remove(id));
                        } catch (error) {
                          debugPrint(
                            '[NovaSkills] not deleted: ${error.runtimeType}',
                          );
                          if (!context.mounted) return;
                          NovaFloatingNotice.show(
                            context,
                            title: t('没删掉，再试一次', 'Couldn’t delete. Try again.'),
                            tone: NovaNoticeTone.warning,
                          );
                        }
                      },
                    ),
                  ],
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

/// New, imported or edited skill: name, one line, instructions. Problems
/// show as the user types; Save lights up only when it can save.
class SkillEditorPage extends StatefulWidget {
  const SkillEditorPage({
    super.key,
    required this.store,
    required this.language,
    this.name = '',
    this.description = '',
    this.body = '',
    this.source,
    this.files = const [],
    this.replacing,
  });
  final SkillStore store;
  final String language;
  final String name, description, body;

  /// The picked file's name, for the 「来自 …」 line.
  final String? source;

  /// Files the imported text mentions, which are not imported.
  final List<String> files;
  final String? replacing;

  @override
  State<SkillEditorPage> createState() => _SkillEditorPageState();
}

class _SkillEditorPageState extends State<SkillEditorPage> {
  late final _name = TextEditingController(text: widget.name);
  late final _description = TextEditingController(text: widget.description);
  late final _body = TextEditingController(text: widget.body);
  bool _saving = false;

  bool get _zh => widget.language == 'zh';
  String _t(String zh, String en) => _zh ? zh : en;

  @override
  void initState() {
    super.initState();
    for (final c in [_name, _body]) {
      c.addListener(() => setState(() {}));
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    _body.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      final skill = await widget.store.save(
        name: _name.text,
        description: _description.text,
        body: _body.text,
        replacing: widget.replacing,
      );
      if (mounted) Navigator.of(context).pop(skill);
    } on SkillRejected catch (rejected) {
      if (!mounted) return;
      setState(() => _saving = false);
      // The form names what it can see; a skill folder that appeared on
      // disk meanwhile (a file app, a sync) it cannot, so say it here.
      final shown = widget.store.check(
        _name.text,
        _body.text,
        replacing: widget.replacing,
      );
      if (shown == null && rejected.problem == SkillProblem.duplicate) {
        NovaFloatingNotice.show(
          context,
          title: _t(
            '技能文件夹里已经有这个名字，换个名字再存',
            'A skill folder with this name already exists. Pick another name.',
          ),
          tone: NovaNoticeTone.warning,
        );
      }
    } catch (error) {
      debugPrint('[NovaSkills] not saved: ${error.runtimeType}');
      if (!mounted) return;
      setState(() => _saving = false);
      NovaFloatingNotice.show(
        context,
        title: _t('没存上，再试一次', 'Couldn’t save. Try again.'),
        tone: NovaNoticeTone.warning,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final problem = widget.store.check(
      _name.text,
      _body.text,
      replacing: widget.replacing,
    );
    final bytes = utf8.encode(_body.text.trim()).length;
    final showCount = bytes >= 12 * 1024;
    final over = bytes - customSkillBodyLimit;
    final duplicate = problem == SkillProblem.duplicate;
    final nameTooLong = problem == SkillProblem.nameTooLong;
    final tooLong = problem == SkillProblem.tooLong;
    String kb(int b) => (b / 1024).toStringAsFixed(1);
    final fieldStyle = TextStyle(color: Nova.text, fontSize: 16);
    BoxDecoration box(bool bad) => BoxDecoration(
      color: Nova.sheetCell,
      borderRadius: BorderRadius.circular(NovaRadius.panel),
      border: bad ? Border.all(color: Nova.red, width: 1.5) : null,
    );
    Widget label(String text, [Widget? trailing]) => Padding(
      padding: const EdgeInsets.fromLTRB(4, 16, 4, 6),
      child: Row(
        children: [
          Text(text, style: TextStyle(color: Nova.secondary, fontSize: 13)),
          const Spacer(),
          ?trailing,
        ],
      ),
    );
    Widget error(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(4, 6, 4, 0),
      child: Text(text, style: TextStyle(color: Nova.red, fontSize: 13)),
    );
    Widget line(IconData icon, String text, Color color) => Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(icon, size: 15, color: color),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(text, style: TextStyle(color: color, fontSize: 13)),
          ),
        ],
      ),
    );
    return Scaffold(
      backgroundColor: Nova.sheet,
      appBar: AppBar(
        backgroundColor: Nova.sheet,
        centerTitle: true,
        leadingWidth: 76,
        leading: TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(_t('取消', 'Cancel')),
        ),
        title: Text(
          widget.replacing == null
              ? _t('新技能', 'New skill')
              : (widget.name.isEmpty ? _t('技能', 'Skill') : widget.name),
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
        ),
        actions: [
          TextButton(
            key: const ValueKey('skill.save'),
            onPressed: problem == null && !_saving ? _save : null,
            child: Text(
              _t('保存', 'Save'),
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          16,
          8,
          16,
          28 + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          if (widget.source != null)
            line(
              LucideIcons.fileText,
              _t('来自 ${widget.source}', 'From ${widget.source}'),
              Nova.secondary,
            ),
          if (widget.files.isNotEmpty)
            line(
              LucideIcons.circleAlert,
              _t(
                '正文提到的 ${widget.files.join('、')} 不会导入，只导入正文',
                '${widget.files.join(', ')}, mentioned in the text, isn’t imported. Only the text is.',
              ),
              Nova.amber,
            ),
          label(_t('名称', 'Name')),
          Container(
            decoration: box(duplicate || nameTooLong),
            child: CupertinoTextField.borderless(
              key: const ValueKey('skill.name'),
              controller: _name,
              style: fieldStyle,
              padding: const EdgeInsets.all(14),
              placeholder: _t('比如：论文速读', 'e.g. Paper digest'),
            ),
          ),
          if (nameTooLong)
            error(
              _t(
                '名称最多 $skillNameLimit 个字',
                'Names are up to $skillNameLimit characters',
              ),
            ),
          if (duplicate)
            error(
              _t(
                '已经有叫「${_name.text.trim()}」的技能',
                'You already have a skill with this name',
              ),
            ),
          label(_t('一句话', 'One line')),
          Container(
            decoration: box(false),
            child: CupertinoTextField.borderless(
              key: const ValueKey('skill.description'),
              controller: _description,
              style: fieldStyle,
              padding: const EdgeInsets.all(14),
              placeholder: _t('什么时候用它', 'When to use it'),
            ),
          ),
          label(
            _t('正文', 'Instructions'),
            showCount
                ? Text(
                    '${kb(bytes)} / 16 KB',
                    style: TextStyle(
                      color: tooLong ? Nova.red : Nova.tertiary,
                      fontSize: 13,
                    ),
                  )
                : null,
          ),
          Container(
            decoration: box(tooLong),
            child: CupertinoTextField.borderless(
              key: const ValueKey('skill.body'),
              controller: _body,
              minLines: 12,
              maxLines: null,
              padding: const EdgeInsets.all(14),
              style: TextStyle(
                color: Nova.text,
                fontSize: 14,
                height: 1.5,
                fontFamily: 'Menlo',
                fontFamilyFallback: const ['monospace'],
              ),
              placeholder: _t(
                '写给 Nova 的做法，支持 Markdown',
                'How Nova should do it. Markdown works.',
              ),
            ),
          ),
          if (tooLong)
            error(
              _t(
                '超出 ${kb(over)} KB，删一些再保存',
                '${kb(over)} KB over. Trim it to save.',
              ),
            ),
        ],
      ),
    );
  }
}

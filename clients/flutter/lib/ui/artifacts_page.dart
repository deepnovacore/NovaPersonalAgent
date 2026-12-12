import 'motion.dart';
import 'dart:async';
import '../persona/persona.dart' show named;
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/cupertino.dart' show CupertinoSliverRefreshControl;
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../agent_core/agent_core_host.dart';
import '../agent_core/agent_workspace.dart';
import '../agent_core/artifact_thumbnails.dart';
import '../conversation/local_conversation_store.dart';
import 'components.dart';
import 'open_artifact.dart';
import 'theme.dart';

/// Where an artifact came from, read back from saved tool results.
typedef ArtifactSource = ({String conversationId, String title});

/// Finished tool results name the file they wrote in `data.path`. The latest
/// writer wins; files made inside the Linux shell have no such record.
Map<String, ArtifactSource> artifactSources(
  AgentWorkspace workspace,
  Iterable<Map<String, dynamic>> conversations,
) {
  final result = <String, ArtifactSource>{}, times = <String, String>{};
  for (final row in conversations) {
    // The main chat is the NearSide tab, not a task that can be opened here.
    if (row['id'] == ConversationStore.mainId) continue;
    final messages = row['messages'] as List? ?? [];
    final title =
        row['title'] as String? ??
        messages.where((m) => m['role'] == 'user').firstOrNull?['content']
            as String?;
    if (title == null || title.trim().isEmpty) continue;
    for (final message in messages) {
      if (message['role'] != 'tool' || message['tool_name'] == 'file_read') {
        continue;
      }
      try {
        final value = jsonDecode(message['content'] as String);
        if (value is! Map || value['status'] != 'completed') continue;
        final data = value['data'];
        final path = data is Map ? data['path'] : null;
        if (path is! String) continue;
        final key = workspace.normalize(path);
        final time = message['time'] as String? ?? '';
        if (time.compareTo(times[key] ?? '') < 0) continue;
        times[key] = time;
        result[key] = (
          conversationId: row['id'] as String,
          title: title.trim(),
        );
      } catch (_) {
        // Not a JSON result, or a path outside the workspace.
      }
    }
  }
  return result;
}

/// The phone's own finished work: a gallery over the agent workspace.
class ArtifactsPage extends StatefulWidget {
  const ArtifactsPage({
    super.key,
    required this.workspace,
    this.host,
    this.language = 'zh',
    this.onOpenTask,
    this.onCreate,
    this.thumbnails,
    this.search,
  });
  final AgentWorkspace workspace;

  /// Supplies source tasks and tells the page when new work may have landed.
  final AgentCoreHost? host;
  final String language;
  final ValueChanged<String>? onOpenTask;

  /// Starts a task with this draft. The draft is never sent for the user.
  final ValueChanged<String>? onCreate;
  final ArtifactThumbnails? thumbnails;

  /// Whether the search field is open, when a search key on the page bar
  /// opens it; without one the field is always shown.
  final ValueNotifier<bool>? search;
  @override
  State<ArtifactsPage> createState() => _ArtifactsPageState();
}

class _ArtifactsPageState extends State<ArtifactsPage> {
  static const previewRatio = 390 / 430;
  late ArtifactThumbnails _thumbnails =
      widget.thumbnails ?? ArtifactThumbnails(widget.workspace);
  List<WorkspaceArtifact>? _items;
  Map<String, ArtifactSource> _sources = const {};
  bool _failed = false;
  String _query = '';
  ArtifactType? _type;
  Timer? _debounce;
  int _generation = 0;
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  void initState() {
    super.initState();
    widget.search?.addListener(_searchChanged);
    widget.host?.store.addListener(_changed);
    unawaited(_reload());
  }

  @override
  void didUpdateWidget(ArtifactsPage old) {
    super.didUpdateWidget(old);
    if (!identical(old.search, widget.search)) {
      old.search?.removeListener(_searchChanged);
      widget.search?.addListener(_searchChanged);
    }
    if (!identical(old.host?.store, widget.host?.store)) {
      old.host?.store.removeListener(_changed);
      widget.host?.store.addListener(_changed);
    }
    if (!identical(old.workspace, widget.workspace)) {
      _thumbnails = widget.thumbnails ?? ArtifactThumbnails(widget.workspace);
      _items = null;
      unawaited(_reload());
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    widget.search?.removeListener(_searchChanged);
    widget.host?.store.removeListener(_changed);
    _searchText.dispose();
    super.dispose();
  }

  final _searchText = TextEditingController();

  bool get _searching => widget.search?.value ?? true;

  // Closing the search also drops what it was filtering by.
  void _searchChanged() => setState(() {
    if (!_searching) {
      _query = '';
      _searchText.clear();
    }
  });

  // A run appends many messages; look at the files once it pauses.
  void _changed() {
    _debounce?.cancel();
    _debounce = Timer(
      const Duration(milliseconds: 800),
      () => unawaited(_reload()),
    );
  }

  Future<void> _reload() async {
    final generation = ++_generation, workspace = widget.workspace;
    try {
      final items = await workspace.listArtifacts();
      if (!mounted || generation != _generation) return;
      final sources = artifactSources(
        workspace,
        widget.host?.store.conversations ?? const [],
      );
      setState(() {
        _items = items;
        _sources = sources;
        _failed = false;
      });
    } catch (_) {
      if (mounted && generation == _generation) setState(() => _failed = true);
    }
  }

  String _typeName(ArtifactType type) => switch (type) {
    ArtifactType.web => t('网页', 'Web'),
    ArtifactType.document => t('文档', 'Documents'),
    ArtifactType.sheet => t('表格', 'Sheets'),
    ArtifactType.slides => t('演示', 'Slides'),
    ArtifactType.image => t('图片', 'Images'),
    ArtifactType.audio => t('音频', 'Audio'),
    ArtifactType.video => t('视频', 'Video'),
  };

  /// The four kinds people ask for most, then any other kind that exists.
  static const _mainTypes = [
    ArtifactType.web,
    ArtifactType.document,
    ArtifactType.sheet,
    ArtifactType.image,
  ];

  (IconData, Color) _typeLook(ArtifactType type) => switch (type) {
    ArtifactType.web => (LucideIcons.appWindow, Nova.accent),
    ArtifactType.document => (LucideIcons.fileText, Nova.voice),
    ArtifactType.sheet => (LucideIcons.table, Nova.ok),
    ArtifactType.image => (LucideIcons.chartColumn, Nova.amber),
    ArtifactType.slides => (LucideIcons.presentation, Nova.accent),
    ArtifactType.audio => (LucideIcons.audioLines, Nova.voice),
    ArtifactType.video => (LucideIcons.clapperboard, Nova.amber),
  };

  /// The unsent request an empty kind offers to start; null for a kind
  /// NearSide cannot make, which then offers nothing.
  String? _draft(ArtifactType type) => switch (type) {
    ArtifactType.web => t('帮我做一个网页：', 'Make me a web page: '),
    ArtifactType.document => t('帮我写一份文档：', 'Write me a document: '),
    ArtifactType.sheet => t('帮我做一个表格：', 'Make me a spreadsheet: '),
    ArtifactType.image ||
    ArtifactType.slides ||
    ArtifactType.audio ||
    ArtifactType.video => null,
  };

  @override
  Widget build(BuildContext context) {
    final items = _items;
    final query = _query.trim().toLowerCase();
    final visible = (items ?? const <WorkspaceArtifact>[])
        .where(
          (item) =>
              (_type == null || item.type == _type) &&
              '${item.title} ${item.name} ${_sources[item.path]?.title ?? ''}'
                  .toLowerCase()
                  .contains(query),
        )
        .toList();
    return LayoutBuilder(
      builder: (context, box) => CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(
          parent: BouncingScrollPhysics(),
        ),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        slivers: [
          CupertinoSliverRefreshControl(onRefresh: _reload),
          SliverToBoxAdapter(child: _typeRow(items ?? const [])),
          if (items == null)
            SliverToBoxAdapter(
              child: _failed
                  ? EmptyNote(
                      t(
                        '暂时无法读取作品，下拉重试',
                        'Could not read artifacts. Pull down to retry.',
                      ),
                      icon: LucideIcons.layoutGrid,
                    )
                  : Padding(
                      padding: const EdgeInsets.all(48),
                      child: Center(
                        child: CircularProgressIndicator(color: Nova.accent),
                      ),
                    ),
            )
          else if (items.isEmpty && _type == null)
            SliverToBoxAdapter(
              child: EmptyNote(
                t(
                  named('NearSide 做好的网页和文档会出现在这里'),
                  named('Pages and documents NearSide makes will appear here'),
                ),
                icon: LucideIcons.layoutGrid,
              ),
            )
          else if (items.isEmpty)
            SliverToBoxAdapter(child: _noMatch(''))
          else ...[
            if (_searching) SliverToBoxAdapter(child: _filters(items)),
            if (visible.isEmpty)
              SliverToBoxAdapter(child: _noMatch(query))
            else
              _grid(context, box.maxWidth, visible),
          ],
          SliverToBoxAdapter(
            child: SizedBox(height: 24 + MediaQuery.paddingOf(context).bottom),
          ),
        ],
      ),
    );
  }

  /// The kinds as filters: a tap shows only that kind, a second tap all of
  /// them. Each says how many there are; an empty one stays tappable and
  /// offers to make one.
  Widget _typeRow(List<WorkspaceArtifact> items) {
    final types = [
      ..._mainTypes,
      for (final type in ArtifactType.values)
        if (!_mainTypes.contains(type) && items.any((i) => i.type == type))
          type,
    ];
    Widget tile(ArtifactType type) {
      final (icon, color) = _typeLook(type);
      final count = items.where((item) => item.type == type).length;
      final selected = _type == type;
      final label = _typeName(type);
      return Semantics(
        button: true,
        selected: selected,
        label: t('$label，$count 个', '$label, $count'),
        excludeSemantics: true,
        onTap: () => setState(() => _type = selected ? null : type),
        child: AnimatedContainer(
          duration: NovaMotion.of(context).reduced
              ? Duration.zero
              : NovaMotion.quick,
          curve: NovaMotion.standard,
          decoration: BoxDecoration(
            color: selected ? color.withValues(alpha: 0.14) : Nova.cell,
            borderRadius: BorderRadius.circular(NovaRadius.panel),
            border: Border.all(
              color: selected ? color : Colors.transparent,
              width: 1.5,
            ),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              key: ValueKey('artifact-type-${type.name}'),
              borderRadius: BorderRadius.circular(NovaRadius.panel),
              onTap: () => setState(() => _type = selected ? null : type),
              child: Opacity(
                opacity: count == 0 && !selected ? 0.55 : 1,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 10,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(icon, size: 22, color: color),
                      const SizedBox(height: 6),
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Nova.text,
                          fontSize: 13,
                          fontWeight: selected
                              ? FontWeight.w600
                              : FontWeight.normal,
                        ),
                      ),
                      Text(
                        '$count',
                        style: TextStyle(
                          color: selected ? color : Nova.secondary,
                          fontSize: 11,
                          fontFeatures: const [FontFeature.tabularFigures()],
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
    }

    const gap = 8.0;
    if (types.length <= 4) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Row(
          children: [
            for (final (index, type) in types.indexed)
              Expanded(
                child: Padding(
                  padding: EdgeInsets.only(left: index == 0 ? 0 : gap),
                  child: tile(type),
                ),
              ),
          ],
        ),
      );
    }
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Row(
        children: [
          for (final (index, type) in types.indexed)
            Padding(
              padding: EdgeInsets.only(left: index == 0 ? 0 : gap),
              child: SizedBox(width: 78, child: tile(type)),
            ),
        ],
      ),
    );
  }

  /// Nothing to show: a search that found nothing, or a kind with none yet,
  /// which is where a new one can be asked for.
  Widget _noMatch(String query) {
    final type = _type, create = widget.onCreate;
    if (query.isNotEmpty || type == null) {
      return EmptyNote(t('没有找到作品', 'No artifacts found'));
    }
    final name = _typeName(type);
    return EmptyNote(
      t('还没有$name', 'No ${name.toLowerCase()} yet'),
      icon: _typeLook(type).$1,
      actions: [
        if ((create, _draft(type)) case (final ask?, final draft?))
          (
            label: named(t('让 NearSide 做一个', 'Ask NearSide to make one')),
            onPressed: () => ask(draft),
          ),
      ],
    );
  }

  Widget _filters(List<WorkspaceArtifact> items) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
    child: Row(
      children: [
        Expanded(child: _searchField()),
        if (widget.search case final search?)
          TextButton(
            key: const ValueKey('artifact-search-close'),
            onPressed: () => search.value = false,
            child: Text(t('取消', 'Cancel')),
          ),
      ],
    ),
  );

  Widget _searchField() => TextField(
    key: const ValueKey('artifact-search'),
    controller: _searchText,
    // Opened from the bar: the keyboard comes with it.
    autofocus: widget.search != null,
    onChanged: (value) => setState(() => _query = value),
    textInputAction: TextInputAction.search,
    textAlignVertical: TextAlignVertical.center,
    decoration: InputDecoration(
      // Collapsed: the theme's underline border reserves room for a
      // floating label and would push the hint off the icon's line.
      isCollapsed: true,
      fillColor: Nova.cell,
      hintText: t('搜索作品', 'Search artifacts'),
      contentPadding: const EdgeInsets.symmetric(vertical: 11),
      prefixIcon: const Icon(LucideIcons.search, size: 18),
      prefixIconConstraints: const BoxConstraints(minWidth: 42, minHeight: 44),
    ),
  );

  Widget _grid(
    BuildContext context,
    double width,
    List<WorkspaceArtifact> visible,
  ) {
    const gap = 12.0, margin = 16.0;
    // Two columns on a phone; tablets get more instead of huge tiles.
    final columns = max(2, (width - margin) ~/ 232);
    final tile = (width - margin * 2 - gap * (columns - 1)) / columns;
    final scaler = MediaQuery.textScalerOf(context);
    // Tiles in a row keep one height; the source line costs none when no
    // visible tile has one.
    final sourced = visible.any((item) => _sources.containsKey(item.path));
    final text =
        scaler.scale(14) * 1.3 +
        scaler.scale(12) * 1.35 * (sourced ? 2 : 1) +
        (sourced ? 28 : 22);
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(margin, 12, margin, 0),
      sliver: SliverGrid.builder(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          mainAxisSpacing: gap,
          crossAxisSpacing: gap,
          mainAxisExtent: tile / previewRatio + text,
        ),
        itemCount: visible.length,
        itemBuilder: (context, index) {
          final item = visible[index], source = _sources[item.path];
          return _ArtifactCard(
            key: ValueKey(item.path),
            item: item,
            thumbnails: _thumbnails,
            typeName: _typeName(item.type),
            time: relativeTime(
              item.modified.toUtc().toIso8601String(),
              widget.language,
            ),
            reserveSource: sourced,
            source: source?.title,
            sourceLabel: source == null
                ? null
                : t('打开来源任务', 'Open source task'),
            onSource: source == null || widget.onOpenTask == null
                ? null
                : () => widget.onOpenTask!(source.conversationId),
            onOpen: () => openArtifact(
              context,
              widget.workspace,
              item.path,
              widget.language,
            ),
          );
        },
      ),
    );
  }
}

class _ArtifactCard extends StatefulWidget {
  const _ArtifactCard({
    super.key,
    required this.item,
    required this.thumbnails,
    required this.typeName,
    required this.time,
    required this.onOpen,
    this.reserveSource = false,
    this.source,
    this.sourceLabel,
    this.onSource,
  });
  final WorkspaceArtifact item;
  final ArtifactThumbnails thumbnails;
  final String typeName, time;
  final String? source, sourceLabel;
  final VoidCallback onOpen;
  final VoidCallback? onSource;
  final bool reserveSource;
  @override
  State<_ArtifactCard> createState() => _ArtifactCardState();
}

class _ArtifactCardState extends State<_ArtifactCard> {
  Uint8List? _image;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(_ArtifactCard old) {
    super.didUpdateWidget(old);
    if (!old.item.sameVersion(widget.item)) unawaited(_load());
  }

  Future<void> _load() async {
    final item = widget.item;
    final image = await widget.thumbnails.load(item, wanted: () => mounted);
    // A newer version of the file may have been requested meanwhile; the old
    // picture stays up until the new one is ready.
    if (mounted && item.sameVersion(widget.item)) {
      setState(() => _image = image);
    }
  }

  (IconData, Color) get _look => switch (widget.item.type) {
    ArtifactType.web => (LucideIcons.appWindow, Nova.accent),
    ArtifactType.document => (LucideIcons.fileText, Nova.voice),
    ArtifactType.sheet => (LucideIcons.table, Nova.ok),
    ArtifactType.slides => (LucideIcons.presentation, Nova.amber),
    ArtifactType.image => (LucideIcons.image, Nova.accent),
    ArtifactType.audio => (LucideIcons.music, Nova.voice),
    ArtifactType.video => (LucideIcons.film, Nova.red),
  };

  @override
  Widget build(BuildContext context) {
    final item = widget.item, image = _image, source = widget.source;
    final caption = TextStyle(
      color: Nova.secondary,
      fontSize: 12,
      height: 1.35,
    );
    return Semantics(
      button: true,
      label: [
        item.title,
        widget.typeName,
        widget.time,
      ].where((part) => part.isNotEmpty).join(', '),
      child: Material(
        color: Nova.cell,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(NovaRadius.panel),
          side: BorderSide(color: Nova.separator, width: .5),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: widget.onOpen,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: SizedBox(
                  width: double.infinity,
                  child: image == null
                      ? _placeholder()
                      : Image.memory(
                          image,
                          key: const ValueKey('artifact-thumbnail'),
                          fit: BoxFit.cover,
                          alignment: Alignment.topCenter,
                          cacheWidth: 600,
                          gaplessPlayback: true,
                          excludeFromSemantics: true,
                          // The icon stays until there is something to show.
                          frameBuilder: (_, child, frame, ready) =>
                              frame == null && !ready ? _placeholder() : child,
                          errorBuilder: (_, _, _) => _placeholder(),
                        ),
                ),
              ),
              Container(height: .5, color: Nova.separator),
              Padding(
                padding: const EdgeInsets.fromLTRB(11, 9, 11, 0),
                child: ExcludeSemantics(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Nova.text,
                          fontSize: 14,
                          height: 1.3,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${item.extension.toUpperCase()} · ${widget.time}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: caption,
                      ),
                    ],
                  ),
                ),
              ),
              if (widget.reserveSource)
                _sourceRow(source, caption)
              else
                const SizedBox(height: 9),
            ],
          ),
        ),
      ),
    );
  }

  /// Always takes its height, so titles line up across a row.
  Widget _sourceRow(String? source, TextStyle style) {
    final row = Padding(
      padding: const EdgeInsets.fromLTRB(11, 5, 11, 9),
      child: Row(
        children: [
          if (source != null) ...[
            Icon(LucideIcons.messageSquare, size: 12, color: Nova.accentInk),
            const SizedBox(width: 4),
          ],
          Expanded(
            child: Text(
              source?.replaceAll('\n', ' ') ?? '',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style.copyWith(color: Nova.accentInk),
            ),
          ),
        ],
      ),
    );
    if (source == null || widget.onSource == null) {
      return ExcludeSemantics(child: row);
    }
    return Semantics(
      button: true,
      label: '${widget.sourceLabel}: $source',
      excludeSemantics: true,
      onTap: widget.onSource,
      child: InkWell(onTap: widget.onSource, child: row),
    );
  }

  Widget _placeholder() {
    final (icon, color) = _look;
    return ColoredBox(
      color: color.withValues(alpha: Nova.dark ? .12 : .07),
      child: Center(child: Icon(icon, size: 34, color: color)),
    );
  }
}

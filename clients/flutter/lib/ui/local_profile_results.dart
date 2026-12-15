import '../context/owner_gate.dart';
import '../sync/derived_log.dart' show DerivedResults;
import 'dart:async';
import '../persona/persona.dart' show named;
import '../persona/user_name.dart' show addressUser;

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import 'components.dart';
import 'disclosure.dart';
import 'home_tab_icons.dart';
import 'theme.dart';
import 'timeline_page.dart';
import 'timeline_briefs.dart';
import 'profile_tags.dart';
import 'profile_generation_status.dart';
import 'appear_once.dart';
import 'nova_progress_line.dart';
import '../context/profile_generation_coordinator.dart';
import '../connectors/feishu/host.dart';
import '../context/evidence_source.dart';
import '../context/profile_repository.dart';
import '../context/secure_persistence.dart';
import '../context/source_store.dart' show sourceAccessExpiry;
import '../context/local_publication.dart';
import '../context/profile_entries.dart';
import '../photos/photo_evidence_source.dart' show photoOnlyTimelineEntry;
import 'profile/profile_detail_sheet.dart' show ProfileSourceRow;
import 'profile/profile_view.dart' show ProfileItem;
import 'nova_notice.dart';
import 'owner_gate_notice.dart';
import 'pending_delete.dart';
import 'date_words.dart';

/// Readable source messages behind a local profile [item], oldest first.
/// Only references the repository still vouches for are opened.
List<ProfileSourceRow> localProfileSources(
  FeishuHost host,
  Map<String, dynamic>? value,
  ProfileItem item, {
  String language = 'zh',
}) {
  if (value == null || item.refs.isEmpty) return const [];
  String t(String zh, String en) => language == 'zh' ? zh : en;
  final refs = item.refs.toSet().intersection(
    (value['available_evidence_ids'] as List? ?? const []).toSet(),
  );
  final hub = EvidenceHub(host.sources);
  final messages = hub.byIds(
    refs,
  )..sort((a, b) => (a['created_at'] as int).compareTo(b['created_at'] as int));
  return [
    for (final m in messages)
      if (m['text'] is String && (m['text'] as String).trim().isNotEmpty)
        (
          meta: [
            hub.sourceName(m, language),
            () {
              final at = DateTime.fromMillisecondsSinceEpoch(
                m['created_at'] as int,
              );
              return t(dayLabel(at, 'zh'), '${at.year}-${at.month}-${at.day}');
            }(),
            switch (m['relation']) {
              'self' => t('我', 'You'),
              'addressed' => t('直接@你', 'Mentions you'),
              'participant' => t('其他参与者', 'Another participant'),
              'app' => t('应用或机器人', 'App or bot'),
              _ => t('未知', 'Unknown'),
            },
          ].join(' · '),
          text: (m['text'] as String).trim(),
        ),
  ];
}

/// Where a card's material came from, by the sources' own names:
/// 「来自日历」, 「来自对话 · 3 条」, or several names.
String? timelineSourceCaption(EvidenceHub hub, Map entry, String language) {
  final counts = <String, int>{};
  for (final id
      in entry['evidence_ids'] is List
          ? (entry['evidence_ids'] as List).whereType<String>()
          : const <String>[]) {
    final source = isLocalEvidence(id)
        ? id.substring(localEvidencePrefix.length).split(':').first
        : 'feishu';
    final name = hub.sourceName({'source': source}, language);
    counts[name] = (counts[name] ?? 0) + 1;
  }
  if (counts.isEmpty) return null;
  final zh = language == 'zh';
  if (counts.length > 1) {
    return zh ? '来自${counts.keys.join('、')}' : 'From ${counts.keys.join(', ')}';
  }
  final MapEntry(key: name, value: count) = counts.entries.single;
  if (count == 1) return zh ? '来自$name' : 'From $name';
  return zh ? '来自$name · $count 条' : 'From $name · $count';
}

/// To-do candidates added and still inside their undo window.
final todoAdoptions = PendingDelete();

/// Local projection; only individually confirmed candidates enter the Life path.
class LocalProfileResults extends StatelessWidget
    implements
        TimelineBriefSummary,
        TimelineOpeningSource,
        TimelineProgressSource,
        TimelineOwnerInfoSource,
        TimelineTodoHost {
  const LocalProfileResults({
    super.key,
    required this.host,
    required this.publication,
    required this.kind,
    this.repository,
    this.generation,
    this.revision = 0,
    this.language = 'zh',
    this.onOpenConnectors,
    this.connectHint,
    this.emptyHint,
    this.adoptTodo,
    this.onAction,
    this.progress,
    this.avatar,
    this.ownerGate,
    this.derived,
  });

  /// D14: names the device that owns the work while this one is paused.
  final OwnerGate? ownerGate;

  /// space-source-sync §3.3: the owner computer's results, shown read-only
  /// while this device does not do the work itself.
  final DerivedResults? derived;

  /// What the page shows: this device's result or the owner's.
  Map<String, dynamic>? _shown() => repository == null
      ? null
      : shownProfileValue(repository!, ownerGate, derived);

  /// What the run under way last said; with [generation] it puts NearSide's
  /// progress line under the Timeline header.
  final ProfileProgress? progress;

  /// The pet portrait beside the progress line.
  final Widget? avatar;

  /// The existing discuss path: puts a draft in the composer, never sends.
  final void Function(String draft)? onAction;
  final ProfileGenerationCoordinator? generation;
  final FeishuHost host;
  final LocalPublicationContext publication;
  final ProfileRepository? repository;
  final String kind;
  final int revision;
  final String language;
  final VoidCallback? onOpenConnectors;

  /// Why the empty Timeline sends the user to Connectors when the reason is
  /// not the default one (nothing connected yet), e.g. Feishu needs
  /// reconnecting.
  final String? connectHint;

  /// The reason nothing can be shown right now, supplied by the shell so the
  /// empty state names the real cause instead of guessing.
  final String? emptyHint;
  String t(String zh, String en) => language == 'zh' ? zh : en;
  String sourceTime(String value) {
    final date = DateTime.parse(value).toLocal();
    final time =
        '${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
    return t(
      '${dayLabel(date, 'zh', year: true)} $time',
      '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')} $time',
    );
  }

  /// Today's generated brief entries, for the Timeline page's Today header.
  ///
  /// The header must never invent counts: without a loaded repository value
  /// this reports zero and the page simply omits the brief count.
  @override
  int todayBriefCount(DateTime now) {
    // Before the host has opened local state, any stored value is not yet
    // trustworthy for this Space/device; report nothing rather than a guess.
    if (!host.restored) return 0;
    final value = _shown();
    final entries = value?['entries'];
    if (entries is! List) return 0;
    final day = DateTime(now.year, now.month, now.day);
    return entries.whereType<Map>().where((entry) {
      if ((entry['kind'] ?? 'profile') != 'timeline') return false;
      if (entry['brief'] is! Map) return false;
      if (photoOnlyTimelineEntry(entry)) return false;
      final at = timelineEntryDay(entry);
      return at != null &&
          at.year == day.year &&
          at.month == day.month &&
          at.day == day.day;
    }).length;
  }

  /// The saved timeline's opening line, when the local writer produced one.
  @override
  String? timelineOpening() {
    if (!host.restored || kind != 'timeline') return null;
    final opening = addressUser(_shown()?['opening']);
    return opening is String && opening.trim().isNotEmpty
        ? opening.trim()
        : null;
  }

  final Future<Map<String, dynamic>> Function(Map<String, dynamic>, String)?
  adoptTodo;

  @override
  bool get hostsTodos => kind == 'timeline';

  /// Whether the Timeline page shows the progress line for this list.
  bool get _lineShown =>
      kind == 'timeline' && generation != null && progress != null;

  @override
  Widget? timelineProgress() {
    // The owner's results on show: the profile's ⓘ says who updated them
    // and when, and this device's paused round has nothing to add.
    return _lineShown && _shown()?['read_only'] != true
        ? NovaProgressLine(
            generation: generation!,
            progress: progress!,
            language: language,
            avatar: avatar,
            padding: const EdgeInsets.only(bottom: 18),
          )
        : null;
  }

  /// D14 on the Days page: the same ⓘ as the profile's bar, beside the date.
  @override
  Widget? timelineOwnerInfo() {
    final gate = kind == 'timeline' ? ownerGate : null;
    return gate == null
        ? null
        : OwnerGateInfo(gate: gate, derived: derived, language: language);
  }

  /// A round is under way and may still publish cards. Between rounds
  /// (`continuing`) nothing is being written, so no card is promised.
  bool get _writing => generation?.phase == ProfileGenerationPhase.working;

  /// The user's todos and the skeleton of the next card, under any state
  /// the list is in.
  List<Widget> _timelineTail() => [
    if (kind == 'timeline')
      Builder(
        builder: (context) =>
            (TimelineTodos.maybeOf(context)?.rows ?? const []).isEmpty
            ? const SizedBox.shrink()
            : TimelineBriefs(entries: const [], language: language),
      ),
    // Under the todos, as it is under the cards once there are some.
    if (_lineShown && _writing)
      const Padding(
        padding: EdgeInsets.only(left: 26, bottom: 16),
        child: TimelineSkeletonCard(),
      ),
  ];

  @override
  Widget build(BuildContext context) => LocalProfileScope(
    host: host,
    publication: publication,
    repository: repository,
    revision: revision,
    changes: generation,
    ownerGate: ownerGate,
    derived: derived,
    builder: (context, profile, value, loading, failed, retry) =>
        NovaAppearScope(
          // Unknown only until the first read settles; a Space with nothing
          // saved is known to be empty, so its first card is new.
          ids: value != null
              ? [
                  for (final entry in value['entries'] as List)
                    if (entry is Map) timelineCardAppearId(entry),
                ]
              : loading || failed || !host.restored || profile.hasStoredResult
              ? null
              : const <String>[],
          live: _writing,
          child: _results(context, profile, value, loading, failed, retry),
        ),
  );

  Widget _results(
    BuildContext context,
    ProfileRepository profile,
    Map<String, dynamic>? value,
    bool loading,
    bool failed,
    VoidCallback retry,
  ) {
    if (value == null) {
      // A failed local read is its own state; generation status must not hide
      // it, because retrying the read is the only useful action.
      if (failed) return _withTail(_readFailure(context, retry));
      if (!host.restored) return _withTail(_loadingState(context));
      if (profile.hasStoredResult) return _withTail(_blockedNote(context));
      if (generation != null) {
        return _withTail(_emptyStatus());
      }
      if (kind == 'timeline') {
        return _withTail(
          _timelineState(
            context,
            loading: loading,
            failed: failed,
            retry: retry,
          ),
        );
      }
      return _emptyHintState(context);
    }
    // The owner's results are read here, never acted on.
    final readOnly = value['read_only'] == true;
    final entries = _shownEntries(value['entries'] as List, kind);
    if (entries.isEmpty) {
      if (generation != null) return _withTail(_emptyStatus());
      return kind == 'timeline'
          ? _withTail(
              _timelineState(
                context,
                loading: false,
                failed: false,
                retry: retry,
              ),
            )
          : const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: _updatedLine(context, value),
        ),
        if ((loading || failed) &&
            (generation == null ||
                generation!.phase == ProfileGenerationPhase.ready))
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              t(
                loading ? '正在检查更新，先显示上次结果。' : '更新暂时不可用，保留上次结果。',
                loading
                    ? 'Checking for updates. Showing the last result.'
                    : 'Update unavailable. Showing the last result.',
              ),
            ),
          ),
        if (generation != null && !readOnly)
          ProfileGenerationStatus(
            generation: generation!,
            language: language,
            progressShown: _lineShown,
          ),
        for (final section in ['timeline', 'profile', 'todo_candidate'])
          if (entries.any((e) => (e['kind'] ?? 'profile') == section)) ...[
            if (section == 'timeline') ...[
              // Inside the Timeline page the page names this section.
              if (kind == 'all') ListTile(title: Text(t('近况', 'Updates'))),
              TimelineBriefs(
                entries: _shownEntries(
                  value['entries'] as List,
                  kind,
                  section: section,
                ),
                language: language,
                sourceCaption: (entry) => timelineSourceCaption(
                  EvidenceHub(host.sources),
                  entry,
                  language,
                ),
                availableEvidenceIds:
                    value['available_evidence_ids'] as List? ?? [],
                onOpenSources: (entry) => _showSources(context, profile, entry),
                onAction: readOnly ? null : onAction,
                historicalKeys: value['historical_keys'] is List
                    ? value['historical_keys'] as List
                    : const [],
              ),
              if (_lineShown && _writing)
                const Padding(
                  padding: EdgeInsets.only(left: 26, bottom: 16),
                  child: TimelineSkeletonCard(),
                ),
            ] else ...[
              ListTile(
                title: Text(
                  section == 'timeline'
                      ? t('近况', 'Updates')
                      : section == 'todo_candidate'
                      ? t('可能需要做的事', 'Suggested to-dos')
                      : t('个人信息', 'About you'),
                ),
              ),
              for (final entry
                  in entries
                      .where(
                        (e) =>
                            (e['kind'] ?? 'profile') == section &&
                            !(section == 'profile' && _tagged(e)),
                      )
                      .toList()
                    ..sort(
                      (a, b) => '${a['observed_at'] ?? ''}'.compareTo(
                        '${b['observed_at'] ?? ''}',
                      ),
                    ))
                _entry(context, profile, entry, section, value, readOnly),
              if (section == 'profile') _tags(context, profile, entries),
            ],
          ],
        _coverage(context, value),
      ],
    );
  }

  /// With the progress line on the page, the round's state is said there, so
  /// an empty Timeline shows its invitation instead (nothing while a card is
  /// being written: its skeleton stands in).
  Widget _emptyStatus() => kind == 'timeline' && _lineShown
      ? ListenableBuilder(
          listenable: generation!,
          builder: (context, _) => switch (generation!.phase) {
            ProfileGenerationPhase.working => const SizedBox.shrink(),
            ProfileGenerationPhase.continuing ||
            ProfileGenerationPhase.paused ||
            ProfileGenerationPhase.failed ||
            ProfileGenerationPhase.ready => _timelineEmpty(),
            _ => _generationStatus(),
          },
        )
      : _generationStatus();

  /// The empty Timeline: an invitation, with the way to Connectors while no
  /// source feeds it. Todos already fill the section, so it gives way to them.
  Widget _timelineEmpty() => Builder(
    builder: (context) =>
        (TimelineTodos.maybeOf(context)?.rows ?? const []).isNotEmpty
        ? const SizedBox.shrink()
        : EmptyNote(
            key: const ValueKey('timeline.empty'),
            onOpenConnectors != null
                ? connectHint ??
                      t(
                        named('连上日历，NearSide 会把你最近在忙的事整理到这里。'),
                        named(
                          'Connect your calendar, and NearSide will gather what you’ve been up to here.',
                        ),
                      )
                : t(
                    named('和 NearSide 聊聊、记下日程，整理好的近况会出现在这里。'),
                    named(
                      'Chat with NearSide or add events, and your recent updates will show up here.',
                    ),
                  ),
            title: t('这里还空空如也', 'Nothing here yet'),
            glyph: DayArcIcon(color: Nova.tertiary, size: 34),
            actions: [
              if (onOpenConnectors case final open?)
                (label: t('去连接', 'Connect'), onPressed: open),
            ],
          ),
  );

  Widget _generationStatus() => ProfileGenerationStatus(
    generation: generation!,
    language: language,
    empty: true,
    emptyLabel: kind == 'profile'
        ? t('暂时没有可确认的个人信息', 'No confirmed personal information yet')
        : t('暂时没有可确认的近况', 'No confirmed updates yet'),
    waitingHint: emptyHint,
    onOpenConnectors: onOpenConnectors,
    progressShown: _lineShown,
  );

  Widget _withTail(Widget state) => kind != 'timeline'
      ? state
      : Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [state, ..._timelineTail()],
        );

  Widget _readFailure(BuildContext context, VoidCallback retry) => Padding(
    padding: const EdgeInsets.only(bottom: 24),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          t('无法读取此前生成的资料', 'Could not read your saved results'),
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            height: 1.5,
          ),
        ),
        TextButton(
          style: TextButton.styleFrom(padding: EdgeInsets.zero),
          onPressed: retry,
          child: Text(t('重试', 'Retry')),
        ),
      ],
    ),
  );

  // Deliberately static: some screens are built before the host is opened, and
  // an indeterminate indicator would animate forever if it never is.
  Widget _loadingState(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 24),
    child: Text(
      t('正在读取本机资料…', 'Opening local data…'),
      style: TextStyle(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
        height: 1.5,
      ),
    ),
  );

  /// Stored data exists but was produced for another Space, device or identity.
  Widget _blockedNote(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 24),
    child: Text(
      t(
        '此设备此前生成的资料无法显示。它们属于其他账号或设备；重新连接或切回原空间后可能恢复。',
        'Saved results on this device cannot be shown here. They belong to another account or device; reconnect or switch back to the original Space to restore them.',
      ),
      style: TextStyle(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
        height: 1.5,
      ),
    ),
  );

  /// One small grey line: when the shown result was made, with an ⓘ that
  /// explains a saved or partial result.
  Widget _updatedLine(BuildContext context, Map value) {
    final generated = value['generated_at'] is String
        ? DateTime.tryParse(value['generated_at'] as String)?.toLocal()
        : null;
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final label = generated == null
        ? t('此前成功整理的内容', 'Saved results')
        : generated.year == now.year &&
              generated.month == now.month &&
              generated.day == now.day
        ? t(
            '${two(generated.hour)}:${two(generated.minute)} 更新',
            'Updated ${two(generated.hour)}:${two(generated.minute)}',
          )
        : t(
            '${dayLabel(generated, 'zh')} 更新',
            'Updated ${const ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'][generated.month - 1]} ${generated.day}',
          );
    final historical = value['historical'] == true;
    final partial =
        value['partial'] == true ||
        (value['incomplete_batches'] as int? ?? 0) > 0;
    final note = [
      if (historical)
        t('其中有些是之前整理的结果', 'Some of this comes from an earlier run'),
      if (partial) t('有部分消息还没整理进来', 'Some messages are not included yet'),
    ].join(t('；', '; '));
    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        Flexible(
          child: Text(
            label,
            key: const ValueKey('timeline-updated-label'),
            textAlign: TextAlign.end,
            style: TextStyle(color: Nova.tertiary, fontSize: 12),
          ),
        ),
        if (note.isNotEmpty)
          InkWell(
            key: const ValueKey('timeline-updated-info'),
            borderRadius: BorderRadius.circular(999),
            onTap: () => NovaFloatingNotice.show(context, title: note),
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Icon(LucideIcons.info, size: 13, color: Nova.tertiary),
            ),
          ),
      ],
    );
  }

  Widget _emptyHintState(BuildContext context) {
    if (emptyHint == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            emptyHint!,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              height: 1.5,
            ),
          ),
          if (onOpenConnectors != null)
            TextButton(
              style: TextButton.styleFrom(padding: EdgeInsets.zero),
              onPressed: onOpenConnectors,
              child: Text(t('打开连接器', 'Open connectors')),
            ),
        ],
      ),
    );
  }

  Widget _coverage(BuildContext context, Map<String, dynamic> value) {
    final coverage = value['coverage'];
    final notes = <String>[
      if (value['historical'] == true)
        t(
          '这是上次整理的结果，可能尚未包含后续变化。',
          'These saved results may not include later changes.',
        ),
      if (value['partial'] == true)
        t(
          '还有部分内容待整理，后续进展可能尚未包含。',
          'Some content remains to be organized. Later developments may be missing.',
        ),
      if ((value['incomplete_batches'] as int? ?? 0) > 0)
        t(
          '部分内容无法与原文核对，未显示，近况可能不完整。',
          'Some content could not be checked against the original messages and is not shown. Updates may be incomplete.',
        ),
      if (coverage is Map)
        t(
          '已整理 ${coverage['validated_observation_records'] ?? '未知'} / ${coverage['eligible_records'] ?? '未知'} 条消息，最终参考 ${coverage['final_original_records'] ?? '未知'} 条原文。还有 ${coverage['unobserved_records'] ?? '未知'} 条待整理。',
          '${coverage['validated_observation_records'] ?? 'Unknown'} / ${coverage['eligible_records'] ?? 'unknown'} messages reviewed; ${coverage['final_original_records'] ?? 'unknown'} originals used in the result. ${coverage['unobserved_records'] ?? 'Unknown'} messages remain.',
        ),
    ];
    if (notes.isEmpty) return const SizedBox.shrink();
    return NovaDisclosure(
      childrenPadding: const EdgeInsets.only(bottom: 16),
      title: Text(
        t('整理范围', 'Review coverage'),
        style: TextStyle(
          fontSize: 13,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
      children: [
        for (final note in notes)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              note,
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                fontSize: 13,
                height: 1.5,
              ),
            ),
          ),
      ],
    );
  }

  Widget _timelineState(
    BuildContext context, {
    required bool loading,
    required bool failed,
    required VoidCallback retry,
  }) => !loading && !failed
      ? _timelineEmpty()
      : Padding(
          padding: const EdgeInsets.only(bottom: 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (loading) ...[
                const LinearProgressIndicator(minHeight: 2),
                const SizedBox(height: 12),
                Text(
                  t('正在加载近况…', 'Loading updates…'),
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ] else ...[
                Text(
                  t('暂时无法加载近况', 'Could not load updates'),
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    height: 1.5,
                  ),
                ),
                TextButton(onPressed: retry, child: Text(t('重试', 'Retry'))),
              ],
            ],
          ),
        );

  String _spaceId() {
    try {
      return publication.spaceId;
    } catch (_) {
      return '';
    }
  }

  /// Keyword and interest sections with structured items render as chips.
  static bool _tagged(Map entry) =>
      (entry['key'] == 'keywords' || entry['key'] == 'interests') &&
      entry['items'] is List;

  Widget _tags(
    BuildContext context,
    ProfileRepository profile,
    List<Map> entries,
  ) {
    Map? section(String key) =>
        entries.where((e) => e['key'] == key && _tagged(e)).firstOrNull;
    List<Map<String, dynamic>> items(String key) {
      final entry = section(key) == null ? const [] : [section(key)!];
      if (entry.isEmpty) return const [];
      final raw = (entry.first['items'] as List)
          .whereType<Map>()
          .map(Map<String, dynamic>.from)
          .toList();
      return newestProfileItems(raw).take(profileDisplayCaps[key]!).toList();
    }

    final keywords = profileKeywordItems(items('keywords'));
    final interests = profileInterestItems(items('interests'));
    if (keywords.isEmpty && interests.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      child: ProfileTags(
        // One visit time per Space and source identity.
        scope: 'local.${_spaceId()}.${host.sources.identity ?? ''}',
        keywords: keywords,
        interests: interests,
        language: language,
        onKeywordSources: section('keywords') == null
            ? null
            : () => _showSources(context, profile, section('keywords')!),
        onInterestSources: section('interests') == null
            ? null
            : () => _showSources(context, profile, section('interests')!),
        // The section's own key and text keep the dialog's freshness check;
        // the references narrow it to this interest.
        onInterestSourcesFor: section('interests') == null
            ? null
            : (item) => _showSources(context, profile, {
                ...section('interests')!,
                'evidence_ids': item['refs'],
              }),
      ),
    );
  }

  Widget _entry(
    BuildContext context,
    ProfileRepository profile,
    Map entry,
    String section,
    Map<String, dynamic> value,
    bool readOnly,
  ) => ListTile(
    contentPadding: section == 'timeline'
        ? const EdgeInsets.symmetric(vertical: 10)
        : null,
    title: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (section == 'profile') ...[
          Text(
            profileSectionLabels[entry['key']] ?? t('个人信息', 'About you'),
            style: Theme.of(context).textTheme.labelLarge,
          ),
          const SizedBox(height: 8),
        ],
        Text(
          entry['text'] as String,
          style: section == 'timeline'
              ? const TextStyle(fontSize: 16, height: 1.55)
              : null,
        ),
      ],
    ),
    subtitle: section == 'timeline'
        ? Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    Text(
                      t(
                        '更新依据 · ${sourceTime(entry['observed_at'])}',
                        'Based on messages · ${sourceTime(entry['observed_at'])}',
                      ),
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                        fontSize: 13,
                      ),
                    ),
                    Text(
                      t(
                        '查看 ${(entry['evidence_ids'] as List).length} 条原文 ›',
                        'View ${(entry['evidence_ids'] as List).length} source messages ›',
                      ),
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.primary,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          )
        : Text(
            section == 'todo_candidate'
                ? t(
                    '${sourceTime(entry['observed_at'])} 的消息 · 来自 ${(entry['evidence_ids'] as List).length} 条消息',
                    'Messages from ${sourceTime(entry['observed_at'])} · ${(entry['evidence_ids'] as List).length} messages',
                  )
                : t(
                    '来自 ${(entry['evidence_ids'] as List).length} 条${section == 'profile' ? '相关' : ''}消息',
                    'From ${(entry['evidence_ids'] as List).length} messages',
                  ),
          ),
    trailing: section == 'todo_candidate' && adoptTodo != null && !readOnly
        ? ListenableBuilder(
            listenable: todoAdoptions,
            builder: (context, _) {
              final key = entry['key'] as String;
              final added = todoAdoptions.isHidden(
                '${identityHashCode(profile)}:$key',
              );
              return TextButton(
                onPressed: value['historical'] == true || added
                    ? null
                    : () => _adopt(context, profile, entry, key),
                child: Text(
                  added ? t('已加入', 'Added') : t('加入待办', 'Add to to-dos'),
                ),
              );
            },
          )
        : null,
    onTap: () => _showSources(context, profile, entry),
  );

  /// Shows as added at once; written (and synced) after the undo window.
  void _adopt(
    BuildContext context,
    ProfileRepository profile,
    Map entry,
    String key,
  ) {
    final mutate = adoptTodo!;
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    // Keys repeat across Spaces: the pending one names whose profile.
    final pending = '${identityHashCode(profile)}:$key';
    todoAdoptions.delete(pending, () async {
      try {
        if (!host.ready) throw StateError('connector_unavailable');
        await profile.adoptTodo(
          key,
          expectedText: entry['text'] as String,
          mutate: mutate,
        );
      } catch (_) {
        if (overlay != null && overlay.mounted) {
          NovaFloatingNotice.showIn(
            overlay,
            title: t(
              '没能加入待办，请确认原文仍可访问后重试。',
              'Could not add to to-dos. Check that the source messages are still available and retry.',
            ),
            tone: NovaNoticeTone.error,
          );
        }
        rethrow;
      }
    });
    todoAdoptions.showUndo(
      context,
      key: pending,
      title: t('已加入待办', 'Added to to-dos'),
      language: language,
      icon: LucideIcons.listPlus,
    );
  }

  Future<void> _showSources(
    BuildContext context,
    ProfileRepository profile,
    Map entry,
  ) => showCupertinoDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (_) => LocalProfileScope(
      host: host,
      publication: publication,
      repository: profile,
      revision: revision,
      ownerGate: ownerGate,
      derived: derived,
      builder: (dialogContext, _, current, loading, failed, retry) {
        final available =
            current != null &&
            (current['entries'] as List).any(
              (e) => e['key'] == entry['key'] && e['text'] == entry['text'],
            );
        final refs = (entry['evidence_ids'] as List).toSet().intersection(
          (current?['available_evidence_ids'] as List? ?? []).toSet(),
        );
        final messages = available
            ? EvidenceHub(host.sources).byIds(refs)
            : <Map<String, dynamic>>[];
        messages.sort(
          (a, b) => (a['created_at'] as int).compareTo(b['created_at'] as int),
        );
        return CupertinoAlertDialog(
          title: Text(t('聊天原文', 'Source messages')),
          // The dialog scrolls its own content.
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (loading)
                Text(t('正在加载原文…', 'Loading source messages…'))
              else if (failed) ...[
                Text(
                  t(
                    '暂时无法加载原文，请重试。',
                    'Could not load source messages. Please retry.',
                  ),
                ),
                CupertinoButton(
                  onPressed: retry,
                  child: Text(t('重试', 'Retry')),
                ),
              ],
              for (final m in messages) ...[
                Text(
                  '${sourceTime(DateTime.fromMillisecondsSinceEpoch(m['created_at']).toIso8601String())} · ${switch (m['relation']) {
                    'self' => t('我', 'You'),
                    'addressed' => t('直接@你', 'Directly mentions you'),
                    'participant' => t('其他参与者', 'Another participant'),
                    'app' => t('应用或机器人', 'App or bot'),
                    _ => t('未知', 'Unknown'),
                  }}',
                ),
                SelectableText(
                  m['text'] as String? ?? t('正文不可用', 'Message unavailable'),
                ),
                const Divider(),
              ],
            ],
          ),
          actions: [
            CupertinoDialogAction(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(t('关闭', 'Close')),
            ),
          ],
        );
      },
    ),
  );
}

/// Opens the local profile repository and rebuilds when its owner, sources,
/// consent or the generator change; shared by every local profile view.
class LocalProfileScope extends StatefulWidget {
  const LocalProfileScope({
    super.key,
    required this.host,
    required this.publication,
    required this.builder,
    this.repository,
    required this.revision,
    this.changes,
    this.ownerGate,
    this.derived,
  });
  final FeishuHost host;

  /// With [derived]: while this device does not do the work, the owner's
  /// results stand in for its own (space-source-sync §3.3).
  final OwnerGate? ownerGate;
  final DerivedResults? derived;
  final LocalPublicationContext publication;
  final ProfileRepository? repository;
  final int revision;
  final Listenable? changes;
  final Widget Function(
    BuildContext,
    ProfileRepository,
    Map<String, dynamic>?,
    bool,
    bool,
    VoidCallback,
  )
  builder;
  @override
  State<LocalProfileScope> createState() => _LocalProfileScopeState();
}

class _LocalProfileScopeState extends State<LocalProfileScope> {
  late ProfileRepository profile = _repository();
  ProfileRepository _repository() =>
      widget.repository ??
      ProfileRepository(
        SecureContextPersistence('nova.profile.local.v1'),
        widget.publication,
        widget.host.sources,
      );
  Timer? expiry;
  bool loaded = false;
  bool failed = false;
  int readGeneration = 0;
  Object? _lastScope;

  /// The result [expiry] was set for.
  Map<String, dynamic>? _expiryOf;
  Object get _scope => (
    profile.revision,
    widget.host.sources.revision,
    widget.host.sources.processingRevision,
    widget.host.sources.identity,
    widget.host.sources.generation,
    widget.host.restored,
    widget.host.ready,
    widget.publication.canPublish,
    widget.changes is ProfileGenerationCoordinator
        ? (widget.changes as ProfileGenerationCoordinator).phase
        : null,
  );
  @override
  void initState() {
    super.initState();
    widget.host.addListener(_changed);
    widget.publication.addListener(_changed);
    widget.changes?.addListener(_changed);
    widget.ownerGate?.addListener(_expired);
    widget.derived?.addListener(_expired);
    unawaited(_open());
  }

  Future<void> _open() async {
    final generation = ++readGeneration;
    if (mounted) {
      setState(() {
        loaded = false;
        failed = false;
      });
    }
    try {
      await profile.open();
    } catch (_) {
      if (mounted && generation == readGeneration) {
        setState(() {
          loaded = true;
          failed = true;
        });
      }
      return;
    }
    if (mounted && generation == readGeneration) {
      setState(() => loaded = true);
    }
  }

  @override
  void didUpdateWidget(covariant LocalProfileScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.changes != oldWidget.changes) {
      oldWidget.changes?.removeListener(_changed);
      widget.changes?.addListener(_changed);
    }
    if (widget.ownerGate != oldWidget.ownerGate) {
      oldWidget.ownerGate?.removeListener(_expired);
      widget.ownerGate?.addListener(_expired);
    }
    if (widget.derived != oldWidget.derived) {
      oldWidget.derived?.removeListener(_expired);
      widget.derived?.addListener(_expired);
    }
    if (widget.repository != oldWidget.repository) {
      profile = _repository();
      unawaited(_open());
    } else if (widget.revision != oldWidget.revision) {
      unawaited(_open());
    }
  }

  void _changed() {
    if (!mounted || _lastScope == _scope) return;
    setState(() => _lastScope = _scope);
  }

  void _expired() {
    // Look up the next deadline again, even if the result stays the same:
    // a citation that was already gone may have been the one that fired.
    _expiryOf = null;
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    _lastScope = _scope;
    // Saved results are readable once local state is opened, even while the
    // Feishu connector itself is unconfigured or unauthorized.
    final value = widget.host.restored
        ? shownProfileValue(profile, widget.ownerGate, widget.derived)
        : null;
    // The next citation to expire, looked up again only when the result
    // changed: the result is kept as long as its sources are unchanged.
    if (!identical(value, _expiryOf)) {
      _expiryOf = value;
      expiry?.cancel();
      expiry = null;
      if (value != null) {
        final now = widget.host.sources.now();
        final refs = (value['entries'] as List)
            .expand((e) => e['evidence_ids'] as List)
            .toSet();
        final dates =
            widget.host.sources
                .messagesByEvidenceIds(refs)
                .map((m) => sourceAccessExpiry(m).millisecondsSinceEpoch)
                .where((deadline) => deadline > now.millisecondsSinceEpoch)
                .toList()
              ..sort();
        if (dates.isNotEmpty) {
          final end = DateTime.fromMillisecondsSinceEpoch(
            dates.first,
          ).add(const Duration(milliseconds: 1));
          expiry = Timer(end.difference(now), _expired);
        }
      }
    }
    return widget.builder(
      context,
      profile,
      value,
      !loaded,
      failed,
      () => unawaited(_open()),
    );
  }

  @override
  void dispose() {
    expiry?.cancel();
    widget.host.removeListener(_changed);
    widget.publication.removeListener(_changed);
    widget.changes?.removeListener(_changed);
    widget.ownerGate?.removeListener(_expired);
    widget.derived?.removeListener(_expired);
    super.dispose();
  }
}

/// The entries a page shows, per stored list: the repository keeps one
/// result until its sources change, so the same list comes back build after
/// build and the cards below it can keep what they worked out from it.
final _entriesShown = Expando<Map<String, List<Map>>>('entries shown');

List<Map> _shownEntries(List stored, String kind, {String? section}) {
  final lists = _entriesShown[stored] ??= {};
  return lists['$kind|$section'] ??= [
    for (final e in stored.cast<Map>())
      if ((kind == 'all' || (e['kind'] ?? 'profile') == kind) &&
          !photoOnlyTimelineEntry(e) &&
          (section == null || e['kind'] == section))
        e,
  ];
}

/// [ProfileRepository.displayValue] for this device as [gate] sees it;
/// without a gate the device is alone and shows its own result.
Map<String, dynamic>? shownProfileValue(
  ProfileRepository profile,
  OwnerGate? gate,
  DerivedResults? derived,
) => gate == null
    ? profile.value
    : profile.displayValue(
        derived: derived,
        ownerDevice: gate.ownerDevice(),
        ownerName: gate.ownerName(),
        ownsHere: gate.ownsHere,
        runHere: gate.runHere,
      );

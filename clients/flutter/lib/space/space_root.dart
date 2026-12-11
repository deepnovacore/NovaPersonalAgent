import '../agent_core/schedule_wake.dart';
import '../dev/demo_seed.dart';
import '../ui/dev_test_cases.dart' show devToolsEnabled;
import 'space_language.dart';
export 'space_language.dart' show spacePlatformLanguage;
import '../persona/persona.dart';
import '../ui/home_widgets.dart';
import '../experience/persona.dart';
import '../services/preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../experience/onboarding.dart';
import '../experience/get_started.dart';
import '../experience/meet_assistant.dart';
import '../experience/experience_session.dart';
import '../experience/experience_code_dialog.dart';
import 'dart:async';
import 'dart:io' show Directory;
import '../ui/join_space_page.dart' as join_page;
import '../sync/space_sync.dart' show SpaceSync, KeychainBindingStore;
import 'push_client.dart' show SpacePush;
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../ui/components.dart';
import '../ui/theme.dart';
import 'space_storage.dart';
import 'native_scope.dart';
import 'space_leave.dart';
import 'space_samples.dart';
import '../ui/nova_notice.dart';
import '../ui/pending_delete.dart';
import '../ui/motion.dart';

/// The App language preference, falling back to the platform language.
Future<String> spaceSavedLanguage() => savedAppLanguage();

/// A fingerprint in fours, the way the computer shows it, so the two can be
/// compared by eye.
String fingerprintGroups(String value) =>
    value.replaceAllMapped(RegExp('.{4}(?=.)'), (match) => '${match[0]} ');

class SpaceRoot extends StatefulWidget {
  const SpaceRoot({
    super.key,
    this.catalog,
    required this.standalonePageBuilder,
    this.joinSpace = openJoinSpace,
  });
  final SpaceCatalog? catalog;
  final Widget Function(SpaceRecord, VoidCallback) standalonePageBuilder;

  /// Scan-to-join (board A ③); injected by tests.
  final JoinSpace joinSpace;
  @override
  State<SpaceRoot> createState() => _SpaceRootState();
}

class _SpaceRootState extends State<SpaceRoot> {
  late final catalog = widget.catalog ?? SpaceCatalog();
  String? error;
  bool experienceUnavailable = false;
  bool _widgetsCleared = false;
  final _leave = SpaceLeave();

  /// Whether Get started was already shown (or a Space already existed); null
  /// until read.
  bool? _startedBefore;

  /// Latched on first build: a first run with no Space shows Get started until
  /// the person leaves it, even once the Space it creates is selected.
  bool? _getStarted;

  /// The Space that was open when the chooser was reached by "switch", so the
  /// chooser can offer the way back. Null on first launch.
  String? _previousId;

  Future<void> nativeScope = Future.value();
  String language = spacePlatformLanguage();
  String t(String zh, String en) => language == 'zh' ? zh : en;
  @override
  void initState() {
    super.initState();
    unawaited(
      spaceSavedLanguage().then((value) {
        if (mounted) setState(() => language = value);
      }),
    );
    unawaited(
      getStartedDone().then((value) {
        if (mounted) setState(() => _startedBefore = value);
      }),
    );
    catalog.addListener(_changed);
    _booked = catalog.selectedId;
    unawaited(
      catalog
          .open()
          .then((_) => unawaited(leaveDeletedSpaces(catalog)))
          .catchError((Object e) {
            if (mounted) setState(() => error = '$e');
          }),
    );
    _resume = AppLifecycleListener(
      onResume: () {
        if (catalog.ready) unawaited(leaveDeletedSpaces(catalog));
      },
    );
    unawaited(
      ExperiencePersona.loadManifest()
          .then((_) {
            if (mounted) setState(() {});
          })
          .catchError((Object _) {
            if (mounted) setState(() => experienceUnavailable = true);
          }),
    );
  }

  /// The Space whose shell may have booked reminders (15 §3.5).
  String? _booked;
  Future<void> _scopeTail = Future.value();
  void _changed() {
    final selected = catalog.selected;
    // Another Space, or the chooser: the last one's task reminders go. Sent
    // now, so the platform (which takes calls in order and books one set at a
    // time) has it before anything the next Space's shell books.
    if (_booked != null && _booked != catalog.selectedId) {
      unawaited(ScheduleWake.remind(const [], clear: true));
    }
    // Transitions run in selection order, so a slow one never lands last.
    final next = _scopeTail.then((_) => SpaceNativeScope.activate(selected));
    _scopeTail = next.catchError((Object _) {});
    nativeScope = next;
    _booked = catalog.selectedId;
    if (catalog.spaces.isNotEmpty) unawaited(markGetStartedDone());
    if (catalog.selectedId != null ||
        !catalog.visibleSpaces.any((v) => v.id == _previousId)) {
      _previousId = null;
    }
    if (mounted) setState(() {});
  }

  /// Leaves the current Space, asking first when that cuts something short.
  /// False when the user stays.
  Future<bool> _requestSelect(String? id) async {
    if (!await _confirmLeave()) return false;
    if (id == null) _previousId = catalog.selectedId;
    _closePages();
    await catalog.select(id, ignoreMissing: true);
    return true;
  }

  /// A widget showed Space [id]: opens it if it is still one a widget may
  /// show. False when it is gone or the user stays where they are.
  Future<bool> _openForWidget(String id) async {
    if (!catalog.spaces.any((s) => s.id == id && _widgetSpace(s))) {
      return false;
    }
    if (catalog.selectedId == id) return true;
    return _requestSelect(id);
  }

  static bool _widgetSpace(SpaceRecord s) =>
      s.mode == SpaceMode.standalone && s.personaId == null;

  /// A seeded demo Space (developer builds): its files are written before
  /// the catalog selects it, so no store opens on an empty snapshot first.
  Future<bool> _openSeeded(
    SpaceRecord space,
    Future<void> Function() prepare,
  ) async {
    if (!await _confirmLeave()) return false;
    try {
      await prepare();
      _closePages();
      await catalog.add(space);
    } catch (_) {
      // Nothing points at the new directory yet; leave no orphan behind.
      try {
        await DemoSeed.cleanup(space);
      } catch (_) {}
      try {
        await (await SpaceStorage.directory(
          space: space,
        )).delete(recursive: true);
      } catch (_) {}
      rethrow;
    }
    return true;
  }

  Widget _demoSeeds(Widget child) =>
      devToolsEnabled ? DemoSeedScope(open: _openSeeded, child: child) : child;

  /// Pages pushed from the Space being left (its settings, 「定制你的伙伴」)
  /// go with it rather than outliving its stores.
  void _closePages() {
    if (mounted) Navigator.maybeOf(context)?.popUntil((route) => route.isFirst);
  }

  /// Whether leaving the current Space may go ahead; asks only when that
  /// cuts something short.
  Future<bool> _confirmLeave() async {
    final loss = _leave.loss;
    if (loss != null) {
      final choice = await showNovaActions(
        context,
        language: language,
        title: loss,
        actions: [
          (
            value: 'leave',
            label: t('离开这个空间', 'Leave this Space'),
            destructive: true,
          ),
        ],
      );
      final leave = choice == 'leave';
      if (leave != true || !mounted) return false;
    }
    // Deletes still in their undo window belong to the Space being left.
    await PendingDelete.flushAll();
    return mounted;
  }

  /// The sample people, opened from a Space's 「定制你的伙伴」.
  SpaceSamples? get _samples =>
      experienceUnavailable || ExperiencePersona.choices.isEmpty
      ? null
      : (page) => unawaited(
          Navigator.of(page).push(
            novaRoute<void>(
              (_) => ExperienceChooser(
                catalog: catalog,
                language: language,
                leave: _confirmLeave,
              ),
            ),
          ),
        );

  late final AppLifecycleListener _resume;

  @override
  void dispose() {
    _resume.dispose();
    catalog.removeListener(_changed);
    if (widget.catalog == null) catalog.dispose();
    super.dispose();
  }

  void _finishGetStarted() {
    if (mounted) setState(() => _getStarted = false);
  }

  /// Creates the first Space with the chosen assistant, then applies it.
  Future<void> _createFirstSpace(PersonaPreset preset, String name) async {
    final space = SpaceRecord(
      id: newSpaceId(),
      name: defaultSpaceName(catalog, language),
      mode: SpaceMode.standalone,
      device: newSpaceId(),
    );
    await catalog.add(space);
    await markGetStartedDone();
    await applyPresetToNewSpace(preset, name, language);
  }

  /// Scan to join another device's Space (board A ①/④): a fresh standalone
  /// Space receives the join; it enters the catalog only once the join
  /// succeeded, with the default assistant and no naming step. [replace] is
  /// the retired client Space the upgrade guide leaves behind.
  Future<bool> _scanToJoin(BuildContext context, {SpaceRecord? replace}) =>
      scanToJoinSpace(
        context,
        catalog: catalog,
        language: language,
        join: widget.joinSpace,
        replace: replace,
      );

  /// Upgrade guide (board A ④), second choice: a standalone Space on this
  /// phone in place of the retired client one.
  Future<void> _standaloneInstead(SpaceRecord old) async {
    final preset = publicPersonaPresets.first;
    final space = SpaceRecord(
      id: newSpaceId(),
      name: defaultSpaceName(catalog, language),
      mode: SpaceMode.standalone,
      device: newSpaceId(),
    );
    await catalog.add(space);
    await catalog.removeSpace(old.id);
    await catalog.select(space.id);
    await applyPresetToNewSpace(
      preset,
      presetName(preset, language),
      language,
      persona: false,
    );
  }

  Widget _getStartedFlow() => Builder(
    builder: (flowContext) => GetStartedFlow(
      language: language,
      onCreate: _createFirstSpace,
      onScanToJoin: () => unawaited(() async {
        if (await _scanToJoin(flowContext)) _finishGetStarted();
      }()),
      onExperienceCode: (context) async {
        final session = ExperienceSession();
        try {
          return await showExperienceCodeDialog(
            context,
            session: session,
            language: language,
          );
        } finally {
          session.dispose();
        }
      },
      onApiKey: () {
        GetStartedHandoff.pending.value = GetStartedHandoff.apiKey;
        _finishGetStarted();
      },
      onLocalModel: () {
        GetStartedHandoff.pending.value = GetStartedHandoff.localModel;
        _finishGetStarted();
      },
      onFinish: _finishGetStarted,
    ),
  );

  /// Getting started, the chooser and a Space crossfade into one another
  /// (board ios-motion-1211, moment 10). An open Space never fades out: a
  /// shell left running through the fade could tear down what the next
  /// Space's shell just set up (shared handlers), so leaving one cuts to
  /// what comes next, as before.
  @override
  Widget build(BuildContext context) {
    final (stage, page) = _stage();
    if (_lastStage == 'space' && stage != 'space') _cuts++;
    _lastStage = stage;
    return KeyedSubtree(
      key: ValueKey(_cuts),
      child: NovaSwitcher(
        style: NovaSwitch.fade,
        duration: NovaMotion.page,
        child: KeyedSubtree(key: ValueKey(stage), child: page),
      ),
    );
  }

  /// The stage last shown, and how many times an open Space was left: each
  /// remounts the switcher so the shell leaves the tree at once.
  String? _lastStage;
  int _cuts = 0;

  (String, Widget) _stage() {
    if (error != null) {
      return (
        'error',
        Scaffold(
          body: Center(
            child: Text(
              t(
                '这个空间打不开。\n详情：$error',
                'This Space won’t open.\nDetails: $error',
              ),
            ),
          ),
        ),
      );
    }
    if (!catalog.ready) {
      return (
        'loading',
        const Scaffold(body: Center(child: CircularProgressIndicator())),
      );
    }
    if (_startedBefore == null) {
      return (
        'loading',
        const Scaffold(body: Center(child: CircularProgressIndicator())),
      );
    }
    _getStarted ??= !_startedBefore! && catalog.spaces.isEmpty;
    if (_getStarted!) return ('getStarted', _getStartedFlow());
    // Widgets may be pinned to these; any other Space's data leaves them.
    unawaited(
      HomeWidgets.syncSpaces([
        for (final s in catalog.spaces)
          if (_widgetSpace(s)) (id: s.id, name: s.name),
      ]),
    );
    final active = catalog.selected;
    final selected =
        active?.personaId != null &&
            !ExperiencePersona.choices.any((p) => p.id == active!.personaId)
        ? null
        : active;
    if (selected == null) {
      // No Space is open (none chosen yet, or the open one was removed):
      // what the widgets show of the last one goes too.
      if (!_widgetsCleared) {
        _widgetsCleared = true;
        unawaited(HomeWidgets.clear());
      }
      return (
        'chooser',
        _SpaceChooser(
          catalog: catalog,
          joinSpace: widget.joinSpace,
          experienceUnavailable: experienceUnavailable,
          onBack: _previousId == null
              ? null
              : () =>
                    unawaited(catalog.select(_previousId, ignoreMissing: true)),
        ),
      );
    }
    if (selected.mode == SpaceMode.standalone) {
      _widgetsCleared = false;
    } else if (!_widgetsCleared) {
      // A Space that only guides an upgrade shows nothing on the widgets.
      _widgetsCleared = true;
      unawaited(HomeWidgets.clear());
    }
    return (
      'space',
      Column(
        children: [
          Expanded(
            child: FutureBuilder<void>(
              future: nativeScope,
              builder: (context, result) {
                if (result.hasError) {
                  return Center(
                    child: Text(
                      t(
                        '无法切换设备空间：${result.error}',
                        'Could not switch device space: ${result.error}',
                      ),
                    ),
                  );
                }
                if (result.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }
                return HomeWidgetSpaces(
                  open: _openForWidget,
                  child: SpaceLeaveScope(
                    leave: _leave,
                    child: SpaceSamplesScope(
                      open: _samples,
                      child: _demoSeeds(
                        KeyedSubtree(
                          key: ValueKey(selected.id),
                          child: selected.mode == SpaceMode.standalone
                              ? widget.standalonePageBuilder(
                                  selected,
                                  () => unawaited(_requestSelect(null)),
                                )
                              : SpaceUpgradeGuide(
                                  language: language,
                                  onScan: (context) =>
                                      _scanToJoin(context, replace: selected),
                                  onStandalone: () =>
                                      _standaloneInstead(selected),
                                  onSwitchSpace: () =>
                                      unawaited(_requestSelect(null)),
                                ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Opens the join flow for a fresh standalone Space.
typedef JoinSpace =
    Future<Object?> Function(
      BuildContext context, {
      required String language,
      required String localSpace,
      required Directory directory,
    });

Future<Object?> openJoinSpace(
  BuildContext context, {
  required String language,
  required String localSpace,
  required Directory directory,
}) => join_page.openJoinSpace(
  context,
  language: language,
  localSpace: localSpace,
  directory: directory,
);

/// Scan another device's QR into a new standalone Space (board A ③). The
/// Space is added only once the join came back; it takes the default
/// assistant without the naming step. [replace], the retired client Space the
/// upgrade guide stands in for, leaves the catalog on success. True when
/// joined.
Future<bool> scanToJoinSpace(
  BuildContext context, {
  required SpaceCatalog catalog,
  required String language,
  required JoinSpace join,
  SpaceRecord? replace,
}) async {
  final space = SpaceRecord(
    id: newSpaceId(),
    name: defaultSpaceName(catalog, language),
    mode: SpaceMode.standalone,
    device: newSpaceId(),
  );
  final directory = await SpaceStorage.directory(space: space);
  if (!context.mounted) return false;
  final joined = await join(
    context,
    language: language,
    localSpace: space.id,
    directory: directory,
  );
  if (joined == null) return false;
  // Only a first Space sets the assistant; later ones keep the one in use.
  final first = catalog.spaces.isEmpty;
  await catalog.add(space);
  if (replace != null) {
    await catalog.removeSpace(replace.id);
    await catalog.select(space.id);
  }
  await markGetStartedDone();
  final preset = publicPersonaPresets.first;
  await applyPresetToNewSpace(
    preset,
    presetName(preset, language),
    language,
    persona: first,
  );
  return true;
}

/// Board A ④: a Space still stored in the retired client mode. Shown in its
/// place until the person picks one of the two ways on.
class SpaceUpgradeGuide extends StatefulWidget {
  const SpaceUpgradeGuide({
    super.key,
    required this.language,
    required this.onScan,
    required this.onStandalone,
    required this.onSwitchSpace,
  });
  final String language;
  final Future<bool> Function(BuildContext context) onScan;
  final Future<void> Function() onStandalone;
  final VoidCallback onSwitchSpace;
  @override
  State<SpaceUpgradeGuide> createState() => _SpaceUpgradeGuideState();
}

class _SpaceUpgradeGuideState extends State<SpaceUpgradeGuide> {
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;
  bool busy = false;

  Future<void> _run(Future<void> Function() work) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await work();
    } catch (_) {
      if (mounted) {
        NovaFloatingNotice.show(
          context,
          title: t('没有完成，请重试。', 'That didn’t finish. Try again.'),
          tone: NovaNoticeTone.error,
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => NovaPage(
    title: '',
    leading: IconButton(
      key: const ValueKey('space.upgrade.switch'),
      tooltip: t('切换空间', 'Switch Space'),
      icon: const Icon(CupertinoIcons.back),
      onPressed: busy ? null : widget.onSwitchSpace,
    ),
    body: ListView(
      padding: const EdgeInsets.fromLTRB(24, 24, 24, 32),
      children: [
        Text(
          t('现在手机不用依赖电脑了', 'Your phone no longer depends on a computer'),
          style: NovaText.title,
        ),
        const SizedBox(height: 10),
        Text(
          t(
            '手机自己也能记、能聊，电脑关机也不影响。需要在电脑上重新添加这部手机一次，之前的内容都在电脑上，加入后会同步过来。',
            'This phone now remembers and chats on its own, even with the computer off. Add this phone on the computer once more; everything from before is on the computer and syncs over after joining.',
          ),
          style: NovaText.body.copyWith(color: Nova.secondary),
        ),
        const SizedBox(height: 16),
        Text(
          t(
            '1  电脑上打开 设置 › 设备 › 添加设备\n2  用这部手机扫码',
            '1  On the computer, open Settings › Devices › Add device\n2  Scan the code with this phone',
          ),
          style: NovaText.body,
        ),
        const SizedBox(height: 28),
        SizedBox(
          height: 52,
          child: FilledButton(
            key: const ValueKey('space.upgrade.scan'),
            onPressed: busy
                ? null
                : () => unawaited(_run(() => widget.onScan(context))),
            child: Text(t('扫码', 'Scan')),
          ),
        ),
        TextButton(
          key: const ValueKey('space.upgrade.standalone'),
          onPressed: busy ? null : () => unawaited(_run(widget.onStandalone)),
          child: Text(t('先在这部手机上单独用', 'Use this phone on its own for now')),
        ),
      ],
    ),
  );
}

/// How many devices share a Space; null when it is local only. Tests
/// replace it to avoid the keychain.
@visibleForTesting
Future<int?> Function(String spaceId) spaceDeviceCount = (id) =>
    SpaceSync.memberCount(id, const KeychainBindingStore());

/// Takes this phone off a deleted Space's member chain (see
/// [SpaceSync.leave]); false when the hub could not be reached. Tests
/// replace it to avoid the keychain.
@visibleForTesting
Future<bool> Function(SpaceRecord space) leaveDeletedSpace = (space) async {
  const store = KeychainBindingStore();
  // A local-only Space has nothing to tell anyone.
  if (await SpaceSync.memberCount(space.id, store) == null) return true;
  return SpaceSync.leave(
    space.id,
    store: store,
    directory: await SpaceStorage.directory(space: space),
  );
};

final _leaving = <String>{};

/// Sends the leave of every deleted Space that has not reached the hub yet:
/// right after a delete, and again on each start and return to the app.
/// Never fails and never waits on the hub for the caller.
Future<void> leaveDeletedSpaces(SpaceCatalog catalog) async {
  for (final space in catalog.retired.toList()) {
    if (!_leaving.add(space.id)) continue;
    try {
      await leaveDeletedSpace(space);
    } catch (_) {
      // Tried again on the next start or return to the app.
    } finally {
      _leaving.remove(space.id);
    }
  }
}

class _SpaceChooser extends StatefulWidget {
  const _SpaceChooser({
    required this.catalog,
    required this.joinSpace,
    this.experienceUnavailable = false,
    this.onBack,
  });

  /// Returns to the Space that was open; null when there is none.
  final VoidCallback? onBack;
  final bool experienceUnavailable;
  final SpaceCatalog catalog;
  final JoinSpace joinSpace;
  @override
  State<_SpaceChooser> createState() => _SpaceChooserState();
}

class _SpaceChooserState extends State<_SpaceChooser> {
  SpaceCatalog get catalog => widget.catalog;
  String language =
      WidgetsBinding.instance.platformDispatcher.locale.languageCode;
  String t(String zh, String en) => language == 'zh' ? zh : en;

  final Map<String, int> _devices = {};

  @override
  void initState() {
    super.initState();
    unawaited(_loadLanguage());
    unawaited(_loadDeviceCounts());
    _deletes.addListener(_changed);
  }

  Future<void> _loadDeviceCounts() async {
    for (final space in catalog.spaces.toList()) {
      try {
        final count = await spaceDeviceCount(space.id);
        if (count != null && mounted) {
          setState(() => _devices[space.id] = count);
        }
      } catch (_) {
        // Unreadable binding: show no count.
      }
    }
  }

  Future<void> _loadLanguage() async {
    final saved = Preferences(await SharedPreferences.getInstance());
    if (mounted) setState(() => language = saved.language(language));
  }

  /// Gone from the list at once; removed after the undo window. Its data
  /// stays on the phone either way.
  final _deletes = PendingDelete();

  void _removeSpace(SpaceRecord space) {
    final name = ExperiencePersona.spaceDisplayName(space);
    final catalog = this.catalog;
    _deletes.deleteWithUndo(
      context,
      key: space.id,
      commit: () async {
        await catalog.removeSpace(space.id);
        // Its data stays on the phone, but its notices stop at once: the
        // gateway handle and notification key go.
        unawaited(SpacePush.forget(space.id, const KeychainBindingStore()));
        // The other devices see this phone leave; offline, once back.
        unawaited(leaveDeletedSpaces(catalog));
      },
      title: t('已删除空间「$name」', 'Deleted “$name”'),
      detail: (_devices[space.id] ?? 1) > 1
          ? t(
              '其他设备上会显示这部手机已离开；之后要用，需重新扫码加入',
              'Other devices will see this phone has left; to use it again, scan to join',
            )
          : null,
      language: language,
    );
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _deletes
      ..removeListener(_changed)
      ..dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: widget.onBack == null,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) widget.onBack?.call();
    },
    child: _page(context),
  );

  Widget _page(BuildContext context) => NovaPage(
    title: 'Space',
    leading: widget.onBack == null
        ? null
        : IconButton(
            key: const ValueKey('space.chooser.back'),
            tooltip: t('返回', 'Back'),
            icon: const Icon(CupertinoIcons.back),
            onPressed: widget.onBack,
          ),
    body: ListView(
      padding: const EdgeInsets.fromLTRB(0, 8, 0, 32),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
          child: Text(
            t(
              '每个空间独立保存数据和模型配置。',
              'Each Space keeps its own data and model settings.',
            ),
            style: TextStyle(color: Nova.secondary, fontSize: 14, height: 1.4),
          ),
        ),
        if (catalog.spaces.isNotEmpty)
          NovaSection(
            surface: Nova.sheetCell,
            children: [
              for (final space in catalog.visibleSpaces.where(
                (s) =>
                    !_deletes.isHidden(s.id) &&
                    (s.personaId == null ||
                        ExperiencePersona.choices.any(
                          (p) => p.id == s.personaId,
                        )),
              ))
                NovaTile(
                  surface: Nova.sheetCell,
                  title: space.name,
                  subtitle: space.mode == SpaceMode.client
                      ? Text(t('需要重新加入', 'Needs to join again'))
                      : _devices[space.id] == null
                      ? null
                      : Text(
                          t(
                            '${_devices[space.id]} 台设备',
                            _devices[space.id] == 1
                                ? '1 device'
                                : '${_devices[space.id]} devices',
                          ),
                        ),
                  leading: NovaIconTile(
                    LucideIcons.smartphone,
                    color: Nova.accent,
                  ),
                  trailing: PopupMenuButton<bool>(
                    tooltip: t('管理空间', 'Manage Space'),
                    icon: const Icon(LucideIcons.ellipsis),
                    onSelected: (_) => _removeSpace(space),
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: true,
                        child: Text(t('删除空间', 'Delete Space')),
                      ),
                    ],
                  ),
                  onTap: () => catalog.select(space.id),
                ),
            ],
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: FilledButton.icon(
            onPressed: () => Navigator.of(context).push(
              novaRoute<void>(
                (_) => _CreateSpace(
                  catalog: catalog,
                  language: language,
                  joinSpace: widget.joinSpace,
                ),
              ),
            ),
            icon: const Icon(LucideIcons.plus, size: 20),
            label: Text(t('新建空间', 'New Space')),
          ),
        ),
      ],
    ),
  );
}

/// New Space: two entries only, 「开始」 and 「扫码加入」 (board A ①).
class _CreateSpace extends StatefulWidget {
  const _CreateSpace({
    required this.catalog,
    required this.language,
    required this.joinSpace,
  });
  final SpaceCatalog catalog;
  final String language;
  final JoinSpace joinSpace;
  @override
  State<_CreateSpace> createState() => _CreateSpaceState();
}

class _CreateSpaceState extends State<_CreateSpace> {
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  /// Makes a standalone Space with the assistant met on the page; errors
  /// reach the page, which shows them.
  Future<void> createStandalone(PersonaPreset preset, String assistant) async {
    final space = SpaceRecord(
      id: newSpaceId(),
      name: defaultSpaceName(widget.catalog, widget.language),
      mode: SpaceMode.standalone,
      device: newSpaceId(),
    );
    // An untouched page keeps the assistant as it is, including one that
    // was never a preset.
    final persona = PersonaStore.shared.persona;
    final unchanged =
        preset.id == (persona.preset ?? 'nova') &&
        assistant == assistantNameIn(persona.name, widget.language);
    await widget.catalog.add(space);
    // The new Space keeps its own portrait, so it always gets the preset's;
    // its screen, already open, follows the write.
    await applyPresetToNewSpace(
      preset,
      assistant,
      widget.language,
      persona: !unchanged,
    );
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> scanToJoin() async {
    final joined = await scanToJoinSpace(
      context,
      catalog: widget.catalog,
      language: widget.language,
      join: widget.joinSpace,
    );
    if (joined && mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) => NovaPage(
    title: t('新建空间', 'New Space'),
    body: MeetAssistant(
      language: widget.language,
      firstRun: false,
      // The assistant is shared by every Space: start from the one in use.
      initialPreset: PersonaStore.shared.persona.preset ?? 'nova',
      initialName: assistantNameIn(
        PersonaStore.shared.persona.name,
        widget.language,
      ),
      sharedNote: t(
        '换了助手，所有空间都会跟着换',
        'Changing the assistant changes it in every Space',
      ),
      footnote: widget.catalog.spaces.isEmpty
          ? null
          : t(
              '新建空间不会带入旧空间的数据',
              'A new Space starts without data from your other Spaces',
            ),
      onStart: createStandalone,
      onScanToJoin: () => unawaited(scanToJoin()),
    ),
  );
}

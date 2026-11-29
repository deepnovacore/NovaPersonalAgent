import 'push_invitation_dialog.dart';
import '../dev/demo_seed.dart';
import '../ui/dev_test_cases.dart' show devToolsEnabled;
import 'space_language.dart';
export 'space_language.dart' show spacePlatformLanguage;
import '../persona/persona.dart';
import '../persona/persona_page.dart';
import '../conversation/share_inbox.dart' show announceAssistantName;
import '../experience/persona.dart';
import '../generic/shared_ideas.dart';
import '../generic/nova_opening.dart';
import '../ui/home_header.dart';
import '../ui/nova_drawer.dart';
import '../ui/appearance.dart';
import '../ui/settings_page.dart';
import '../ui/shared_idea_suggestions.dart';
import '../services/preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../experience/onboarding.dart';
import '../experience/get_started.dart';
import '../experience/experience_session.dart';
import '../experience/experience_code_dialog.dart';
import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:nova_audio/channel_audio.dart';
import 'package:nova_audio/nova_audio.dart';
import '../conversation/composer_drafts.dart';
import '../conversation/dictation_composer.dart';
import '../conversation/phone_dictation.dart';
import '../voice/audio_owner.dart';
import '../voice/speech_player.dart';
import '../voice/voice_provider_factory.dart' show createVoiceTts;
import 'voice_message.dart';
import '../voice/voice_settings.dart';
import '../voice/voice_settings_sheet.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, rootBundle;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import '../ui/diary_page.dart';
import '../ui/goals_page.dart';
import '../ui/home_tab_bar.dart';
import '../ui/components.dart';
import '../ui/theme.dart';
import '../ui/my_overview.dart';
import '../ui/profile/profile_detail_sheet.dart' show ProfileSourceRow;
import '../ui/profile/profile_page.dart';
import '../ui/profile/profile_view.dart';
import '../ui/settings_sheet.dart';
import '../ui/pet_avatar.dart';
import '../ui/connectors_page.dart';
import '../ui/model_settings_editor.dart';
import 'model_settings_backend.dart';
import 'client_controller.dart';
import 'client_state.dart';
import 'relay_transport.dart';
import 'space_storage.dart';
import 'native_scope.dart';
import 'push_client.dart';
import 'notification_router.dart';
import 'host_panel.dart';
import 'source_panel.dart';
import 'space_dialog.dart';
import 'space_leave.dart';
import 'space_samples.dart';
import 'chat_message.dart';
import 'space_call_controller.dart';
import 'space_call_panel.dart';
import 'reconnect_page.dart';
import 'binding_cleanup.dart';
import 'personal_adapter.dart';
import '../ui/workbench_page.dart';
import '../ui/timeline_page.dart';
import '../ui/timeline_briefs.dart';
import '../ui/conversation_home.dart';
import 'connection_status.dart';
import '../ui/nova_notice.dart';
import '../persona/user_name.dart'
    show aboutUserTitle, activeUserName, userNameValid;

/// The App language preference, falling back to the platform language.
Future<String> spaceSavedLanguage() async {
  final system = WidgetsBinding.instance.platformDispatcher.locale.languageCode;
  try {
    final saved = Preferences(await SharedPreferences.getInstance());
    return saved.language(system) == 'zh' ? 'zh' : 'en';
  } catch (_) {
    return system.startsWith('zh') ? 'zh' : 'en';
  }
}

/// A fingerprint in fours, the way the computer shows it, so the two can be
/// compared by eye.
String fingerprintGroups(String value) =>
    value.replaceAllMapped(RegExp('.{4}(?=.)'), (match) => '${match[0]} ');

class SpaceRoot extends StatefulWidget {
  const SpaceRoot({
    super.key,
    this.audio,
    this.requestMicrophone,
    this.audioOwner,
    this.catalog,
    this.clientBuilder,
    required this.standalonePageBuilder,
    this.connectionProbe = probeSpaceConnection,
  });
  final SpaceCatalog? catalog;
  final SpaceConnectionProbe connectionProbe;
  final Widget Function(SpaceRecord)? clientBuilder;
  final Widget Function(SpaceRecord, VoidCallback) standalonePageBuilder;

  /// Dictation for the Client Space composer; null opens the native port.
  final AudioPort? audio;
  final Future<bool> Function()? requestMicrophone;
  final AudioOwner? audioOwner;
  @override
  State<SpaceRoot> createState() => _SpaceRootState();
}

class _SpaceRootState extends State<SpaceRoot> {
  late final catalog = widget.catalog ?? SpaceCatalog();
  String? error;
  bool experienceUnavailable = false;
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

  /// Unsent text by Space and conversation, for as long as the App runs.
  final _drafts = <String, Map<String, String>>{};
  Future<void> nativeScope = Future.value();
  StreamSubscription<dynamic>? pushEvents;
  Future<void> tokenRefresh = Future.value();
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
    unawaited(
      catalog.open().catchError((Object e) {
        if (mounted) setState(() => error = '$e');
      }),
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

  void _changed() {
    nativeScope = SpaceNativeScope.activate(catalog.selected);
    if (catalog.spaces.isNotEmpty) unawaited(markGetStartedDone());
    _drafts.removeWhere((id, _) => !catalog.spaces.any((v) => v.id == id));
    if (catalog.selectedId != null ||
        !catalog.visibleSpaces.any((v) => v.id == _previousId)) {
      _previousId = null;
    }
    if (catalog.ready && pushEvents == null) {
      pushEvents = SpacePushClient.eventStream.listen((raw) {
        final event = Map<String, dynamic>.from(raw as Map);
        if (event['type'] == 'token') {
          tokenRefresh = tokenRefresh
              .then(
                (_) =>
                    SpacePushClient.refreshSavedTokens(event, catalog.spaces),
              )
              .catchError((Object _) {});
        }
        if (event['type'] == 'open' && event['handle'] is String) {
          unawaited(_openNotification(event['handle'] as String));
        }
      }, onError: (Object _) {});
    }
    if (mounted) setState(() {});
  }

  Future<void> _openNotification(String handle) async {
    final id = await SpaceNotificationRouter.resolve(
      handle,
      catalog.spaces.toList(),
    );
    if (!mounted) return;
    if (id == null || catalog.selectedId == id) return;
    if (_leave.loss == null) {
      _closePages();
      await catalog.select(id, ignoreMissing: true);
      return;
    }
    final name = ExperiencePersona.spaceDisplayName(
      catalog.spaces.firstWhere((v) => v.id == id),
    );
    NovaFloatingNotice.show(
      context,
      title: t('「$name」有新通知', 'New notification in “$name”'),
      tone: NovaNoticeTone.info,
      actionLabel: t('打开', 'Open'),
      onAction: () => unawaited(_requestSelect(id)),
    );
  }

  /// Leaves the current Space, asking first when that cuts something short.
  Future<void> _requestSelect(String? id) async {
    if (!await _confirmLeave()) return;
    if (id == null) _previousId = catalog.selectedId;
    _closePages();
    await catalog.select(id, ignoreMissing: true);
  }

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

  /// Pages pushed from the Space being left (its settings, 「Nova 的样子」)
  /// go with it rather than outliving its stores.
  void _closePages() {
    if (mounted) Navigator.maybeOf(context)?.popUntil((route) => route.isFirst);
  }

  /// Whether leaving the current Space may go ahead; asks only when that
  /// cuts something short.
  Future<bool> _confirmLeave() async {
    final loss = _leave.loss;
    if (loss != null) {
      final leave = await showCupertinoDialog<bool>(
        context: context,
        builder: (context) => CupertinoAlertDialog(
          title: Text(t('离开这个 Space？', 'Leave this Space?')),
          content: Text(loss),
          actions: [
            CupertinoDialogAction(
              onPressed: () => Navigator.pop(context, false),
              child: Text(t('留下', 'Stay')),
            ),
            CupertinoDialogAction(
              isDestructiveAction: true,
              onPressed: () => Navigator.pop(context, true),
              child: Text(t('离开', 'Leave')),
            ),
          ],
        ),
      );
      if (leave != true || !mounted) return false;
    }
    return true;
  }

  /// The sample people, opened from a Space's 「Nova 的样子」.
  SpaceSamples? get _samples =>
      experienceUnavailable || ExperiencePersona.choices.isEmpty
      ? null
      : (page) => unawaited(
          Navigator.of(page).push(
            MaterialPageRoute<void>(
              builder: (_) => ExperienceChooser(
                catalog: catalog,
                language: language,
                leave: _confirmLeave,
              ),
            ),
          ),
        );

  @override
  void dispose() {
    catalog.removeListener(_changed);
    unawaited(pushEvents?.cancel() ?? Future.value());
    if (widget.catalog == null) catalog.dispose();
    super.dispose();
  }

  void _finishGetStarted() {
    if (mounted) setState(() => _getStarted = false);
  }

  /// Creates the first Space with the chosen assistant, then applies it.
  Future<void> _createFirstSpace(PersonaPreset preset, String name) async {
    await catalog.add(
      SpaceRecord(
        id: newSpaceId(),
        name: name,
        mode: SpaceMode.standalone,
        device: newSpaceId(),
      ),
    );
    await markGetStartedDone();
    // The Space's own scope is active before its persona is written.
    try {
      await nativeScope;
    } catch (_) {}
    try {
      final bundle = rootBundle;
      final store = PersonaStore.shared;
      await store.load();
      await store.apply(
        name: preset.id == 'nova'
            ? defaultAssistantName
            : presetName(preset, language),
        style: language == 'zh' ? preset.styleZh : preset.styleEn,
        preset: preset.id,
      );
      if (preset.id != 'nova') {
        final data = await bundle.load(preset.avatar);
        final avatar = PetAvatarStore();
        await avatar.load();
        await avatar.installImage(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        );
        avatar.dispose();
      }
    } catch (_) {
      // The Space exists; the assistant can still be changed in 「Nova 的样子」.
    }
  }

  Widget _getStartedFlow() => Builder(
    builder: (flowContext) => GetStartedFlow(
      catalog: catalog,
      language: language,
      onCreate: _createFirstSpace,
      onConnectComputer: () => unawaited(() async {
        await Navigator.of(flowContext).push(
          MaterialPageRoute<void>(
            builder: (_) => _CreateSpace(
              catalog: catalog,
              language: language,
              initialMode: SpaceMode.client,
            ),
          ),
        );
        if (mounted && catalog.spaces.isNotEmpty) _finishGetStarted();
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

  @override
  Widget build(BuildContext context) {
    if (error != null) {
      return Scaffold(
        body: Center(
          child: Text(
            t(
              '这个 Space 打不开。\n详情：$error',
              'This Space won’t open.\nDetails: $error',
            ),
          ),
        ),
      );
    }
    if (!catalog.ready) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_startedBefore == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    _getStarted ??= !_startedBefore! && catalog.spaces.isEmpty;
    if (_getStarted!) return _getStartedFlow();
    final active = catalog.selected;
    final selected =
        active?.personaId != null &&
            !ExperiencePersona.choices.any((p) => p.id == active!.personaId)
        ? null
        : active;
    if (selected == null) {
      return _SpaceChooser(
        catalog: catalog,
        probe: widget.connectionProbe,
        experienceUnavailable: experienceUnavailable,
        onBack: _previousId == null
            ? null
            : () => unawaited(catalog.select(_previousId, ignoreMissing: true)),
      );
    }
    return Column(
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
              return SpaceLeaveScope(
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
                          : widget.clientBuilder?.call(selected) ??
                                SpaceClientScreen(
                                  space: selected,
                                  onSwitchSpace: () =>
                                      unawaited(_requestSelect(null)),
                                  drafts: _drafts.putIfAbsent(
                                    selected.id,
                                    () => {},
                                  ),
                                  audio: widget.audio,
                                  requestMicrophone: widget.requestMicrophone,
                                  audioOwner: widget.audioOwner,
                                ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _SpaceChooser extends StatefulWidget {
  const _SpaceChooser({
    required this.catalog,
    required this.probe,
    this.experienceUnavailable = false,
    this.onBack,
  });

  /// Returns to the Space that was open; null when there is none.
  final VoidCallback? onBack;
  final bool experienceUnavailable;
  final SpaceCatalog catalog;
  final SpaceConnectionProbe probe;
  @override
  State<_SpaceChooser> createState() => _SpaceChooserState();
}

enum _SpaceAction { cleanBindings, remove }

class _SpaceChooserState extends State<_SpaceChooser>
    with WidgetsBindingObserver {
  SpaceCatalog get catalog => widget.catalog;
  String language =
      WidgetsBinding.instance.platformDispatcher.locale.languageCode;
  String t(String zh, String en) => language == 'zh' ? zh : en;
  final statuses = <String, SpaceConnectionStatus>{};
  Timer? timer;
  bool refreshing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadLanguage());
    WidgetsBinding.instance.addPostFrameCallback((_) => refresh());
    timer = Timer.periodic(const Duration(seconds: 15), (_) => refresh());
  }

  Future<void> _loadLanguage() async {
    final saved = Preferences(await SharedPreferences.getInstance());
    if (mounted) setState(() => language = saved.language(language));
  }

  Future<void> refresh() async {
    if (!mounted ||
        refreshing ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
        ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    refreshing = true;
    try {
      await Future.wait([
        for (final space in catalog.visibleSpaces)
          if (space.mode == SpaceMode.client)
            (() async {
              SpaceConnectionStatus status;
              try {
                status = await widget.probe(space);
              } catch (_) {
                status = SpaceConnectionStatus.unreachable;
              }
              if (mounted) setState(() => statuses[space.id] = status);
            })(),
      ]);
    } finally {
      refreshing = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(refresh());
  }

  @override
  void dispose() {
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  (IconData, Color, String) connection(SpaceRecord space) =>
      switch (statuses[space.id] ?? SpaceConnectionStatus.checking) {
        SpaceConnectionStatus.online => (
          LucideIcons.circleCheck,
          Nova.accent,
          t('电脑在线', 'Computer online'),
        ),
        SpaceConnectionStatus.offline => (
          LucideIcons.monitor,
          Nova.secondary,
          t('电脑离线', 'Computer offline'),
        ),
        SpaceConnectionStatus.unreachable => (
          LucideIcons.wifiOff,
          Nova.amber,
          t('暂时连不上', 'Can’t connect right now'),
        ),
        SpaceConnectionStatus.awaitingApproval => (
          LucideIcons.lock,
          Nova.amber,
          t('等待电脑批准', 'Waiting for computer approval'),
        ),
        SpaceConnectionStatus.checking => (
          LucideIcons.monitor,
          Nova.secondary,
          t('正在检查连接', 'Checking connection'),
        ),
      };
  Future<void> manageBindings(BuildContext context, SpaceRecord space) async {
    final bindings = catalog.bindings(space);
    var keep = space, busy = false;
    String? problem;
    final result = await showDialog<SpaceRecord>(
      context: context,
      barrierDismissible: false,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: Text(t('清理旧绑定', 'Clean up old connections')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  t(
                    '选择保留的有效所有者绑定。确认后将断开其他旧设备绑定，仅保留一条连接；原记录保留在私有恢复信息中。',
                    'Choose the owner connection to keep. The other old device connections are disconnected; the original records stay in private recovery data.',
                  ),
                ),
                for (final binding in bindings)
                  ListTile(
                    selected: keep.id == binding.id,
                    trailing: Icon(
                      keep.id == binding.id
                          ? LucideIcons.circleCheck
                          : LucideIcons.circle,
                    ),
                    title: Text(binding.name),
                    subtitle: Text(
                      t('设备 ', 'Device ') +
                          (binding.device?.substring(
                                0,
                                binding.device!.length.clamp(0, 8),
                              ) ??
                              t('未知', 'unknown')),
                    ),
                    onTap: busy ? null : () => update(() => keep = binding),
                  ),
                if (busy) const LinearProgressIndicator(),
                if (problem != null) Text(problem!),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: busy ? null : () => Navigator.pop(context),
              child: Text(t('取消', 'Cancel')),
            ),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      update(() {
                        busy = true;
                        problem = null;
                      });
                      try {
                        await consolidateClientBindings(catalog, keep);
                        if (context.mounted) Navigator.pop(context, keep);
                      } catch (_) {
                        if (context.mounted) {
                          update(() {
                            busy = false;
                            problem = t(
                              '未确认清理完成，原绑定已保留。请连接 Host，并选择已获所有者授权的绑定后重试。',
                              'Cleanup was not confirmed; the original connections are kept. Connect to the host, choose a connection with owner authorization, and retry.',
                            );
                          });
                        }
                      }
                    },
              child: Text(t('保留所选并清理其他', 'Keep selected, clean up others')),
            ),
          ],
        ),
      ),
    );
    if (result != null) await catalog.select(result.id);
  }

  Future<void> _removeSpace(SpaceRecord space) async {
    final name = ExperiencePersona.spaceDisplayName(space);
    final confirmed = await showCupertinoDialog<bool>(
      context: context,
      builder: (dialogContext) => CupertinoAlertDialog(
        title: Text(t('删除「$name」？', 'Delete “$name”?')),
        content: Text(
          space.mode == SpaceMode.client
              ? t(
                  '将从这部手机移除连接。电脑上的 Space 和数据会保留。',
                  'This removes the connection from this phone. The Space and its data stay on the computer.',
                )
              : t(
                  '将从 Space 列表移除。本机数据会保留以便恢复。',
                  'This removes it from the Space list. Local data is kept for recovery.',
                ),
        ),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(t('取消', 'Cancel')),
          ),
          CupertinoDialogAction(
            isDestructiveAction: true,
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(t('删除', 'Delete')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      final removed = await catalog.removeSpace(space.id);
      for (final record in removed.where((v) => v.mode == SpaceMode.client)) {
        unawaited(
          SpacePushClient(
            record,
            null,
            onWake: () async {},
          ).disable().catchError((Object _) {}),
        );
      }
    } catch (_) {
      if (mounted) {
        NovaFloatingNotice.show(
          context,
          title: t('删除失败，请重试。', 'Could not delete Space. Try again.'),
          tone: NovaNoticeTone.error,
        );
      }
    }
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
              '每个 Space 独立保存数据和模型配置。可以在本机运行，也可以连接电脑。',
              'Each Space keeps its own data and model settings. Run it on this device or connect to a computer.',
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
                    s.personaId == null ||
                    ExperiencePersona.choices.any((p) => p.id == s.personaId),
              ))
                NovaTile(
                  surface: Nova.sheetCell,
                  title: space.name,
                  subtitle: Text(
                    space.mode == SpaceMode.client
                        ? connection(space).$3
                        : t('在此设备独立运行', 'Runs on this device'),
                  ),
                  leading: NovaIconTile(
                    space.mode == SpaceMode.client
                        ? connection(space).$1
                        : LucideIcons.smartphone,
                    color: space.mode == SpaceMode.client
                        ? connection(space).$2
                        : Nova.accent,
                  ),
                  trailing: PopupMenuButton<_SpaceAction>(
                    tooltip: t('管理 Space', 'Manage Space'),
                    icon: const Icon(LucideIcons.ellipsis),
                    onSelected: (action) => switch (action) {
                      _SpaceAction.cleanBindings => manageBindings(
                        context,
                        space,
                      ),
                      _SpaceAction.remove => _removeSpace(space),
                    },
                    itemBuilder: (_) => [
                      if (catalog.bindings(space).length > 1)
                        PopupMenuItem(
                          value: _SpaceAction.cleanBindings,
                          child: Text(t('清理旧绑定', 'Clean up old connections')),
                        ),
                      PopupMenuItem(
                        value: _SpaceAction.remove,
                        child: Text(t('删除 Space', 'Delete Space')),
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
            onPressed: () async {
              await Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) =>
                      _CreateSpace(catalog: catalog, language: language),
                ),
              );
              await refresh();
            },
            icon: const Icon(LucideIcons.plus, size: 20),
            label: Text(t('新建 Space', 'New Space')),
          ),
        ),
      ],
    ),
  );
}

class _CreateSpace extends StatefulWidget {
  const _CreateSpace({
    required this.catalog,
    required this.language,
    this.initialMode = SpaceMode.standalone,
  });
  final SpaceCatalog catalog;
  final String language;
  final SpaceMode initialMode;
  @override
  State<_CreateSpace> createState() => _CreateSpaceState();
}

class _CreateSpaceState extends State<_CreateSpace> {
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;
  final name = TextEditingController(), code = TextEditingController();
  late SpaceMode mode = widget.initialMode;
  bool scanning = false, busy = false;
  String? error;
  SpaceInvitation? invitation;

  @override
  void dispose() {
    name.dispose();
    code.dispose();
    super.dispose();
  }

  void parse(String value) {
    if (busy || !mounted || mode != SpaceMode.client) return;
    try {
      final parsed = SpaceInvitation.parse(
        value,
        allowLoopback: const bool.fromEnvironment('NOVA_ALLOW_LOOPBACK_RELAY'),
      );
      setState(() {
        invitation = parsed;
        error = null;
        scanning = false;
      });
      unawaited(create());
    } catch (e) {
      setState(
        () => error = e is FormatException && e.message == 'pairing_expired'
            ? t(
                '邀请码已过期，请在电脑上重新生成。',
                'This pairing code has expired. Generate a new one on the computer.',
              )
            : t(
                '无法读取邀请码，请重新扫描或粘贴完整内容。',
                'Could not read the pairing code. Scan it again or paste the full code.',
              ),
      );
    }
  }

  Future<bool> confirmConnection() async {
    if (name.text.trim().isEmpty) name.text = t('我的电脑', 'My computer');
    return await showSpaceDialog<bool>(
          context: context,
          builder: (context) => StatefulBuilder(
            builder: (context, update) => AlertDialog(
              title: Text(t('连接电脑', 'Connect to computer')),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      t(
                        '请核对电脑上的 Host 指纹',
                        'Check the host fingerprint on your computer.',
                      ),
                    ),
                    const SizedBox(height: 8),
                    SelectableText(invitation!.hostFingerprint),
                    const SizedBox(height: 12),
                    Text(
                      t(
                        '确认后请在电脑上核对此设备指纹，并批准连接。',
                        'Then check this device’s fingerprint and approve the connection on your computer.',
                      ),
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: name,
                      autofocus: true,
                      onChanged: (_) => update(() {}),
                      decoration: InputDecoration(
                        labelText: t('Space 名称', 'Space name'),
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: Text(t('取消', 'Cancel')),
                ),
                TextButton(
                  onPressed: name.text.trim().isEmpty
                      ? null
                      : () => Navigator.pop(context, true),
                  child: Text(t('确认绑定', 'Confirm pairing')),
                ),
              ],
            ),
          ),
        ) ??
        false;
  }

  /// Asks for a name (shared with Get started), then makes the standalone
  /// Space.
  Future<void> createStandalone() async {
    if (busy) return;
    final chosen = await showSpaceNameSheet(
      context,
      language: widget.language,
      initial: defaultSpaceName(widget.catalog, widget.language),
    );
    if (chosen == null || !mounted) return;
    await create(standaloneName: chosen);
  }

  Future<void> create({String? standaloneName}) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (mode == SpaceMode.standalone) {
        await widget.catalog.add(
          SpaceRecord(
            id: newSpaceId(),
            name:
                standaloneName ??
                defaultSpaceName(widget.catalog, widget.language),
            mode: mode,
            device: newSpaceId(),
          ),
        );
      } else {
        if (invitation == null) {
          setState(
            () => error = t(
              '请先扫描电脑上的邀请码',
              'Scan the pairing code on your computer first.',
            ),
          );
          return;
        }
        if (!await confirmConnection() || !mounted) return;
        await invitation!.pair(
          name.text.trim(),
          widget.catalog,
          allowLoopback: const bool.fromEnvironment(
            'NOVA_ALLOW_LOOPBACK_RELAY',
          ),
        );
      }
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) {
        setState(
          () => error = mode == SpaceMode.client
              ? t(
                  '连不上电脑，看看网络，或者电脑上的 Nova 是否开着。',
                  'I can’t reach the computer. Check the network, or whether Nova is running there.',
                )
              : t('无法创建 Space，请重试。', 'Could not create the Space. Try again.'),
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget _modeCard(
    Key key,
    SpaceMode value,
    IconData icon,
    String title,
    String caption,
  ) {
    final on = mode == value;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Semantics(
        button: true,
        selected: on,
        child: GestureDetector(
          key: key,
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() {
            mode = value;
            error = null;
          }),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: on ? Nova.wash : Nova.cell,
              borderRadius: BorderRadius.circular(NovaRadius.panel),
              border: Border.all(
                color: on ? Nova.accent : Colors.transparent,
                width: 1.5,
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  NovaIconTile(icon, color: on ? Nova.accent : null),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: NovaText.body.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(caption, style: NovaText.caption),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final assistant = assistantNameIn(
      PersonaStore.shared.persona.name,
      widget.language,
    );
    final empty = widget.catalog.spaces.isEmpty;
    final content = <Widget>[
      Text(
        t('$assistant在哪里运行？', 'Where should $assistant run?'),
        style: NovaText.title,
      ),
      const SizedBox(height: 16),
      _modeCard(
        const ValueKey('space.mode.standalone'),
        SpaceMode.standalone,
        LucideIcons.smartphone,
        t('在这台手机上', 'On this phone'),
        t(
          '聊天、整理资料和定时任务都在这台手机上完成',
          'Chats, organizing data and scheduled tasks all run on this phone',
        ),
      ),
      _modeCard(
        const ValueKey('space.mode.client'),
        SpaceMode.client,
        LucideIcons.monitor,
        t('连接电脑', 'Connect a computer'),
        t(
          '电脑上的 Nova 来干活，手机负责看和发指令',
          'Nova on your computer does the work; the phone views and sends commands',
        ),
      ),
      if (!empty)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            t(
              '新建 Space 不会带入旧 Space 的数据。',
              'A new Space starts without data from existing Spaces.',
            ),
            style: NovaText.caption,
          ),
        ),
      if (mode == SpaceMode.client) ...[
        const SizedBox(height: 16),
        Text(
          t(
            'Host 不在线时聊天不可用。Host 损坏会丢失这个 Space，不提供备份恢复。',
            'Chats need an online host. If the host is lost, this Space cannot be recovered from a backup.',
          ),
          style: NovaText.caption,
        ),
        if (scanning)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: SizedBox(
              height: 260,
              child: MobileScanner(
                onDetect: (capture) {
                  if (!scanning || busy) return;
                  final value = capture.barcodes.firstOrNull?.rawValue;
                  if (value != null) parse(value);
                },
              ),
            ),
          ),
        TextField(
          controller: code,
          autocorrect: false,
          smartQuotesType: SmartQuotesType.disabled,
          smartDashesType: SmartDashesType.disabled,
          minLines: 2,
          maxLines: 4,
          decoration: InputDecoration(
            labelText: t('或粘贴邀请码', 'Or paste the pairing code'),
          ),
        ),
        TextButton(
          onPressed: () => parse(code.text),
          child: Text(t('读取邀请码', 'Read pairing code')),
        ),
        if (invitation != null)
          Text(
            t(
              '已读取电脑邀请码，可继续确认连接。',
              'Pairing code read. Confirm the connection to continue.',
            ),
          ),
      ],
      if (error != null)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Text(
            error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ),
      const SizedBox(height: 24),
      FilledButton(
        key: const ValueKey('space.create'),
        onPressed: busy
            ? null
            : mode == SpaceMode.standalone
            ? createStandalone
            : invitation == null
            ? () => setState(() => scanning = !scanning)
            : () => create(),
        child: Text(
          busy
              ? t('正在创建…', 'Creating…')
              : mode == SpaceMode.client
              ? invitation == null
                    ? t('扫描邀请码', 'Scan pairing code')
                    : t('确认连接电脑', 'Connect to computer')
              : t('创建', 'Create'),
        ),
      ),
    ];
    return NovaPage(
      title: t('创建 Space', 'Create a Space'),
      body: LayoutBuilder(
        builder: (context, box) => SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: box.maxHeight - 40),
            child: Column(
              mainAxisAlignment: empty
                  ? MainAxisAlignment.center
                  : MainAxisAlignment.start,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: content,
            ),
          ),
        ),
      ),
    );
  }
}

class SpaceClientScreen extends StatefulWidget {
  const SpaceClientScreen({
    super.key,
    required this.space,
    required this.onSwitchSpace,
    this.open = SpaceClientController.open,
    this.language,
    this.audio,
    this.requestMicrophone,
    this.audioOwner,
    this.createDictation,
    this.createCall,
    this.drafts,
  });
  final SpaceRecord space;

  /// Unsent text of this Space by conversation, kept while it is closed.
  final Map<String, String>? drafts;

  /// Replaceable so tests can drive a Space voice call without relay media.
  final SpaceCallController Function(SpaceClientController controller)?
  createCall;
  final VoidCallback onSwitchSpace;

  /// Replaceable so tests can drive dictation without native audio or ASR.
  final PhoneDictation Function(ValueChanged<String> onText)? createDictation;

  /// Fixed UI language; null follows the App preference and platform locale.
  final String? language;

  /// Dictation inputs. Without them the screen opens the native port on
  /// phones and shows no microphone elsewhere.
  final AudioPort? audio;
  final Future<bool> Function()? requestMicrophone;
  final AudioOwner? audioOwner;

  /// Replaceable so tests can supply a controller without a relay.
  final Future<SpaceClientController> Function(SpaceRecord) open;
  @override
  State<SpaceClientScreen> createState() => _SpaceClientScreenState();
}

class _SpaceClientScreenState extends State<SpaceClientScreen> {
  SpaceClientController? controller;
  RemotePersonalAdapter? personal;
  String? taskConversation;
  bool taskOpen = false;
  String? startupError;
  final chat = TextEditingController();
  late final drafts = ComposerDrafts(chat, 'chat:main', kept: widget.drafts);
  final petAvatar = PetAvatarStore();
  String? _ideaLanguage;
  late String language = widget.language ?? spacePlatformLanguage();
  String t(String zh, String en) => language == 'zh' ? zh : en;
  bool sending = false;
  HomeTab tab = HomeTab.chat;
  GoalsSection goalsSection = GoalsSection.goals;
  PhoneDictation? dictation;
  String _dictationBase = '';

  /// Space voice call (docs/design/space-voice.md §5); null without audio.
  SpaceCallController? voiceCall;
  bool _callPanel = false;
  late final AudioOwner _audioOwner = widget.audioOwner ?? AudioOwner();
  AudioPort? _audio;
  Future<bool> Function()? _requestMicrophone;

  /// Proactive voice messages, spoken with this phone's own speech service.
  SpaceVoiceMessages? _voiceMessages;

  /// The composer a dictation run writes into; null once it was sent or left.
  String? _dictationTarget;
  String get _composerTarget =>
      tab == HomeTab.tasks ? taskConversation ?? 'chat:main' : 'chat:main';

  /// Ends any dictation run so a late transcript cannot reach a composer the
  /// user has sent from or left.
  void _leaveDictation() {
    _dictationTarget = null;
    unawaited(dictation?.cancel());
  }

  /// Another composer comes into view; it starts as text.
  void _leaveComposer() {
    _leaveDictation();
    _mode.reset();
  }

  SpaceLeave? _leave;
  String? _loss() => voiceCall?.busy == true
      ? t('正在进行的通话会挂断。', 'The call in progress will end.')
      : dictation?.busy == true
      ? t('正在听写的内容会丢失。', 'What you are dictating will be lost.')
      : null;

  /// Moves to another tab or conversation; each composer keeps its own text.
  void _show(VoidCallback change) {
    _leaveComposer();
    setState(change);
    drafts.show(_composerTarget);
  }

  /// Hands [text] to the main chat without touching what is written there.
  void _discuss(String text) {
    _show(() => tab = HomeTab.chat);
    drafts.append('chat:main', text, offered: true);
  }

  late final _mode = DictationMode(chat)..addListener(_changed);
  final _chatFocus = FocusNode();
  final _voiceSettings = VoiceSettings();

  /// Approval decisions sent from this screen, by op id, until the Host answers.
  final _approvalOps = <String, bool>{};
  static bool get _nativeAudio =>
      !kIsWeb && (Platform.isIOS || Platform.isAndroid);
  Widget _switchSpaceButton() => IconButton(
    tooltip: t('切换 Space', 'Switch Space'),
    onPressed: widget.onSwitchSpace,
    icon: const Icon(LucideIcons.arrowLeftRight, size: 23),
  );

  final _scaffold = GlobalKey<ScaffoldState>();
  void _openDrawer() {
    FocusManager.instance.primaryFocus?.unfocus();
    _scaffold.currentState?.openDrawer();
  }

  /// The header's call key: starts a call, or shows the one running.
  void _callFromHeader() {
    if (voiceCall?.busy == true) {
      _show(() {
        tab = HomeTab.chat;
        _callPanel = true;
      });
    } else {
      // The call panel lives on the chat; a call from the drawer on
      // another tab goes there first.
      if (tab != HomeTab.chat) _show(() => tab = HomeTab.chat);
      unawaited(_startCall());
    }
  }

  String _hostLine(SpaceClientState state) => state.waitingForApproval
      ? t('等待电脑确认', 'Waiting for the computer')
      : state.hostOnline
      ? t('电脑在线', 'Computer online')
      : t('电脑离线', 'Computer offline');

  Widget _drawer(SpaceClientController c) => NovaDrawer(
    avatar: petAvatar,
    language: language,
    title: _assistantName(c),
    subtitle: '${widget.space.name} · ${_hostLine(c.state)}',
    headerActions: [
      NovaDrawerItem(
        id: 'refresh',
        icon: LucideIcons.rotateCw,
        label: t('刷新', 'Refresh'),
        onTap: () => unawaited(c.sync()),
      ),
      NovaDrawerItem(
        id: 'switch_space',
        icon: LucideIcons.arrowLeftRight,
        label: t('切换 Space', 'Switch Space'),
        onTap: widget.onSwitchSpace,
      ),
    ],
    items: [
      if (_voiceAvailable(c.state) || voiceCall?.busy == true)
        NovaDrawerItem(
          id: 'call',
          // A voice chat with Nova in the app, not the AI phone calls.
          icon: LucideIcons.audioLines,
          label: t('电话', 'Call'),
          subtitle: voiceCall?.busy == true
              ? t('通话中', 'On a call')
              : c.state.hostOnline
              ? null
              : t('电脑离线', 'Computer offline'),
          onTap:
              voiceCall?.busy == true ||
                  c.state.hostOnline && dictation?.busy != true
              ? _callFromHeader
              : null,
        ),
      if (_diaries(c.state) != null)
        NovaDrawerItem(
          id: 'diary',
          icon: LucideIcons.notebookPen,
          label: t('日记', 'Diary'),
          subtitle: switch (_diaries(c.state)?.firstOrNull) {
            final entry? => diaryDate(entry.day, language),
            null => _diaryHint(c),
          },
          onTap: () => _openDiary(c),
        ),
      NovaDrawerItem(
        id: 'about_you',
        icon: LucideIcons.userRound,
        label: aboutUserTitle(language),
        onTap: () => unawaited(_openProfile(c)),
      ),
      NovaDrawerItem(
        id: 'news',
        icon: LucideIcons.newspaper,
        label: t('资讯', 'News'),
        onTap: () => unawaited(
          _openPersonalPage(t('资讯', 'News'), () => _feeds(c.state)),
        ),
      ),
      NovaDrawerItem(
        id: 'abilities',
        icon: LucideIcons.sparkles,
        label: t('能力', 'Abilities'),
        onTap: null,
        children: [
          NovaDrawerItem(
            id: 'activity',
            icon: LucideIcons.bell,
            label: t('执行动态', 'Execution activity'),
            onTap: () => unawaited(
              _openPersonalPage(
                t('执行动态', 'Execution activity'),
                () => _executionActivity(c.state),
              ),
            ),
          ),
          NovaDrawerItem(
            id: 'connectors',
            icon: LucideIcons.link,
            label: t('连接器', 'Connectors'),
            onTap: () => unawaited(_openSetting(c, 'connectors')),
          ),
          NovaDrawerItem(
            id: 'assistant',
            icon: LucideIcons.userRound,
            label: t('助手设置', 'Assistant settings'),
            onTap: () => unawaited(_openSetting(c, 'assistant')),
          ),
        ],
      ),
    ],
    recent: [
      for (final row in _otherConversations(c.state).take(5))
        if (row['id'] case final String id)
          (
            id: id,
            title: '${row['title'] ?? row['preview'] ?? t('对话', 'Chat')}',
          ),
    ],
    onRecent: (id) => _openConversation(c.state, id),
    onSettings: () => unawaited(_settings(c)),
  );

  /// The diary pages of this Space.
  void _openDiary(SpaceClientController c) => unawaited(
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => DiaryPage(
          changes: c.state,
          language: language,
          entries: () => _diaries(c.state) ?? const [],
          emptyText: () => _diaryHint(c),
          assistantName: _assistantName(c),
        ),
      ),
    ),
  );

  @override
  void initState() {
    super.initState();
    drafts.show(_composerTarget);
    _leave = SpaceLeaveScope.read(context)?..add(_loss);
    unawaited(petAvatar.load());
    unawaited(_restoreIdeaLanguage());
    unawaited(_open());
    final audio = widget.audio ?? (_nativeAudio ? ChannelAudio() : null);
    final requestMicrophone =
        widget.requestMicrophone ??
        (audio is ChannelAudio ? audio.requestMicrophone : null);
    _audio = audio;
    _requestMicrophone = requestMicrophone;
    if (audio != null) {
      _voiceMessages = SpaceVoiceMessages(
        SpeechPlayer(
          audio: audio,
          owner: _audioOwner,
          readConfiguration: _voiceSettings.readForSpeech,
          createTts: (config) => createVoiceTts(config, language: language),
        ),
      )..addListener(_changed);
    }
    final create = widget.createDictation;
    if (create != null) {
      dictation = create(_dictationText)..addListener(_changed);
    } else if (audio != null && requestMicrophone != null) {
      dictation = PhoneDictation(
        audioOwner: _audioOwner,
        audio: audio,
        requestMicrophone: requestMicrophone,
        readConfiguration: _voiceSettings.readForDictation,
        onText: _dictationText,
      )..addListener(_changed);
    }
  }

  void _dictationText(String text) {
    if (_dictationTarget == null || _dictationTarget != _composerTarget) return;
    _mode.transcribed();
    chat.text = _dictationBase.isEmpty ? text : '$_dictationBase\n$text';
  }

  Future<void> _restoreIdeaLanguage() async {
    final saved = widget.language ?? await spaceSavedLanguage();
    if (mounted) {
      setState(() {
        language = saved;
        _ideaLanguage = saved;
      });
    }
  }

  /// The call button appears only while the Host advertises voice for this
  /// device under the current Host, epoch and relay (§8).
  bool _voiceAvailable(SpaceClientState state) =>
      voiceCall != null && state.hostCapability('voice.v1');

  Future<void> _startCall() async {
    final call = voiceCall;
    // Dictation and a call never share the microphone (AudioOwner also refuses).
    if (call == null || call.busy || dictation?.busy == true) return;
    // A message being spoken yields the audio to the call.
    await SpeechPlayer.yieldAudio();
    if (!mounted || call.busy || dictation?.busy == true) return;
    // Left the app meanwhile: a call never starts from the background.
    if (const [
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.detached,
    ].contains(WidgetsBinding.instance.lifecycleState)) {
      return;
    }
    _leaveDictation();
    setState(() => _callPanel = true);
    unawaited(call.start('chat:main'));
  }

  Future<void> _speechSettings() async {
    try {
      await showVoiceSettings(
        context,
        _voiceSettings,
        speechOnly: true,
        language: language,
        speech: _voiceMessages?.player,
      );
      await _voiceMessages?.refresh();
    } catch (_) {
      message(
        t(
          '语音设置暂时读不到，过一会儿再试试。',
          'I can’t read the speech settings right now. Try again in a moment.',
        ),
      );
    }
  }

  Future<void> _dictationSettings() async {
    try {
      await showVoiceSettings(
        context,
        _voiceSettings,
        dictationOnly: true,
        language: language,
      );
    } catch (_) {
      message(
        t(
          '语音设置暂时读不到，过一会儿再试试。',
          'I can’t read the speech settings right now. Try again in a moment.',
        ),
      );
    }
  }

  void _beginDictation() {
    final d = dictation;
    if (d == null || d.busy || sending || voiceCall?.busy == true) return;
    FocusManager.instance.primaryFocus?.unfocus();
    _dictationBase = chat.text;
    _dictationTarget = _composerTarget;
    unawaited(d.begin(language));
  }

  Future<void> _open() async {
    try {
      final value = await widget.open(widget.space);
      if (!mounted) {
        await value.dispose();
        return;
      }
      controller = value;
      final audio = _audio, requestMicrophone = _requestMicrophone;
      final call =
          widget.createCall?.call(value) ??
          (audio != null && requestMicrophone != null
              ? SpaceCallController(
                  signals: value.callSignals,
                  media: value.callMedia,
                  audio: audio,
                  audioOwner: _audioOwner,
                  requestMicrophone: requestMicrophone,
                )
              : null);
      if (call != null) {
        voiceCall = call..addListener(_changed);
        value.onVoiceMessage = (payload) =>
            unawaited(call.onHostMessage(payload));
        value.onSuspended = () {
          call.appSuspended();
          unawaited(_voiceMessages?.player.stop());
        };
      }
      personal = RemotePersonalAdapter(value.state, onSync: value.sync);
      value.state.addListener(_changed);
      setState(() {});
    } catch (e) {
      if (mounted) setState(() => startupError = '$e');
    }
  }

  int _spokenRows = 0;
  void _changed() {
    _settleApprovals();
    // A spoken message arriving is the moment to re-check the saved speech setup.
    final spoken = controller?.state.messages
        .where((m) => m['voice'] is Map)
        .length;
    if (spoken != null && spoken != _spokenRows) {
      _spokenRows = spoken;
      unawaited(_voiceMessages?.refresh());
    }
    if (mounted) setState(() {});
  }

  /// Turns Host answers to this screen's approval decisions into one notice each.
  void _settleApprovals() {
    final state = controller?.state;
    if (state == null || _approvalOps.isEmpty) return;
    for (final entry in _approvalOps.entries.toList()) {
      final op = state.pending
          .where((p) => p['op_id'] == entry.key)
          .firstOrNull;
      if (op == null) {
        if (!state.completedOperations.contains(entry.key)) continue;
        _approvalOps.remove(entry.key);
        message(entry.value ? t('已允许', 'Allowed') : t('已拒绝', 'Denied'));
      } else if (op['status'] == 'rejected' || op['status'] == 'conflict') {
        _approvalOps.remove(entry.key);
        message(_approvalError(op['error'] as String?));
        unawaited(state.discard(entry.key));
      }
    }
  }

  String _approvalError(String? error) => switch (error) {
    'approval_expired' => t(
      '确认已过期，电脑未执行该操作。',
      'This approval expired. The computer did not run the action.',
    ),
    'approval_not_found' => t(
      '该确认已处理或不存在。',
      'This approval was already handled or no longer exists.',
    ),
    'owner_required' || 'owner_unassigned' => t(
      '仅 Space 所有者可以确认电脑上的操作。',
      'Only the Space owner can approve actions on the computer.',
    ),
    _ => t(
      '确认未被电脑接受，请重试。',
      'The computer did not accept the decision. Try again.',
    ),
  };

  Future<void> _resolveApproval(
    Map<String, dynamic> approval,
    bool approved,
  ) async {
    final state = controller?.state;
    if (state == null) return;
    final id = await state.resolveApproval(
      conversationId: approval['conversation_id'] as String,
      approvalId: approval['id'] as String,
      approved: approved,
    );
    _approvalOps[id] = approved;
    if (mounted) setState(() {});
    unawaited(controller!.sync().catchError((Object _) {}));
  }

  String _approvalKind(String? kind) => switch (kind) {
    'file_change' => t('修改文件', 'Change files'),
    'command_execution' => t('运行命令', 'Run a command'),
    'network' => t('访问网络', 'Network access'),
    'permissions' => t('权限请求', 'Permission request'),
    _ => t('电脑上的操作', 'Action on the computer'),
  };

  /// Approval cards for [conversationId], or every pending approval when null.
  List<Widget> _approvals(SpaceClientState state, {String? conversationId}) {
    final now = DateTime.now().millisecondsSinceEpoch;
    return [
      for (final approval in state.pendingApprovals)
        if (conversationId == null ||
            approval['conversation_id'] == conversationId)
          Builder(
            builder: (context) {
              final id = approval['id'];
              final allowed = (approval['allowed_decisions'] as List? ?? [])
                  .cast<Object?>();
              final expires = approval['expires_at'];
              final expired = expires is int && expires <= now;
              final busy = state.pending.any(
                (p) =>
                    p['kind'] == approvalResolveKind &&
                    p['status'] == 'pending' &&
                    (p['input'] as Map)['approval_id'] == id,
              );
              final enabled = !busy && !expired && state.hostOnline;
              return Padding(
                key: ValueKey('space.approval.$id'),
                padding: const EdgeInsets.only(bottom: 12),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Nova.cell,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${t('需要你的确认', 'Approval needed')} · ${_approvalKind(approval['kind'] as String?)}',
                          style: TextStyle(
                            color: Nova.amber,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          approval['summary'] as String? ?? '',
                          style: TextStyle(
                            color: Nova.text,
                            fontSize: 15,
                            height: 1.4,
                          ),
                        ),
                        if (expired || !state.hostOnline)
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Text(
                              expired
                                  ? t(
                                      '已过期，电脑不会执行。',
                                      'Expired; the computer will not run it.',
                                    )
                                  : t(
                                      'Host 不在线，暂时无法确认。',
                                      'Host offline; cannot decide now.',
                                    ),
                              style: TextStyle(
                                color: Nova.secondary,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            if (allowed.contains('decline'))
                              TextButton(
                                key: ValueKey('space.approval.$id.decline'),
                                onPressed: enabled
                                    ? () => _resolveApproval(approval, false)
                                    : null,
                                child: Text(t('拒绝', 'Deny')),
                              ),
                            if (allowed.contains('accept'))
                              FilledButton(
                                key: ValueKey('space.approval.$id.accept'),
                                onPressed: enabled
                                    ? () => _resolveApproval(approval, true)
                                    : null,
                                child: Text(t('允许', 'Allow')),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
    ];
  }

  @override
  void dispose() {
    _voiceMessages?.removeListener(_changed);
    _voiceMessages?.dispose();
    drafts.keep();
    _leave?.remove(_loss);
    voiceCall?.removeListener(_changed);
    voiceCall?.dispose();
    dictation?.removeListener(_changed);
    dictation?.dispose();
    _mode.dispose();
    _chatFocus.dispose();
    chat.dispose();
    personal?.dispose();
    petAvatar.dispose();
    controller?.state.removeListener(_changed);
    unawaited(controller?.dispose() ?? Future.value());
    super.dispose();
  }

  Future<void> enablePushNotifications() async {
    final push = controller?.push;
    if (push == null) return;
    if (push.gatewayUrl.isEmpty) {
      message(
        t('此构建尚未配置通知网关', 'This build has no notification gateway configured.'),
      );
      return;
    }
    try {
      await push.enable(
        requestInvitation: () async {
          if (!mounted) return null;
          return showDialog<String>(
            context: context,
            builder: (_) => PushInvitationDialog(language: language),
          );
        },
      );
    } catch (_) {
      message(
        t(
          '通知启用失败，请检查邀请、通知权限或网络后重试',
          'Could not enable notifications. Check the invitation, notification permission or network, then retry.',
        ),
      );
    }
  }

  void message(String text) {
    if (mounted) {
      NovaFloatingNotice.show(context, title: text, tone: NovaNoticeTone.info);
    }
  }

  /// The conversations other than the main chat, as the Host lists them.
  List<Map<String, dynamic>> _otherConversations(SpaceClientState state) =>
      state
          .cards('conversations')
          .where((row) => row['id'] != 'chat:main' && row['kind'] != 'main')
          .toList();

  /// Opens a conversation, or says why it stays on the computer.
  void _openConversation(SpaceClientState state, String id) {
    final row = state
        .cards('conversations')
        .where((row) => row['id'] == id)
        .firstOrNull;
    if (row == null) return;
    if (_readOnlyTask(row)) {
      showSpaceDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('${row['title'] ?? t('任务', 'Task')}'),
          content: Text(
            '${row['preview'] ?? ''}\n\n${t('请在电脑上继续处理此任务。', 'Continue this task on the computer.')}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(t('完成', 'Done')),
            ),
          ],
        ),
      );
    } else {
      _show(() {
        tab = HomeTab.tasks;
        taskConversation = id;
        taskOpen = true;
      });
    }
  }

  bool _readOnlyTask(Map? row) =>
      row == null ||
      !['chat', 'topic'].contains(row['kind']) ||
      row['mode'] == 'plan';

  Map<String, dynamic>? _mainConversation(SpaceClientState state) => state
      .cards('conversations')
      .where((row) => row['id'] == 'chat:main')
      .firstOrNull;

  bool _canSendIdea(SpaceClientState state) {
    final main = _mainConversation(state);
    return !sending &&
        state.hostOnline &&
        main != null &&
        main['mode'] != 'plan' &&
        main['generation_status'] != 'pending' &&
        !state.previews.values.any(
          (row) => (row['conversation_id'] ?? 'chat:main') == 'chat:main',
        );
  }

  bool _emptyIdeaOpening(SpaceClientState state) {
    final main = _mainConversation(state);
    if (main?['opening_empty'] == false) return false;
    final messages = state.messages
        .where((row) => (row['conversation_id'] ?? 'chat:main') == 'chat:main')
        .toList();
    // Older Hosts do not project the complete-history opening flag.
    if (main?['opening_empty'] == null &&
        messages.isEmpty &&
        (main?['preview'] as String? ?? '').isNotEmpty) {
      return false;
    }
    return emptyIdeaOpening(messages);
  }

  static String? _messageKey(Map<String, dynamic> message) =>
      (message['turn_id'] ?? message['id']) as String?;

  /// Nova opens an empty main chat itself; the first message the user sends
  /// fixes its place in the history. Returns the opening as it stands now, which
  /// may not be stored yet.
  Map<String, dynamic>? _syncOpening(SpaceClientState state) {
    final empty = _emptyIdeaOpening(state);
    final opening = state.opening, language = _ideaLanguage;
    Map<String, dynamic>? next;
    if (opening != null && opening['before'] == null && !empty) {
      final main = state.messages
          .where(
            (row) => (row['conversation_id'] ?? 'chat:main') == 'chat:main',
          )
          .toList();
      final before = main.length > 1 && main.first['origin'] == 'proactive'
          ? main[1]
          : main.firstOrNull;
      final key = before == null ? null : _messageKey(before);
      if (key == null) return opening;
      next = {...opening, 'before': key};
    } else if (empty &&
        (opening == null || opening['before'] != null) &&
        language != null &&
        _canSendIdea(state)) {
      final ideas = SharedIdeasScope.of(context);
      final topics = ideas?.topics(language) ?? const [];
      if (topics.isEmpty) {
        final now = DateTime.now();
        // A failed catalogue load stays quiet; ask again now and then.
        if (ideas != null &&
            (_ideasAsked == null ||
                now.difference(_ideasAsked!) > const Duration(minutes: 1))) {
          _ideasAsked = now;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) unawaited(ideas.load(language));
          });
        }
        return opening;
      }
      next = NovaOpening.compose(
        topics,
        language: language,
        now: DateTime.now(),
      ).toJson();
    }
    final shown = next?['before'] == null ? opening : next;
    if (next == null || _openingSync) return shown;
    _openingSync = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        await state.setOpening(next);
      } catch (_) {
        // Local only: the chat works without it and a later build retries.
      } finally {
        _openingSync = false;
      }
    });
    return shown;
  }

  /// Local only, like the opening itself: a failed write keeps the topic.
  Future<void> _nextTopic(SpaceClientState state, NovaOpening opening) async {
    if (_openingSync || state.opening?['before'] != null) return;
    _openingSync = true;
    try {
      await state.setOpening(opening.next.toJson());
    } catch (_) {
    } finally {
      _openingSync = false;
    }
  }

  bool _openingSync = false;
  DateTime? _ideasAsked;

  void _sendIdea(String text) {
    if (sending) return;
    final state = controller?.state;
    if (state == null || !_canSendIdea(state)) {
      message(
        t('这个话题没发出去，等一下再点一次。', 'That didn’t send. Tap it again in a moment.'),
      );
      return;
    }
    _show(() => tab = HomeTab.chat);
    unawaited(send(idea: text));
  }

  Future<void> send({String? idea}) async {
    if (sending || (idea == null && dictation?.busy == true)) return;
    if (idea == null &&
        tab == HomeTab.tasks &&
        _readOnlyTask(
          controller!.state
              .cards('conversations')
              .where((row) => row['id'] == taskConversation)
              .firstOrNull,
        )) {
      message(t('请在电脑上继续处理此任务。', 'Continue this task on the computer.'));
      return;
    }
    final text = idea ?? chat.text;
    final target = idea == null ? _composerTarget : 'chat:main';
    if (text.trim().isEmpty) return;
    if (idea == null) _leaveDictation();
    setState(() => sending = true);
    try {
      await controller!.sendChat(text, conversationId: target);
      if (idea == null && mounted) {
        drafts.sent(target, text);
        if (target == _composerTarget) _mode.sent();
      }
    } catch (error) {
      message(
        error is StateError && error.message == 'chat_message_too_large'
            ? t(
                '消息过长，请缩短内容后再发送。',
                'The message is too long. Shorten it and send again.',
              )
            : t(
                'Host 不在线或连接中断。请恢复连接以确认发送结果；不会自动重发。',
                'The host is offline or the connection dropped. Reconnect to confirm the result; nothing is resent automatically.',
              ),
      );
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  Widget _empty(String text) => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: TextStyle(color: Nova.secondary, fontSize: 15, height: 1.5),
      ),
    ),
  );

  Widget _card(Map<String, dynamic> card, {String? collection}) {
    final body = card['body'] as String? ?? card['note'] as String? ?? '';
    return NovaTile(
      title: card['title'] as String? ?? t('新内容', 'New item'),
      subtitle: body.isEmpty && card['date'] == null
          ? null
          : Text(
              [
                if (card['date'] is String) card['date'] as String,
                if (body.isNotEmpty) body,
              ].join('\n'),
              maxLines: 12,
            ),
      trailing: collection == null
          ? null
          : IconButton(
              tooltip: t('忽略', 'Dismiss'),
              icon: Icon(LucideIcons.x, size: 18, color: Nova.tertiary),
              onPressed: () async {
                await controller!.state.enqueue('card.dismiss', {
                  'id': card['id'],
                  'kind': collection,
                });
                unawaited(controller!.sync());
              },
            ),
    );
  }

  bool _needsAttention(Map<String, dynamic> value) =>
      ['conflict', 'rejected'].contains(value['status']);
  Widget _pending(SpaceClientState state) {
    final problems = state.pending.where(_needsAttention).toList();
    return problems.isEmpty
        ? const SizedBox.shrink()
        : NovaSection(
            header: t('需要处理', 'Needs attention'),
            children: [
              for (final p in problems)
                NovaTile(
                  title: p['status'] == 'conflict'
                      ? t('编辑冲突 · 修改已保留', 'Edit conflict · change kept')
                      : t('修改未能保存', 'Change not saved'),
                  subtitle: Text(
                    '${(p['input'] as Map)['title'] ?? (p['input'] as Map)['about'] ?? {'life.mutate': t('事项修改', 'Item change'), 'settings.patch': t('助手设置', 'Assistant settings')}[p['kind']] ?? t('内容修改', 'Content change')}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: PopupMenuButton<String>(
                    icon: Icon(
                      LucideIcons.ellipsis,
                      size: 20,
                      color: Nova.secondary,
                    ),
                    onSelected: (action) async {
                      if (action == 'discard') {
                        await state.discard(p['op_id'] as String);
                      } else {
                        var input = Map<String, dynamic>.from(
                          p['input'] as Map,
                        );
                        if (p['kind'] == 'settings.patch') {
                          input = refreshSettingsPatch(input, state.snapshot);
                        }
                        final kind = input['kind'] as String?;
                        final current = kind == null
                            ? (state.snapshot['profile'] as Map?)
                            : state
                                  .cards('${kind}s')
                                  .where((e) => e['id'] == input['id'])
                                  .firstOrNull;
                        await state.enqueue(
                          p['kind'] as String,
                          input,
                          baseVersion: current?['version'] as int?,
                        );
                        await state.discard(p['op_id'] as String);
                      }
                      unawaited(controller!.sync());
                    },
                    itemBuilder: (_) => [
                      if (p['status'] == 'conflict')
                        PopupMenuItem(
                          value: 'retry',
                          child: Text(
                            t('按最新内容重试', 'Retry with latest content'),
                          ),
                        ),
                      PopupMenuItem(
                        value: 'discard',
                        child: Text(t('放弃这次修改', 'Discard this change')),
                      ),
                    ],
                  ),
                ),
            ],
          );
  }

  /// Quiet one-line status above the page, only when the Host is unreachable
  /// or reported a problem.
  Widget? _notice(SpaceClientState state) {
    if (state.waitingForApproval ||
        state.hostOnline && state.snapshot.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    state.waitingForApproval
                        ? t(
                            '配对中，等待电脑确认绑定。',
                            'Pairing; waiting for the computer to confirm.',
                          )
                        : t(
                            '已连接，正在同步电脑资料…',
                            'Connected; syncing from the computer…',
                          ),
                    style: TextStyle(color: Nova.secondary, fontSize: 13),
                  ),
                ),
              ],
            ),
            if (state.waitingForApproval && controller != null) ...[
              const SizedBox(height: 8),
              Text(
                t(
                  '请在电脑核对此手机指纹',
                  'Check this phone’s fingerprint on the computer',
                ),
                style: TextStyle(color: Nova.secondary, fontSize: 12),
              ),
              Row(
                children: [
                  Expanded(
                    child: SelectableText(
                      fingerprintGroups(controller!.fingerprint),
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                  IconButton(
                    tooltip: t('复制手机指纹', 'Copy phone fingerprint'),
                    icon: const Icon(LucideIcons.clipboardCopy, size: 18),
                    onPressed: () => Clipboard.setData(
                      ClipboardData(text: controller!.fingerprint),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      );
    }
    final status = state.linkStatus();
    // Only a fatal condition or a real Host absence deserves a banner; a degraded or
    // still-connecting link says nothing rather than contradicting what works.
    final lines = [
      if (!state.hostOnline && status != SpaceLinkStatus.disconnected)
        t('Host 不在线 · 展示上次缓存', 'Host offline · showing last cached data'),
      if (status == SpaceLinkStatus.blocked) _connectionText(state.error!),
    ];
    return lines.isEmpty
        ? null
        : NovaNotice(lines.join('\n'), tone: NovaTone.warning);
  }

  Widget _goals() => GoalsPage(
    section: goalsSection,
    body: (section) => _workbench(section.page),
  );

  Widget _workbench(int page) => Column(
    children: [
      _pending(controller!.state),
      Expanded(
        child: WorkbenchPage(
          key: ValueKey('workbench-$page'),
          store: personal!.store,
          page: page,
          showHeading: false,
          language: language,
          emptyGlyph: PetAvatar(
            store: petAvatar,
            size: 72,
            borderRadius: BorderRadius.circular(36),
          ),
          onSettings: () => _settings(controller!),
          onDelegate: _discuss,
          onSharedIdea: _ideaLanguage == null ? null : _discuss,
        ),
      ),
    ],
  );

  Widget _timeline(SpaceClientState state) {
    final entries = (state.snapshot['timeline_entries'] as List? ?? [])
        .whereType<Map>()
        .toList();
    return TimelinePage(
      store: personal!.store,
      language: language,
      sourceTimeline: TimelineBriefs(
        language: language,
        entries: entries,
        opening: state.snapshot['timeline_opening'],
        availableEvidenceIds:
            state.snapshot['timeline_available_evidence_ids'] as List? ?? [],
        onAction: _discuss,
      ),
      onDiscuss: _discuss,
    );
  }

  Widget _executionActivity(SpaceClientState state) {
    final events = state.cards('notifications');
    if (events.isEmpty) return _empty(t('暂无执行动态', 'No execution activity yet'));
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 16),
      itemCount: events.length,
      itemBuilder: (context, index) =>
          NovaSection(children: [_card(events[index])]),
    );
  }

  Widget _tasks(SpaceClientState state) => Column(
    children: [
      _pending(state),
      // Bounded and scrollable so many approvals never push the task list
      // or their own buttons off a phone screen.
      if (state.pendingApprovals.isNotEmpty)
        ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .45,
          ),
          child: ListView(
            key: const ValueKey('space.tasks.approvals'),
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            children: _approvals(state),
          ),
        ),
      Expanded(
        child: ConversationHome(
          changes: state,
          language: language,
          conversations: () => _otherConversations(state),
          showSchedules: false,
          onNew: null,
          onOpen: (id) => _openConversation(state, id),
        ),
      ),
    ],
  );

  Widget _chat(SpaceClientController c) {
    final state = c.state;
    final canSend = !sending && state.hostOnline && dictation?.busy != true;
    final shown = state.messages
        .where(
          (m) =>
              (m['conversation_id'] ?? 'chat:main') ==
              (tab == HomeTab.tasks ? taskConversation : 'chat:main'),
        )
        .toList();
    final placed = tab == HomeTab.chat ? _syncOpening(state) : null;
    final opening = NovaOpening.from(placed);
    final openingBefore = placed?['before'];
    // Absent from a history that no longer reaches back that far.
    final openingAt = openingBefore == null
        ? -1
        : shown.indexWhere((m) => _messageKey(m) == openingBefore);
    Widget openingMessage(ValueChanged<String>? onSend) => Padding(
      padding: const EdgeInsets.only(bottom: 22),
      child: NovaOpeningMessage(
        opening: opening!,
        language: _ideaLanguage ?? language,
        onSend: onSend,
        onNext: () => unawaited(_nextTopic(state, opening)),
      ),
    );
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
            children: [
              ..._approvals(
                state,
                conversationId: tab == HomeTab.tasks
                    ? taskConversation
                    : 'chat:main',
              ),
              for (final (index, m) in shown.indexed) ...[
                if (opening != null && index == openingAt) openingMessage(null),
                SpaceChatMessage(
                  key: ValueKey(
                    'message:${m['id'] ?? m['turn_id']}:${m['role']}',
                  ),
                  message: m,
                  language: language,
                  voiceMessages: _voiceMessages,
                  onRetry: () {
                    final original = state.messages
                        .where(
                          (v) =>
                              v['role'] == 'user' &&
                              v['turn_id'] == m['turn_id'],
                        )
                        .firstOrNull;
                    if (original != null) {
                      drafts.append(
                        _composerTarget,
                        original['text'] as String? ?? '',
                      );
                      setState(() {});
                    }
                  },
                ),
              ],
              if (opening != null && openingBefore == null)
                openingMessage(_canSendIdea(state) ? _sendIdea : null),
              for (final preview in state.previews.values.where(
                (m) =>
                    (m['conversation_id'] ?? 'chat:main') ==
                    (tab == HomeTab.tasks ? taskConversation : 'chat:main'),
              ))
                Padding(
                  padding: const EdgeInsets.only(bottom: 22),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              t('Host 正在回复…', 'Host is replying…'),
                              style: TextStyle(
                                color: Nova.secondary,
                                fontSize: 13,
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: t('停止回复', 'Stop reply'),
                            icon: Icon(
                              LucideIcons.circleStop,
                              size: 22,
                              color: Nova.secondary,
                            ),
                            onPressed: () async {
                              try {
                                await c.cancelChat(preview['op_id'] as String);
                              } catch (_) {
                                message(
                                  t(
                                    'Host 不在线，无法取消。',
                                    'Host is offline; cannot cancel.',
                                  ),
                                );
                              }
                            },
                          ),
                        ],
                      ),
                      if ((preview['text'] as String? ?? '').isNotEmpty)
                        Text(
                          preview['text'] as String,
                          style: TextStyle(
                            color: Nova.text,
                            fontSize: 16,
                            height: 1.6,
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        if (tab == HomeTab.chat && voiceCall != null && _callPanel)
          SpaceCallPanel(
            call: voiceCall!,
            language: language,
            canRetry:
                state.hostOnline &&
                _voiceAvailable(state) &&
                !voiceCall!.tearingDown,
            onRetry: _startCall,
            onDismiss: () => setState(() => _callPanel = false),
          ),
        if (dictation != null)
          DictationStatus(
            key: const ValueKey('space.dictation.status'),
            dictation: dictation!,
            mode: _mode,
            language: language,
            onSettings: () => unawaited(_dictationSettings()),
          ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
            child: DecoratedBox(
              decoration: novaFloating(context, radius: 28),
              child: Padding(
                padding: EdgeInsets.fromLTRB(18, 6, 6, 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(
                      child: dictation != null && _mode.pad
                          ? DictationPad(
                              key: const ValueKey('space.dictation.mic'),
                              dictation: dictation!,
                              mode: _mode,
                              language: language,
                              enabled: !sending && voiceCall?.busy != true,
                              hasDraft: chat.text.isNotEmpty,
                              onBegin: _beginDictation,
                            )
                          : TextField(
                              controller: chat,
                              focusNode: _chatFocus,
                              enabled: !sending && dictation?.busy != true,
                              style: TextStyle(fontSize: 16, color: Nova.text),
                              decoration: InputDecoration(
                                filled: false,
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                disabledBorder: InputBorder.none,
                                hintText: state.hostOnline
                                    ? t('想聊点什么？', 'What’s on your mind?')
                                    : state.waitingForApproval
                                    ? t(
                                        '等电脑那边确认配对…',
                                        'Waiting for the computer to confirm pairing…',
                                      )
                                    : t(
                                        '电脑离线了，连上后再聊',
                                        'The computer is offline. We can talk once it’s back.',
                                      ),
                                hintStyle: TextStyle(color: Nova.tertiary),
                              ),
                              onSubmitted: (_) => send(),
                            ),
                    ),
                    if (dictation != null)
                      DictationToggle(
                        key: const ValueKey('space.dictation.toggle'),
                        dictation: dictation!,
                        mode: _mode,
                        language: language,
                        focus: _chatFocus,
                        enabled: !sending,
                      ),
                    DictationCollapse(
                      collapsed: _mode.holding,
                      child: ValueListenableBuilder<TextEditingValue>(
                        valueListenable: chat,
                        builder: (context, value, _) {
                          return ComposerSendKey(
                            visible: value.text.trim().isNotEmpty,
                            child: IconButton.filled(
                              tooltip: t('发送', 'Send'),
                              onPressed: canSend ? send : null,
                              icon: const Icon(LucideIcons.arrowUp, size: 22),
                              style: IconButton.styleFrom(
                                backgroundColor: Nova.accent,
                                foregroundColor: Nova.onAccent,
                                disabledBackgroundColor: Nova.separator,
                                disabledForegroundColor: Nova.tertiary,
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _about() => showSpaceDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(t('手机工具', 'Phone tools')),
      content: Text(
        t(
          '手机工具由 Host 指定动作，并受系统权限限制。iOS 支持日历读取、提醒事项创建、拍照；Android 支持日历读取、拍照。执行结果不明确时不会自动重试。',
          'The host chooses phone tool actions, limited by system permissions. iOS supports reading calendars, creating reminders and taking photos; Android supports reading calendars and taking photos. Unclear results are never retried automatically.',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(t('知道了', 'Got it')),
        ),
      ],
    ),
  );

  Future<void> _openPersonalPage(
    String title,
    Widget Function() content,
  ) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AnimatedBuilder(
          animation: controller!.state,
          builder: (context, _) => Scaffold(
            backgroundColor: Nova.sheet,
            appBar: AppBar(title: Text(title), centerTitle: true),
            body: content(),
          ),
        ),
      ),
    );
  }

  /// The Host's profile presentation ([personal] is the projection of it)
  /// and memory. What this phone may change is what the Host advertises.
  ProfileView _profileView(SpaceClientController c) {
    final snapshot = personal?.store.snapshot;
    final host = c.state.snapshot;
    final remark = host['profile_remark'];
    final processing = host['source_processing'];
    return ProfileView.space(
      (snapshot?.object('profile_preparation')['draft'] as Map?)
              ?.cast<String, dynamic>() ??
          const {},
      written:
          '${((snapshot?.object('life') ?? const {})['profile'] as Map?)?['about'] ?? ''}',
      memory: host['profile_memory'] as List? ?? const [],
      canEdit: personal != null && c.state.hostCapability('profile.edit.v1'),
      canForgetMemory:
          personal != null && c.state.hostCapability('memory.forget.v1'),
      canSeeSources: host['owner'] == true && host['profile_sources'] is Map,
      organizing: processing is Map && processing['status'] == 'working',
    ).withRemark(remark is String ? remark : null);
  }

  /// The newest version of the user's own introduction this phone knows of:
  /// a receipt can arrive before the snapshot that carries it.
  int _aboutVersion = 0;

  int _aboutBase(SpaceClientState state) {
    final draft = state.snapshot['profile_presentation'];
    final shown = draft is Map && draft['about_version'] is int
        ? draft['about_version'] as int
        : 0;
    return shown > _aboutVersion ? shown : _aboutVersion;
  }

  /// What the Host read an item from (owner devices only).
  List<ProfileSourceRow> _profileSources(
    SpaceClientState state,
    ProfileItem item,
  ) {
    final all = state.snapshot['profile_sources'];
    if (all is! Map) return const [];
    String label(Map row) => switch (row['type']) {
      'im' =>
        row['provider'] == null || row['provider'] == 'feishu'
            ? t('飞书', 'Feishu')
            : '${row['provider']}',
      'conversation' => t('对话', 'Chat'),
      'mail' => t('邮件', 'Mail'),
      'task' => t('任务', 'Task'),
      'file' => t('文件', 'File'),
      final type => '$type',
    };
    return [
      for (final id in item.ids)
        for (final row in all[id] as List? ?? const [])
          if (row is Map && '${row['text'] ?? ''}'.trim().isNotEmpty)
            (
              meta: [
                label(row),
                if (DateTime.tryParse('${row['observed_at']}')?.toLocal()
                    case final at?)
                  t(
                    '${at.month}月${at.day}日',
                    '${at.year}-${at.month}-${at.day}',
                  ),
              ].join(' · '),
              text: '${row['text']}'.trim(),
            ),
    ];
  }

  /// 「关于你」 on a paired phone: the same page as local mode. Forgetting
  /// and editing go to the Host as intents; sources show on the owner's
  /// devices only.
  Future<void> _openProfile(SpaceClientController c) {
    final shell = ModalRoute.of(context);
    final store = personal?.store;
    return Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => ListenableBuilder(
          listenable: Listenable.merge([c.state, ?personal?.store]),
          builder: (context, _) => ProfilePage(
            view: _profileView(c),
            language: language,
            assistantName: _assistantName(c),
            seenScope: 'host.${widget.space.id}',
            avatar: PetAvatar(
              store: petAvatar,
              size: 52,
              borderRadius: BorderRadius.circular(26),
            ),
            sourcesFor: (item) => _profileSources(c.state, item),
            onForget: store == null
                ? null
                : (item) async {
                    if (item.memoryId case final String id) {
                      await store.command('memory.forget', {
                        'id': id,
                        'expected_version': item.version,
                      });
                    } else {
                      await store.command('profile.suppress', {
                        'section': item.section,
                        'names': item.names,
                      });
                    }
                  },
            onEditAbout: store == null
                ? null
                : (text) async {
                    final result = await store.command('profile.about', {
                      'about': text,
                      'expected_version': _aboutBase(c.state),
                    });
                    if (result is Map && result['version'] is int) {
                      _aboutVersion = result['version'] as int;
                    }
                  },
            onChat: () {
              Navigator.of(
                context,
              ).popUntil((route) => route == shell || route.isFirst);
              _discuss(t('跟你说说我自己：', 'A bit about me: '));
            },
            onSources: () => unawaited(_openSetting(c, 'connectors')),
          ),
        ),
      ),
    );
  }

  Widget _feeds(SpaceClientState state) {
    final cards = state
        .cards('feed')
        .where((c) => c['dismissed'] != true)
        .toList();
    if (cards.isEmpty) {
      return _empty(
        t('还没有资讯，我在帮你留意着', 'No news yet. I’m keeping an eye out for you.'),
      );
    }
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 16),
      children: [
        NovaSection(
          children: [for (final card in cards) _card(card, collection: 'feed')],
        ),
      ],
    );
  }

  /// Null on an older Host, and for a device that is not, or no longer, the
  /// owner's: the last snapshot outlives a revocation on disk.
  static List<DiaryEntry>? _diaries(SpaceClientState state) {
    final error = state.error ?? '';
    return state.snapshot['owner'] != true ||
            !state.snapshot.containsKey('diaries') ||
            ['revoked', 'inactive', 'unknown_device'].any(error.contains)
        ? null
        : DiaryEntry.fromSnapshot(state.snapshot['diaries']);
  }

  String _diaryHint(SpaceClientController c) => t(
    '电脑上的 ${_assistantName(c)} 还没有写日记。',
    '${_assistantName(c)} has not written a diary on your computer yet.',
  );

  /// The Host's persona name; only owner devices see Host settings, others
  /// keep the product name.
  String _assistantName(SpaceClientController c) {
    final identity =
        (c.state.snapshot['host_settings'] as Map?)?['identity'] as Map?;
    final name = identity?['assistant_name'];
    final shown = name is String && name.trim().isNotEmpty
        ? name.trim()
        : defaultAssistantName;
    // The shell in front sets the name the rest of the copy reads.
    announceAssistantName(shown);
    // And what the Host calls the user (the tab, 「关于小雨」).
    final user = identity?['user_name'];
    activeUserName = user is String && userNameValid(user) ? user.trim() : '';
    return shown;
  }

  /// 「Nova 的样子」: the Host owns the persona, so only the portrait here.
  void _openNova(SpaceClientController c) => unawaited(
    openPersonaPage(
      context,
      avatar: petAvatar,
      name: _assistantName(c),
      onSamples: SpaceSamplesScope.read(context),
      language: language,
    ),
  );

  Widget _me(SpaceClientController c) => MyOverview(
    onSettings: () => unawaited(_settings(c)),
    avatar: PetAvatar(
      store: petAvatar,
      size: 64,
      borderRadius: BorderRadius.circular(32),
    ),
    onNova: () => _openNova(c),
    language: language,
    profile: ProfileSummary(view: _profileView(c), language: language),
    diary: _diaries(c.state)?.firstOrNull,
    diaryHint: _diaryHint(c),
    assistantName: _assistantName(c),
    onDiary: _diaries(c.state) == null ? null : () => _openDiary(c),
    onOpen: (page) {
      if (page == 5) {
        unawaited(_openProfile(c));
      } else {
        _openPersonalPage(t('资讯', 'News'), () => _feeds(c.state));
      }
    },
  );

  Future<void> _settings(SpaceClientController c) => showSettingsPage(
    context,
    language: () => language,
    changes: c.state,
    sections: () => [
      SettingsSection(t('模型与密钥', 'Models and keys'), [
        ('model_services', t('模型服务', 'Model services'), LucideIcons.server),
        ('api_keys', t('API 密钥', 'API keys'), LucideIcons.lock),
      ]),
      if (_voiceMessages != null)
        SettingsSection(t('对话', 'Conversation'), [
          ('speech', t('语音播放', 'Voice playback'), LucideIcons.volume2),
        ]),
      SettingsSection(
        appearanceSectionTitle(language),
        appearanceSettingsRows(language, browser: false),
      ),
      SettingsSection(t('Space 与电脑', 'Space and computer'), [
        ('devices', t('设备', 'Devices'), LucideIcons.monitor),
      ]),
    ],
    onOpen: (id) => _openSetting(c, id),
  );

  /// Opens one Settings or drawer destination by its row id.
  Future<void> _openSetting(SpaceClientController c, String choice) async {
    if (!mounted) return;
    if (await openAppearanceSetting(context, choice, language: language)) {
      return;
    }
    if (!mounted) return;
    switch (choice) {
      case 'devices':
        await _openPersonalPage(t('设备', 'Devices'), () => _devices(c));
      case 'model_services':
        await _openPersonalPage(
          t('模型服务', 'Model services'),
          () => _modelServices(c),
        );
      case 'speech':
        await _speechSettings();
      case 'api_keys':
        await _openPersonalPage(
          t('API 密钥', 'API keys'),
          () => _hostSection(c, 'credentials'),
        );
      case 'assistant':
        await _openPersonalPage(
          t('助手设置', 'Assistant settings'),
          () => _hostSection(c, 'assistant'),
        );
      case 'connectors':
        await Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => AnimatedBuilder(
              animation: c.state,
              builder: (context, _) {
                final feishu = c.state.snapshot['host_feishu'] as Map? ?? {};
                final connected = feishu['connected'] == true;
                final label = connected
                    ? t('已连接', 'Connected')
                    : feishu['unverified'] == true
                    ? t('暂时无法验证登录', 'Could not verify sign-in')
                    : feishu['login_pending'] == true
                    ? t('等待授权', 'Awaiting authorization')
                    : t('未连接', 'Not connected');
                return ConnectorsPage(
                  language: language,
                  // Set up on the computer; the row opens its page there.
                  feishuStatus: (
                    label: label,
                    tone: connected
                        ? NovaTone.success
                        : feishu['login_pending'] == true ||
                              feishu['unverified'] == true
                        ? NovaTone.warning
                        : NovaTone.neutral,
                    connect: false,
                  ),
                  onOpenFeishu: () => _openPersonalPage(
                    t('飞书', 'Feishu'),
                    () => _hostSection(c, 'feishu'),
                  ),
                  // The computer runs the tools; the phone only decides what
                  // it uploads, so that is its one system row.
                  systemServices: [
                    ConnectorItem(
                      id: 'phone_input',
                      title: t('手机采集与授权', 'Phone input & permissions'),
                      icon: AppIconTile.symbol(LucideIcons.smartphone),
                      detail: t(
                        '手动提交内容，管理上传与处理授权。',
                        'Submit content manually and manage upload and processing permissions.',
                      ),
                      onTap: () => _openPersonalPage(
                        t('手机采集与授权', 'Phone input & permissions'),
                        () => SingleChildScrollView(
                          child: SpaceSourcePanel(
                            state: c.state,
                            onSync: c.sync,
                            language: language,
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        );
    }
  }

  Widget _hostSection(SpaceClientController c, String section) =>
      c.state.snapshot['owner'] != true
      ? _empty(
          t(
            '仅 Space 所有者可以修改电脑上的设置',
            'Only the Space owner can change settings on the computer',
          ),
        )
      : ListView(
          padding: const EdgeInsets.symmetric(vertical: 16),
          children: [
            SpaceHostPanel(
              state: c.state,
              onSync: c.sync,
              section: section,
              language: language,
            ),
            _pending(c.state),
          ],
        );

  Widget _modelServices(SpaceClientController c) {
    final models =
        (c.state.snapshot['host_settings'] as Map?)?['models'] as Map?;
    if (models == null || c.state.snapshot['owner'] != true) {
      return _empty(
        t(
          '暂时无法读取电脑上的模型设置，请连接 Host 后刷新',
          'Cannot read the computer’s model settings. Connect to the host and refresh.',
        ),
      );
    }
    final routes = models['routes'] as Map? ?? {};
    final providers = {
      for (final provider
          in (models['providers'] as List? ?? []).whereType<Map>())
        provider['id']: provider['label'] ?? provider['id'],
    };
    final labels = {
      'conversationText': t('对话模型', 'Conversation model'),
      'support': t('后台分析模型', 'Background analysis model'),
      'fast': t('快速响应模型', 'Fast response model'),
      'compressor': t('上下文压缩模型', 'Context compression model'),
      'watch': t('视觉模型', 'Vision model'),
      'embedding': t('向量模型', 'Embedding model'),
    };
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 16),
      children: [
        SettingsGroup(
          title: t('模型选择', 'Model selection'),
          rows: [
            for (final lane in labels.keys)
              (lane, labels[lane]!, LucideIcons.sparkles),
          ],
          subtitles: {
            for (final lane in labels.keys)
              lane: routes[lane] is Map
                  ? "${providers[routes[lane]['provider']] ?? routes[lane]['provider']} · ${routes[lane]['model']}"
                  : t('使用电脑默认模型', 'Uses the computer default'),
          },
          onSelected: (lane) => showModelSettingsEditor(
            context,
            RemoteModelSettingsBackend(c.state, onSync: c.sync, lane: lane),
            title: labels[lane],
            language: language,
            description: t(
              '修改将加密发送到电脑，重启电脑上的助手后生效。',
              'Changes are sent encrypted to the computer and apply after its assistant restarts.',
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 6),
          child: Text(
            models['locked'] == true
                ? t(
                    '模型由电脑的启动配置管理，请在电脑上修改。',
                    'Models are managed by the computer’s startup configuration. Change them on the computer.',
                  )
                : t(
                    '模型选择将加密发送到电脑。请在设置中的 API 密钥管理服务密钥。',
                    'Model choices are sent encrypted to the computer. Manage service keys under API keys in Settings.',
                  ),
            style: TextStyle(color: Nova.secondary, fontSize: 13),
          ),
        ),
        _pending(c.state),
      ],
    );
  }

  Widget _devices(SpaceClientController c) {
    final state = c.state;
    return ListView(
      padding: const EdgeInsets.only(top: 8, bottom: 24),
      children: [
        NovaSection(
          header: 'Space',
          footer: t(
            'Host 损坏会丢失此 Space；不提供备份恢复。',
            'If the host is lost, this Space is lost; there is no backup recovery.',
          ),
          children: [
            NovaTile(
              title: widget.space.name,
              subtitle: Text(
                state.waitingForApproval
                    ? t(
                        '等待电脑确认绑定',
                        'Waiting for the computer to confirm pairing',
                      )
                    : state.hostOnline
                    ? t('Host 在线', 'Host online')
                    : t('Host 不在线', 'Host offline'),
              ),
              leading: const NovaIconTile(LucideIcons.monitor),
            ),
            NovaTile(
              title: t('切换或新建 Space', 'Switch or create a Space'),
              leading: const NovaIconTile(LucideIcons.arrowLeftRight),
              trailing: const CupertinoListTileChevron(),
              onTap: () {
                Navigator.of(context).pop();
                widget.onSwitchSpace();
              },
            ),
          ],
        ),
        NovaSection(
          header: t('Host 连接', 'Host connection'),
          footer: t(
            '请在 Host 上核对指纹并批准连接。通信内容端到端加密；通知网关可见设备令牌、时间与密文大小。',
            'Check the fingerprint and approve the connection on the host. Messages are end-to-end encrypted; the notification gateway can see the device token, timing and ciphertext size.',
          ),
          children: [
            NovaTile(
              title: t('中继地址', 'Relay address'),
              subtitle: Text(widget.space.relay ?? '', maxLines: 1),
            ),
            NovaTile(
              title: t('此设备指纹', 'This device’s fingerprint'),
              // SelectableText would reserve the tile's full three-line height.
              subtitle: SelectionArea(
                child: Text(
                  fingerprintGroups(c.fingerprint),
                  style: TextStyle(fontSize: 12, color: Nova.secondary),
                ),
              ),
            ),
            NovaTile(
              title: t('启用锁屏通知', 'Enable lock-screen notifications'),
              subtitle: Text(c.push?.status ?? t('推送未就绪', 'Push not ready')),
              onTap: enablePushNotifications,
            ),
            NovaTile(
              title: t('关闭锁屏通知', 'Disable lock-screen notifications'),
              onTap: () async {
                try {
                  await c.push?.disable();
                } catch (error) {
                  message('$error');
                }
              },
            ),
          ],
        ),

        _pending(state),
        NovaSection(
          children: [
            NovaTile(
              title: t('手机工具', 'Phone tools'),
              leading: const NovaIconTile(LucideIcons.info),
              trailing: const CupertinoListTileChevron(),
              onTap: _about,
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    if (c == null) {
      return Scaffold(
        appBar: AppBar(
          title: Text(widget.space.name),
          actions: [_switchSpaceButton()],
        ),
        body: Center(
          child: startupError == null
              ? const CircularProgressIndicator()
              : Text(
                  t(
                    '无法打开 Client：$startupError',
                    'Could not open client: $startupError',
                  ),
                ),
        ),
      );
    }
    final state = c.state;
    final disconnected = state.linkStatus() == SpaceLinkStatus.disconnected;
    final notice =
        (tab == HomeTab.chat || tab == HomeTab.tasks) && !disconnected
        ? _notice(state)
        : null;
    final openTask = tab == HomeTab.tasks && taskOpen;
    // Same back order as the local shell: drawer, open task, then chat.
    final callPanel = tab == HomeTab.chat && voiceCall != null && _callPanel;
    return PopScope(
      canPop: tab == HomeTab.chat && !callPanel,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        final scaffold = _scaffold.currentState;
        if (scaffold != null && scaffold.isDrawerOpen) {
          scaffold.closeDrawer();
        } else if (callPanel) {
          // Back shrinks the voice panel like its own close key; the call goes on.
          setState(() => _callPanel = false);
        } else if (openTask) {
          _show(() => taskOpen = false);
        } else {
          _show(() => tab = HomeTab.chat);
        }
      },
      child: Scaffold(
        key: _scaffold,
        extendBody: true,
        drawer: _drawer(c),
        drawerEnableOpenDragGesture: !openTask,
        drawerEdgeDragWidth: 24,
        appBar: tab == HomeTab.chat
            ? NovaHomeHeader(
                avatar: petAvatar,
                name: _assistantName(c),
                compact: novaHomeHeaderCompact(MediaQuery.sizeOf(context)),
                language: language,
                calling: voiceCall?.busy == true,
                callVisible: _voiceAvailable(state),
                callAvailable: state.hostOnline && dictation?.busy != true,
                callUnavailableReason: t(
                  '电脑离线，暂时不能通话',
                  'The computer is offline, so calls are unavailable',
                ),
                onMenu: _openDrawer,
                onCall: _callFromHeader,
                onAvatar: () => _openNova(c),
              )
            : NovaPageBar(
                language: language,
                wash: tab == HomeTab.timeline && !disconnected,
                onMenu: openTask ? null : _openDrawer,
                center: tab == HomeTab.goals
                    ? GoalsPage.segments(
                        section: goalsSection,
                        onSection: (section) =>
                            setState(() => goalsSection = section),
                        language: language,
                      )
                    : null,
                leading: openTask
                    ? IconButton(
                        tooltip: t('返回任务', 'Back to tasks'),
                        icon: const Icon(LucideIcons.chevronLeft),
                        onPressed: () {
                          _show(() => taskOpen = false);
                        },
                      )
                    : null,
              ),
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ?notice,
            Expanded(
              child: disconnected
                  ? SpaceReconnectPage(
                      language: language,
                      reconnecting: state.reconnecting,
                      lastOkAt: state.lastOkAt,
                      onRetry: () => unawaited(c.reconnectNow()),
                    )
                  : switch (tab) {
                      HomeTab.chat => _chat(c),
                      HomeTab.tasks => taskOpen ? _chat(c) : _tasks(state),
                      HomeTab.timeline => _timeline(state),
                      HomeTab.goals => _goals(),
                      HomeTab.me => _me(c),
                    },
            ),
          ],
        ),
        bottomNavigationBar: HomeTabBarSlot(
          tab: tab,
          language: language,
          onTap: (next) {
            FocusManager.instance.primaryFocus?.unfocus();
            if (next != tab) _show(() => tab = next);
          },
        ),
      ),
    );
  }

  String _connectionText(String error) {
    if (error.contains('incompatible_business_version') ||
        error.contains('unsupported_display_version')) {
      return t(
        'Host 与此设备的协议版本不兼容，请更新应用后重试。',
        'The host and this device use incompatible protocol versions. Update the app and retry.',
      );
    }
    if (error.contains('unknown_device') || error.contains('inactive')) {
      return t(
        '等待 Host 确认配对。请在连接页核对此设备指纹。',
        'Waiting for the host to confirm pairing. Check this device’s fingerprint on the connection page.',
      );
    }
    if (error.contains('waiting_for_host_key') ||
        error.contains('missing_content_key')) {
      return t(
        '等待 Host 发送空间密钥。',
        'Waiting for the host to send the Space key.',
      );
    }
    if (error.contains('needs_repair')) {
      return t(
        '此设备需要重新配对。请在电脑上打开配对码并重新扫描。',
        'This device needs to pair again. Open the pairing code on the computer and scan it again.',
      );
    }
    if (error.contains('revoked')) {
      return t(
        '此设备已被撤销。请创建新 Space 后重新配对。',
        'This device was revoked. Create a new Space and pair again.',
      );
    }
    return t('网络不稳定，正在重试。', 'The network is unstable; retrying.');
  }
}
